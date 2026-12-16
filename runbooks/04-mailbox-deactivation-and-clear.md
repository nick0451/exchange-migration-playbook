# Runbook 04 — Mailbox deactivation and clear

**Decommissioning a mailbox: license removal → soft-delete → purge, in that order,
with the backup verified before anything irreversible.**

| | |
|---|---|
| **Applies to** | Source-tenant cleanup after migration; stale mailbox removal; accidental mailbox clearing (called from [runbook 05](05-accidental-mailbox-remediation.md)) |
| **Prerequisite** | Object triaged per [know-your-objects.md](../discovery/know-your-objects.md), with a recorded verdict |
| **Prerequisite** | Signed [change authorization](../templates/change-authorization.md) |
| **Second person** | Required for the irreversible steps. See [escalation.md](../reference/escalation.md#steps-that-need-a-second-person) |
| **Licensing** | [L2](../reference/licensing.md#l2--a-mailbox-stays-alive-while-it-is-licensed), [L3](../reference/licensing.md#l3--group-based-licensing-does-not-release-at-the-user-level), [L4](../reference/licensing.md#l4--preserve-or-destroy-the-fork-that-licensing-decides) |

---

## Read this before anything else

### There is no supported "empty this mailbox" command in Exchange Online

`Search-Mailbox -DeleteContent` is retired. Its nearest replacement,
`New-ComplianceSearchAction -Purge`, is **limited to a small number of items per
folder per search** — it exists for targeted removal of specific messages, not for
emptying a mailbox.

**"Clearing" a mailbox in Exchange Online means deleting the mailbox**, and
recreating it if the identity is still needed. Any plan that assumes a bulk-empty
cmdlet is built on something that does not exist. Say so early, before it is in a
schedule.

### The sequence is not a preference

```
  verify backup  →  remove license  →  confirm removal registered
        →  soft-delete  →  confirm soft-deleted  →  purge
```

Each arrow is a gate. Steps taken out of order do not error — they silently
half-apply, which is worse, because the console says success.

*Prevents: the license-before-clear ordering failure.*

---

## Phase C0 — Decide the fork, in writing

Per [L4](../reference/licensing.md#l4--preserve-or-destroy-the-fork-that-licensing-decides).
These two outcomes need **opposite** handling and the choice is not reversible
after the retention window.

`[READ]`

```powershell
$Target = 'user@contoso.com'

Get-Mailbox -Identity $Target |
    Format-List DisplayName, PrimarySmtpAddress, RecipientTypeDetails,
                LitigationHoldEnabled, InPlaceHolds, ComplianceTagHoldApplied,
                DelayHoldApplied, DelayReleaseHoldApplied, RetentionPolicy,
                IsDirSynced, ExchangeGuid
```

**Passing result for the DESTROY fork:** `LitigationHoldEnabled: False`,
`InPlaceHolds` empty, no compliance tag hold.

**STOP if** any hold is present. A hold is a legal obligation belonging to someone
else. Clearing it requires written authorization naming the person who accepted
the risk. Do not clear a hold because it is in the way.

**STOP if** `IsDirSynced: True` and you are about to delete in the cloud. The
object is authoritative on-premises; a cloud delete will be undone at the next
sync cycle, or will orphan the object. The delete has to happen on-premises.
See [runbook 03 → I0](03-identity-upn-cutover.md#phase-i0--establish-write-authority-do-this-first-every-time).

### If the fork is PRESERVE

Do **not** continue in this runbook. The sequence is different and the order is
inverted:

1. Apply the hold **first** — requires Plan 2
   ([L7](../reference/licensing.md#l7--entitlements-that-are-easy-to-miss)).
2. Confirm the hold is applied and reported by the mailbox.
3. Delete the user account **with the license still assigned**.
4. Confirm the mailbox is now an inactive mailbox:

```powershell
# [READ]
Get-Mailbox -InactiveMailboxOnly -Identity $Target |
    Select-Object DisplayName, PrimarySmtpAddress, IsInactiveMailbox,
                  WhenSoftDeleted, LitigationHoldEnabled, InPlaceHolds
```

**Passing result:** `IsInactiveMailbox: True`.

**STOP if** it is not. The content is now on a normal soft-delete clock, not
preserved. You have a limited window to recover it — treat it as an incident now,
not after the window closes.

> Removing the license *before* deleting an account you meant to preserve can
> leave you with neither an inactive mailbox nor the content. This is the single
> most common way a preservation requirement is lost.

**The rest of this runbook is the DESTROY fork.**

---

## Phase C1 — Confirm the target is the target

`[READ]` Per [know-your-objects.md](../discovery/know-your-objects.md). Identify by
the object's own counts — never by name, never by plan assumption.

```powershell
$mbx   = Get-Mailbox -Identity $Target
$stats = Get-MailboxStatistics -Identity $Target
$items = (Get-MailboxFolderStatistics -Identity $Target -FolderScope All |
          Measure-Object -Property ItemsInFolder -Sum).Sum

[pscustomobject]@{
    DisplayName        = $mbx.DisplayName
    PrimarySmtpAddress = [string]$mbx.PrimarySmtpAddress
    ExchangeGuid       = [string]$mbx.ExchangeGuid
    RecipientType      = $mbx.RecipientTypeDetails
    ItemCount          = $stats.ItemCount
    FolderItemTotal    = $items
    TotalItemSize      = [string]$stats.TotalItemSize
    DeletedItemCount   = $stats.DeletedItemCount
    WhenCreatedUTC     = $mbx.WhenCreatedUTC
    WhenMailboxCreated = $mbx.WhenMailboxCreated
}
```

**Passing result:** every field matches the triage record for this object — the
same `ExchangeGuid`, the same item count, the same creation date.

**STOP if** the `ExchangeGuid` differs from the triage record. You are looking at
a different object than the one that was authorized for deletion. This is exactly
how the wrong mailbox gets destroyed.

**STOP if** the item count is materially higher than at triage. Something has been
delivered, restored, or merged since. Re-triage before continuing.

`[READ]` Confirm a triage verdict exists and authorizes this:

```powershell
Import-Csv "$Evidence\triage-verdicts.csv" |
    Where-Object { $_.Identity -eq $Target } |
    Format-List TimestampUTC, Identity, Verdict, Evidence, DecidedBy
```

**Passing result:** a row exists, its verdict is `Accidental`, `Stale`, or
`NeverUsed`, and the evidence field describes the counts you just re-read.

**STOP if** there is no row. An object with no recorded verdict has not been
triaged, whatever anyone remembers. Go and triage it.

---

## Phase C2 — Verify the backup is real

**A backup that has not been opened and counted is not a backup.**

Take the export first — [runbook 06](06-mailbox-content-rescue-and-merge.md)
covers how. This phase verifies it.

### C2.1 — The export exists and its file is intact

`[READ]`

```powershell
$pst = 'D:\rescue\user-contoso-20260917.pst'

Get-Item $pst | Select-Object FullName, Length,
    @{ n='SizeGB'; e={ [math]::Round($_.Length / 1GB, 3) } },
    LastWriteTime, CreationTime
```

**Passing result:** the file exists, `SizeGB` is plausible against the mailbox's
`TotalItemSize` from C1, and `LastWriteTime` is after the export started.

**STOP if** the file is 0 bytes, or dramatically smaller than the mailbox. An
export that ran to "completed" with a fraction of the content is common — the job
reports its own success, not yours.

### C2.2 — Open it and count the items

**This is the step that distinguishes a verified backup from a reported one.** The
job saying "done" is not evidence. Opening the file and counting what is inside it
is.

`[READ]` On a machine with Outlook installed:

```powershell
$pst = 'D:\rescue\user-contoso-20260917.pst'

$outlook = New-Object -ComObject Outlook.Application
$ns      = $outlook.GetNamespace('MAPI')
$ns.AddStore($pst)

$store = $ns.Stores | Where-Object { $_.FilePath -eq $pst }
$root  = $store.GetRootFolder()

function Measure-PstFolder {
    param($Folder)
    $count = $Folder.Items.Count
    foreach ($sub in $Folder.Folders) { $count += Measure-PstFolder -Folder $sub }
    $count
}

$pstItems = Measure-PstFolder -Folder $root

[pscustomobject]@{
    PstPath       = $pst
    PstItemCount  = $pstItems
    MailboxItems  = $items          # from C1
    Coverage      = if ($items) { [math]::Round(($pstItems / $items) * 100, 1) } else { $null }
}
```

**Passing result:** `PstItemCount` is within a few percent of the mailbox's folder
item total, and you can open folders and read messages.

**STOP if** `Coverage` is below roughly 95%, or you cannot open the file at all.
Do not proceed to any destructive step. Re-run the export.

> Small discrepancies are normal — system folders, search folders and some hidden
> items do not export. A large one is not. The requirement is that **you can
> explain the gap**, not that it is zero.

`[READ]` Record the verification as evidence:

```powershell
[pscustomobject]@{
    TimestampUTC   = (Get-Date).ToUniversalTime().ToString('s')
    Mailbox        = $Target
    ExchangeGuid   = [string]$mbx.ExchangeGuid
    MailboxItems   = $items
    PstPath        = $pst
    PstItemCount   = $pstItems
    PstSizeGB      = [math]::Round((Get-Item $pst).Length / 1GB, 3)
    VerifiedBy     = $env:USERNAME
    OpenedAndRead  = $true
} | Export-Csv "$Evidence\backup-verification.csv" -NoTypeInformation -Append
```

**Passing result:** a row exists for this mailbox, with a real item count from an
opened file.

**STOP if** you are about to run Phase C4 and there is no row for this mailbox.

### C2.3 — Store the backup somewhere that survives the project

`[READ]`

```powershell
Copy-Item $pst -Destination '\\fileserver\migration-archive\' -Force
Get-FileHash $pst -Algorithm SHA256
Get-FileHash ('\\fileserver\migration-archive\' + (Split-Path $pst -Leaf)) -Algorithm SHA256
```

**Passing result:** the two hashes are identical.

**STOP if** they differ. The copy is corrupt. A backup on the engineer's laptop is
not a backup; a corrupt copy on the file server is worse, because it looks like one.

---

## Phase C3 — Remove the license, and confirm it registered

### C3.1 — Determine the assignment source

`[READ]` Per [L3](../reference/licensing.md#l3--group-based-licensing-does-not-release-at-the-user-level):

```powershell
(Get-MgUser -UserId $Target -Property licenseAssignmentStates).LicenseAssignmentStates |
    Select-Object SkuId, AssignedByGroup, State, Error
```

**Passing result:** `AssignedByGroup` empty for every SKU.

**STOP if** any SKU shows a group. Removing it at the user level will silently do
nothing. Identify the group, and handle removal there:

```powershell
# [READ]
Get-MgGroup -GroupId <guid> | Select-Object DisplayName, Id, GroupTypes, MembershipRule
```

If `MembershipRule` is populated the group is dynamic — you cannot remove the
member directly; you must change the attribute the rule evaluates. That is a
larger change with its own authorization.

### C3.2 — Remove

> **`[TWO-PERSON]`** Don't run this step alone. Before Enter is pressed, a second
> person reads the target and the command on your screen, and checks:
>
> - [ ] `$Target` is the mailbox recorded at C1, matched by `ExchangeGuid`, not by name
> - [ ] C2's backup row exists in `backup-verification.csv`, and the person who opened it signed it
> - [ ] C3.1 found the licence assigned **directly**, not by a group
>
> They initial the step in section 11 of the
> [change authorization](../templates/change-authorization.md#two-person-checks).
> *Why:* No dry-run exists for licence removal, and it starts the mailbox's path to deletion. See [escalation.md](../reference/escalation.md#steps-that-need-a-second-person).

`[WRITE — NO -WhatIf]` Graph licensing does not support `-WhatIf`.

```powershell
$skus = (Get-MgUser -UserId $Target -Property assignedLicenses).AssignedLicenses.SkuId
$skus   # read them before removing them

Set-MgUserLicense -UserId $Target -AddLicenses @() -RemoveLicenses $skus
```

### C3.3 — THE GATE — confirm both systems agree

`[READ]` Per [L2](../reference/licensing.md#l2--a-mailbox-stays-alive-while-it-is-licensed):

```powershell
1..15 | ForEach-Object {
    $entra = (Get-MgUser -UserId $Target -Property assignedLicenses).AssignedLicenses
    $exo   = Get-Mailbox -Identity $Target -ErrorAction SilentlyContinue

    [pscustomobject]@{
        Time         = Get-Date -Format 'HH:mm:ss'
        EntraLicenses = @($entra).Count
        ExoSkuAssigned = $exo.SkuAssigned
        ExoResolves    = [bool]$exo
    }
    Start-Sleep -Seconds 60
} | Format-Table -AutoSize
```

**Passing result:** `EntraLicenses: 0` **and** `ExoSkuAssigned: False` (or the
mailbox no longer resolves), sustained across consecutive reads.

**STOP if** Entra shows zero but Exchange still reports `SkuAssigned: True`. The
removal has not registered. Wait and re-read. **Do not proceed to C4.** A delete
issued now silently half-applies, and you get an object that is deleted in one
system and alive in the other, which is slow and awkward to unpick.

**STOP if** `EntraLicenses` goes back above zero. Group-based licensing has
re-applied it. Return to C3.1.

---

## Phase C4 — Soft-delete

> **`[TWO-PERSON]`** Don't run this step alone. Before Enter is pressed, a second
> person reads the target and the command on your screen, and checks:
>
> - [ ] All five boxes below are ticked, with evidence, not from memory
> - [ ] The identity in the command is the `ExchangeGuid` from C1, not a display name or address
>
> They initial the step in section 11 of the
> [change authorization](../templates/change-authorization.md#two-person-checks).
> *Why:* After the retention window, nobody can recover this mailbox. See [escalation.md](../reference/escalation.md#steps-that-need-a-second-person).

`[DESTRUCTIVE — recoverable only within the retention window]`

**Before running, confirm all five:**

- [ ] C1 — target confirmed by `ExchangeGuid` and item count against the triage record
- [ ] C2 — backup opened, counted, hashed to durable storage, row in `backup-verification.csv`
- [ ] C3 — license removed, and the removal registered in **both** systems
- [ ] Change authorization signed, naming this mailbox and this window
- [ ] The preserve/destroy fork was decided in writing at C0

**What makes this irreversible:** after the retention window (30 days by default
for both the Entra user and the Exchange mailbox), the mailbox and its content are
unrecoverable by any means, including Microsoft support. Inside the window,
recovery is possible but not guaranteed to be complete.

`[WRITE]` The delete happens on the **identity**, not the mailbox. For a cloud
object:

```powershell
Remove-MgUser -UserId $Target -WhatIf
```

Re-run without `-WhatIf` once you have re-read the confirmation list above.

For a **synced** object, delete on-premises and let the sync carry it:

```powershell
# [DESTRUCTIVE] On-prem.
Remove-ADUser -Identity $objectGuid -WhatIf
```

**STOP if** the object is synced and you were about to run `Remove-MgUser`. See C0.

`[READ]` Confirm the soft-delete:

```powershell
Get-MgDirectoryDeletedItemAsUser -DirectoryObjectId (Get-MgUser -UserId $Target -ErrorAction SilentlyContinue).Id -ErrorAction SilentlyContinue

Get-Mailbox -SoftDeletedMailbox -Identity $Target |
    Select-Object DisplayName, PrimarySmtpAddress, ExchangeGuid, WhenSoftDeleted, IsInactiveMailbox
```

**Passing result:** the mailbox appears in the soft-deleted list with the
`ExchangeGuid` you recorded in C1, and `WhenSoftDeleted` is now.

**STOP if** the `ExchangeGuid` in the soft-deleted list is **not** the one you
recorded. A different mailbox was deleted. Restore it immediately — you are inside
the recovery window, and that window is the only thing between this and a
permanent loss:

```powershell
# [WRITE] Immediate recovery.
Restore-MgDirectoryDeletedItem -DirectoryObjectId <id>
```

**STOP if** the mailbox does not appear as soft-deleted at all. The delete did not
take effect. Do **not** re-run it — establish what happened first.

---

## Phase C5 — Purge (only when the identity must be reusable)

> **`[TWO-PERSON]`** Don't run this step alone. Before Enter is pressed, a second
> person reads the target and the command on your screen, and checks:
>
> - [ ] Something genuinely needs the identity back. If not, **don't purge**
> - [ ] The soft-deleted mailbox's GUID matches C1's record
> - [ ] The change authorization names this purge explicitly
>
> They initial the step in section 11 of the
> [change authorization](../templates/change-authorization.md#two-person-checks).
> *Why:* There is no recovery from a purge, by anyone, including Microsoft. See [escalation.md](../reference/escalation.md#steps-that-need-a-second-person).

`[DESTRUCTIVE — no recovery, none, by anyone]`

Only required when the identity or its `ExchangeGuid` must be reused — for example
clearing an accidental mailbox so a cross-tenant move can stage the correct one
([runbook 05](05-accidental-mailbox-remediation.md)).

**If nothing needs the identity back, do not purge.** Let the retention window
expire on its own. The window is free, and it is the last chance to recover from a
misidentification nobody has noticed yet.

**Before running, confirm all three:**

- [ ] Every item in the C4 list is still true
- [ ] A specific, named reason the identity must be reusable now
- [ ] The backup verification row from C2.2 exists and has been re-read today

`[WRITE — NO -WhatIf, NO RECOVERY]`

```powershell
# Read the deleted object and confirm it is the right one, one last time.
$deleted = Get-MgDirectoryDeletedItemAsUser -DirectoryObjectId <object-id>
$deleted | Format-List Id, DisplayName, UserPrincipalName, DeletedDateTime

# Purge.
Remove-MgDirectoryDeletedItem -DirectoryObjectId <object-id>
```

For the Exchange side, where a soft-deleted mailbox is holding the GUID:

```powershell
# [WRITE - NO RECOVERY]
Remove-Mailbox -Identity <exchange-guid> -PermanentlyDelete -Confirm:$false
```

`[READ]`

```powershell
Get-Mailbox -SoftDeletedMailbox -Identity $Target -ErrorAction SilentlyContinue
Get-MgUser  -UserId $Target -ErrorAction SilentlyContinue
```

**Passing result:** both return nothing.

**STOP if** either still resolves. The purge did not complete. Purge propagation
can take time — wait and re-read rather than re-running, and do not stage a
replacement object against that `ExchangeGuid` until both reads are empty.

---

## Phase C6 — Record what you did

`[WRITE — local file only]`

```powershell
[pscustomobject]@{
    TimestampUTC      = (Get-Date).ToUniversalTime().ToString('s')
    Mailbox           = $Target
    ExchangeGuid      = [string]$mbx.ExchangeGuid
    ItemCountAtDelete = $items
    Fork              = 'Destroy'
    BackupPath        = '\\fileserver\migration-archive\' + (Split-Path $pst -Leaf)
    BackupItemCount   = $pstItems
    LicenseRemoved    = $true
    SoftDeleted       = $true
    Purged            = $false      # set true only if C5 ran
    AuthorizedBy      = '<name from the change authorization>'
    PerformedBy       = $env:USERNAME
} | Export-Csv "$Evidence\deactivation-log.csv" -NoTypeInformation -Append

Stop-Transcript
```

**Passing result:** a row per decommissioned mailbox, joinable to the change
authorization and the backup verification.

This is what you produce when someone asks, six months later, what happened to a
mailbox. Without it the answer is "I believe we exported it first," which is not
an answer.

---

## Failure quick reference

| Symptom | Cause | Go to |
|---|---|---|
| Delete appears to succeed, mailbox still there | License not registered as removed | C3.3 |
| License reappears after removal | Group-based licensing | C3.1, [L3](../reference/licensing.md#l3--group-based-licensing-does-not-release-at-the-user-level) |
| Deleted user reappears after a sync cycle | Object is synced; delete must happen on-prem | C0 |
| Wrong mailbox soft-deleted | Identified by name, not GUID | C1 — restore immediately |
| Need the `ExchangeGuid` back, still in use | Soft-deleted mailbox holds it | C5 |
| Asked to "just empty the mailbox" | No such supported operation in EXO | Top of this runbook |
| Content needed after the window closed | Nothing to do | Why C2 is not optional |
