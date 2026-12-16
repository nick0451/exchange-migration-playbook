# Runbook 06 — Mailbox content rescue and merge

**Getting mail out of a mailbox you are about to lose, and back into the one the
user actually uses.**

| | |
|---|---|
| **Applies to** | Pre-destruction backup, accidental-mailbox rescue, archive left behind, post-migration content gaps |
| **Called from** | [Runbook 04 C2](04-mailbox-deactivation-and-clear.md#phase-c2--verify-the-backup-is-real), [Runbook 05 R3/R8](05-accidental-mailbox-remediation.md) |
| **Licensing** | [L5](../reference/licensing.md#l5--ediscovery-global-admin-does-not-inherit-it) — **read this before promising a timeline** |

---

## Choose the path first

| Situation | Path | Fidelity | Speed |
|---|---|---|---|
| Source mailbox is **soft-deleted or disconnected in the same tenant** | **E2 — `New-MailboxRestoreRequest`** | High — server-side, keeps folder structure and most properties | Fast |
| Source is in a **different tenant**, or you need a file on disk | **E1 — eDiscovery export**, then E3 | Good; portal-driven | Slow, human-attended |
| You already hold a PST | **E3 — import** | Good | Moderate |
| Fewer than a few hundred items, one user, urgent | **E4 — Outlook** | Adequate | Immediate |

**Prefer E2 wherever it is available.** It is server-side, needs no portal, no
export tool, no file handling, and no eDiscovery role. Most rescues that turn into
multi-day exercises did so because nobody checked whether E2 applied.

`[READ]` Check whether E2 applies before doing anything else:

```powershell
Get-Mailbox -SoftDeletedMailbox -ResultSize Unlimited |
    Select-Object DisplayName, PrimarySmtpAddress, ExchangeGuid, WhenSoftDeleted |
    Sort-Object WhenSoftDeleted -Descending | Format-Table -AutoSize
```

**Passing result:** the mailbox you need appears, with `WhenSoftDeleted` inside
the retention window.

If it does, go straight to **E2**.

---

## Phase E0 — Prerequisites for the export path

Only needed for E1. Skip if you are using E2.

`[READ]` Per [L5](../reference/licensing.md#l5--ediscovery-global-admin-does-not-inherit-it):

```powershell
Connect-IPPSSession -UserPrincipalName admin@contoso.com

Get-RoleGroupMember -Identity 'eDiscovery Manager'
Get-RoleGroupMember -Identity 'eDiscovery Administrator'
```

**Passing result:** the account that will run the rescue is listed.

**STOP if** it is not. **Global Administrator does not inherit eDiscovery rights.**
Add the account, then wait — role group changes can take up to 24 hours.

**The role group is not the confirming read.** Before you commit to a timeline:

1. Open the Microsoft Purview portal.
2. Create a throwaway content search scoped to one mailbox.
3. Confirm the **Export** action is available and produces a result.

**STOP if** the export action is absent. The role has not propagated. Tell the
client the timeline now, not on the day.

`[READ]` Also confirm, before promising anything:

- [ ] A machine that can install and run the eDiscovery export tool (it needs
      ClickOnce support and outbound access — a locked-down jump box often cannot)
- [ ] Disk space of at least 1.5× the mailbox size on that machine
- [ ] A durable destination for the finished PST — not the engineer's laptop

*Prevents: promising a scripted rescue that cannot be scripted.*

---

## Phase E1 — eDiscovery export

Use for cross-tenant rescue, or whenever a file on disk is required.

### E1.1 — Scope the search

`[WRITE]` A content search reads mail; it changes nothing in the mailbox.

```powershell
$SearchName = "Rescue-user-$(Get-Date -Format yyyyMMdd)"

New-ComplianceSearch -Name $SearchName `
    -ExchangeLocation 'user@contoso.com' `
    -AllowNotFoundExchangeLocationsEnabled $true

Start-ComplianceSearch -Identity $SearchName
```

`[READ]`

```powershell
Get-ComplianceSearch -Identity $SearchName |
    Select-Object Name, Status, Items, Size, ContentMatchQuery, ExchangeLocation
```

**Passing result:** `Status: Completed`, and `Items` comparable to the mailbox's
own item count.

**STOP if** `Items` is materially below the mailbox's folder item total. The search
has not covered everything. Common causes: the archive is a separate location, or
the mailbox is soft-deleted and needs `-ExchangeLocation` given as the GUID.

```powershell
# [READ] The number you are comparing against.
(Get-MailboxFolderStatistics -Identity 'user@contoso.com' -FolderScope All |
    Measure-Object -Property ItemsInFolder -Sum).Sum
```

> Content search results and a mailbox's folder item count never match exactly —
> search excludes some system and hidden items. The requirement is that you can
> **explain** the difference, not that it is zero.

### E1.2 — Export (portal)

**This step is not scriptable.** The PowerShell `-Export` content search action
was retired; export runs in the Microsoft Purview portal.

1. Purview portal → **Content search** → open your search.
2. **Export results**. Choose to include all items, and — where the mailbox may
   contain unindexed items — include those too.
3. Wait for the export to prepare. Large mailboxes take hours.
4. **Download** the results with the eDiscovery export tool, using the export key
   the portal provides.

`[READ]` Track it from PowerShell while it prepares:

```powershell
Get-ComplianceSearchAction | Where-Object { $_.SearchName -eq $SearchName } |
    Select-Object Name, Action, Status, CreatedTime
```

**Passing result:** an export action reaching `Completed`.

**STOP if** the export stalls or errors. Re-running a large export costs hours —
read the error and fix the cause. The most common causes are an expired export
key and a download machine that cannot run the tool.

### E1.3 — Verify the export

`[READ]` Follow
[runbook 04 → C2](04-mailbox-deactivation-and-clear.md#phase-c2--verify-the-backup-is-real)
in full: open the PST, count items recursively, compare, hash to durable storage,
write the verification row.

**Passing result:** PST item count within a few percent of the mailbox's folder
item total, file opens, verification row exists.

**STOP if** short or unopenable. **Nothing destructive may follow an unverified
export.**

---

## Phase E2 — Restore from a soft-deleted or disconnected mailbox

The preferred path whenever the source is in the same tenant. Server-side, no
portal, no eDiscovery role.

### E2.1 — Locate the source by GUID

`[READ]`

```powershell
$soft = Get-Mailbox -SoftDeletedMailbox -Identity 'user@contoso.com'
$soft | Select-Object DisplayName, PrimarySmtpAddress, ExchangeGuid, WhenSoftDeleted, IsInactiveMailbox

$SourceGuid = [string]$soft.ExchangeGuid
$SourceGuid
```

**Passing result:** exactly one mailbox, with the `ExchangeGuid` you expect.

**STOP if** more than one returns for that address. Multiple soft-deleted
mailboxes share an address — pick by `ExchangeGuid` and `WhenSoftDeleted`, never
by address alone. Restoring the wrong one merges somebody else's mail into a live
mailbox, which is a data-protection incident, not a mistake.

For an **inactive** (hold-preserved) mailbox:

```powershell
# [READ]
Get-Mailbox -InactiveMailboxOnly -Identity 'user@contoso.com' |
    Select-Object DisplayName, PrimarySmtpAddress, ExchangeGuid, WhenSoftDeleted
```

### E2.2 — Restore

`[WRITE]`

```powershell
New-MailboxRestoreRequest `
    -SourceMailbox $SourceGuid `
    -TargetMailbox 'user@contoso.com' `
    -TargetRootFolder "Rescued-$(Get-Date -Format yyyyMMdd)" `
    -AllowLegacyDNMismatch `
    -Name "Rescue-user-$(Get-Date -Format yyyyMMdd)" `
    -WhatIf
```

Re-run without `-WhatIf` when clean.

| Parameter | Why it is there |
|---|---|
| `-AllowLegacyDNMismatch` | **Required** whenever source and target are different identities. Without it the request is rejected outright. |
| `-TargetRootFolder` | Puts rescued mail in its own dated folder instead of merging invisibly into the Inbox. The user can see what was recovered — and so can you, when asked. |
| `-Name` | Restore requests are addressed by name. An unnamed one is hard to find later. |

To restore the **archive** as well, run a second request with `-SourceIsArchive`
and/or `-TargetIsArchive` — the mailbox and its archive are separate stores and a
single request does not cover both.

### E2.3 — Monitor and verify

`[READ]`

```powershell
Get-MailboxRestoreRequest -Name "Rescue-user-$(Get-Date -Format yyyyMMdd)" |
    Get-MailboxRestoreRequestStatistics |
    Select-Object Name, Status, PercentComplete, ItemsTransferred,
                  BytesTransferred, BadItemsEncountered
```

**Passing result:** `Status: Completed`, `ItemsTransferred` close to the source's
item count, `BadItemsEncountered: 0`.

**STOP if** `ItemsTransferred` is materially short. Read the report before saying
the rescue succeeded:

```powershell
Get-MailboxRestoreRequestStatistics -Identity "Rescue-user-$(Get-Date -Format yyyyMMdd)" -IncludeReport |
    Select-Object -ExpandProperty Report | Format-List
```

`[READ]` Confirm from the **target's** side — the read that proves the user has it:

```powershell
Get-MailboxFolderStatistics -Identity 'user@contoso.com' -FolderScope All |
    Where-Object { $_.FolderPath -like "*Rescued-*" } |
    Select-Object FolderPath, ItemsInFolder, @{ n='Size'; e={ [string]$_.FolderSize } } |
    Format-Table -AutoSize
```

**Passing result:** the rescued folder exists, with the item count you expect.

**STOP if** the folder is absent or empty despite the request reporting
`Completed`. "The job said done" is not verification — this read is.

`[WRITE]` Clean up the request once verified:

```powershell
Remove-MailboxRestoreRequest -Identity "Rescue-user-$(Get-Date -Format yyyyMMdd)" -Confirm:$false
```

> Removing the request removes the **job record**, not the restored mail. Do it
> only after the E2.3 read has passed — the report is your evidence and it goes
> with the job.

---

## Phase E3 — PST import into Exchange Online

Used when the content is in a file: cross-tenant rescue, or a merge source that
was purged.

> **`New-MailboxImportRequest` does not exist in Exchange Online.** It is an
> on-premises cmdlet. Any procedure that tells you to run it against EXO is for
> on-prem Exchange and will not work.

Exchange Online import is the Microsoft 365 import service: upload the PST to
Azure storage with AzCopy, then supply a mapping CSV in the Purview portal.

### E3.1 — Prepare

`[READ]`

- [ ] PST verified per E1.3 — item count from an **opened** file
- [ ] Target mailbox exists and is licensed
- [ ] `Mailbox Import Export` role assigned — like eDiscovery, **not** inherited
      from Global Administrator

```powershell
# [READ]
Get-ManagementRoleAssignment -Role 'Mailbox Import Export' |
    Select-Object RoleAssigneeName, RoleAssigneeType, Role
```

**STOP if** the account is absent. Assign the role and allow it to propagate.

### E3.2 — Upload and import (portal)

1. Purview portal → **Data lifecycle management** → **Import** → new import job.
2. Choose network upload; copy the SAS URL the portal issues.
3. Upload with AzCopy:

```powershell
# [WRITE - uploads to Azure storage]
.\azcopy.exe copy "D:\rescue\user-contoso.pst" "<SAS-URL-from-portal>" --recursive
```

4. Create the mapping CSV. Columns:
   `Workload,FilePath,Name,Mailbox,IsArchive,TargetRootFolder,ContentCodePage,SPFileContainer,SPManifestContainer,SPSiteUrl`

```powershell
# [WRITE - local file only]
[pscustomobject]@{
    Workload            = 'Exchange'
    FilePath            = ''
    Name                = 'user-contoso.pst'
    Mailbox             = 'user@contoso.com'
    IsArchive           = 'FALSE'
    TargetRootFolder    = "Rescued-$(Get-Date -Format yyyyMMdd)"
    ContentCodePage     = ''
    SPFileContainer     = ''
    SPManifestContainer = ''
    SPSiteUrl           = ''
} | Export-Csv "$Evidence\pst-import-map.csv" -NoTypeInformation -Encoding UTF8

Get-Content "$Evidence\pst-import-map.csv"
```

**Passing result:** the CSV has the header row exactly as above and one row per
PST.

**STOP if** `TargetRootFolder` is empty. The import will merge into the Inbox and
you will not be able to tell rescued mail from existing mail — which makes
verification impossible and makes a mistake unrecoverable.

5. Upload the mapping file in the portal and start the job.

### E3.3 — Verify

`[READ]`

```powershell
Get-MailboxFolderStatistics -Identity 'user@contoso.com' -FolderScope All |
    Where-Object { $_.FolderPath -like "*Rescued-*" } |
    Select-Object FolderPath, ItemsInFolder | Format-Table -AutoSize

(Get-MailboxFolderStatistics -Identity 'user@contoso.com' -FolderScope All |
    Where-Object { $_.FolderPath -like "*Rescued-*" } |
    Measure-Object -Property ItemsInFolder -Sum).Sum
```

**Passing result:** the total matches the PST item count recorded at E1.3.

**STOP if** short. Do not delete the PST. Do not close the change. The PST is
still the only complete copy.

---

## Phase E4 — Outlook, for small urgent rescues

For a single user with a few hundred items where the portal path would take days,
a competent admin with Outlook can do this in twenty minutes.

**Use it when it is the right tool. Verify it exactly as rigorously.**

1. Open Outlook with access to both mailboxes.
2. **File → Open & Export → Import/Export → Import from another program or file →
   Outlook Data File (.pst)**.
3. Import into the target mailbox, into a **named folder**, not the Inbox.
4. Wait for the client to finish synchronising before counting anything.

`[READ]` Verify server-side, not in the client:

```powershell
Get-MailboxFolderStatistics -Identity 'user@contoso.com' -FolderScope All |
    Where-Object { $_.FolderPath -like "*Rescued*" } |
    Select-Object FolderPath, ItemsInFolder | Format-Table -AutoSize
```

**Passing result:** the server reports the items.

**STOP if** Outlook shows the mail but the server does not. The client has not
finished uploading. Nothing is safe until the server has it — do not close
Outlook, and do not delete the source.

> Outlook enforces no item limit and reports no bad items. If it fails part way
> through, it may do so quietly. For anything beyond a few hundred items, use E2
> or E3 instead.

---

## Phase E5 — Close the rescue

`[WRITE — local file only]`

```powershell
[pscustomobject]@{
    TimestampUTC    = (Get-Date).ToUniversalTime().ToString('s')
    SourceMailbox   = 'user@source.example.com'
    SourceGuid      = $SourceGuid
    TargetMailbox   = 'user@contoso.com'
    Method          = 'MailboxRestoreRequest'   # or eDiscoveryExport / PstImport / Outlook
    SourceItemCount = $sourceItems
    RestoredItems   = $restoredItems
    Shortfall       = $sourceItems - $restoredItems
    TargetFolder    = "Rescued-$(Get-Date -Format yyyyMMdd)"
    PstRetained     = '\\fileserver\migration-archive\user-contoso.pst'
    VerifiedBy      = $env:USERNAME
} | Export-Csv "$Evidence\rescue-log.csv" -NoTypeInformation -Append
```

**Passing result:** a row per rescue, with a shortfall you can explain.

### Retain the PST until the project closes

**Do not delete the PST when the rescue verifies.** Keep it until the project
formally closes and the client has confirmed the content is present.

Gaps surface weeks later — a user looks for a message from a specific date and it
is not there. At that point the PST is the difference between a ten-minute fix and
an apology.

**STOP if** anyone asks for exports to be deleted "to save space" before project
close. The storage costs pounds. The alternative cost is unrecoverable data.

---

## Failure quick reference

| Symptom | Cause | Go to |
|---|---|---|
| Export button absent in Purview | eDiscovery Manager role not effective | E0, [L5](../reference/licensing.md#l5--ediscovery-global-admin-does-not-inherit-it) |
| `New-MailboxImportRequest` not recognised | On-prem-only cmdlet | E3 — use the import service |
| Restore request rejected | Different `LegacyExchangeDN` | E2.2 — `-AllowLegacyDNMismatch` |
| Multiple soft-deleted mailboxes, same address | Repeated delete/recreate | E2.1 — select by `ExchangeGuid` |
| Restore completes, mail not visible | Wrong target, or client not synced | E2.3 — verify server-side |
| Import merges invisibly into Inbox | `TargetRootFolder` empty | E3.2 |
| Archive content not rescued | Archive is a separate store | E2.2 — `-SourceIsArchive` |
| Content search returns fewer items than the mailbox | Normal, up to a point | E1.1 — explain the gap |
