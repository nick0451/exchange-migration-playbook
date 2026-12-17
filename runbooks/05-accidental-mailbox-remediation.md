# Runbook 05 — Accidental mailbox / split-brain remediation

**Two mailboxes exist for one person. Recovering from it without losing the mail
that landed in the wrong one.**

| | |
|---|---|
| **Applies to** | A target-tenant mailbox auto-provisioned before its mail-enabled user was staged; any duplicate-mailbox condition blocking a move |
| **Reached from** | [Runbook 01 X2.5](01-cross-tenant-mailbox-migration.md#x25--the-gate), [Runbook 02 H3](02-hybrid-mailbox-move.md#phase-h3--licensing-and-the-same-gate-as-cross-tenant), or discovery D1 |
| **Prerequisite** | Signed [change authorization](../templates/change-authorization.md) — this runbook contains irreversible steps |
| **Second person** | Required for the irreversible steps. See [escalation.md](../reference/escalation.md#steps-that-need-a-second-person) |
| **Licensing** | [L1](../reference/licensing.md#l1--cross-tenant-mailbox-migration-license), [L2](../reference/licensing.md#l2--a-mailbox-stays-alive-while-it-is-licensed), [L3](../reference/licensing.md#l3--group-based-licensing-does-not-release-at-the-user-level) |

---

## The sequence, and why each step is where it is

```
  R1 freeze  →  R2 identify  →  R3 rescue  →  R4 verify rescue
      →  R5 clear  →  R6 re-stage  →  R7 move  →  R8 merge  →  R9 verify
```

**R3 comes before R5** because the accidental mailbox may already hold real mail,
and clearing destroys it.

**R4 comes before R5** because "the export job completed" is not evidence that the
mail is safe.

**R8 comes before any purge** because a soft-deleted mailbox is a usable merge
source and a purged one is not.

---

## The two most expensive mistakes available here

**1. Deleting the user account to fix a mailbox problem.**
The Entra user object carries OneDrive, Teams chat history, group memberships and
app assignments. Deleting it to remove an unwanted mailbox destroys all of that
too. **Fix the mailbox, keep the user.** Phase R5 does exactly that.

**2. Purging before merging.**
A soft-deleted mailbox can be restored into another mailbox with
`New-MailboxRestoreRequest`. A purged one cannot be restored by anyone. Once you
purge, the PST is all you have.

---

## Phase R1 — Freeze

Stop the situation getting worse before you analyse it.

`[WRITE]` Stop any running batch that touches this identity:

```powershell
Get-TgtMigrationBatch | Select-Object Identity, Status
Stop-TgtMigrationBatch -Identity 'Wave1' -WhatIf
```

**Passing result:** the batch reports `Stopped`.

`[READ]` Establish whether mail is still arriving in the wrong mailbox — this sets
your urgency:

```powershell
$Accidental = 'user@target.example.com'

Get-TgtMailboxFolderStatistics -Identity $Accidental -FolderScope Inbox |
    Select-Object Name, ItemsInFolder, FolderSize

Get-TgtMessageTrace -RecipientAddress $Accidental `
    -StartDate (Get-Date).AddDays(-2) -EndDate (Get-Date) |
    Select-Object Received, SenderAddress, Subject, Status |
    Sort-Object Received -Descending | Select-Object -First 25
```

**Passing result:** you know how many items are in the accidental mailbox and
whether new mail is still landing.

**STOP and escalate if** mail is actively arriving. Every hour of analysis adds
mail that has to be rescued and merged. That changes this from a scheduled fix to
an urgent one, and the client needs to know.

> **Do not** delete the accidental mailbox to stop mail landing in it. Deleting it
> makes the delivered mail harder to recover, not easier.

---

## Phase R2 — Identify which mailbox is which

Per [know-your-objects.md](../discovery/know-your-objects.md). Decide from the
objects' own counts, **never** from the plan.

`[READ]` Read both candidates with the same command, side by side:

```powershell
$SourceUpn = 'user@source.example.com'
$TargetUpn = 'user@target.example.com'

$src      = Get-SrcMailbox -Identity $SourceUpn
$srcStats = Get-SrcMailboxStatistics -Identity $SourceUpn
$srcItems = (Get-SrcMailboxFolderStatistics -Identity $SourceUpn -FolderScope All |
             Measure-Object -Property ItemsInFolder -Sum).Sum

$tgt      = Get-TgtMailbox -Identity $TargetUpn
$tgtStats = Get-TgtMailboxStatistics -Identity $TargetUpn
$tgtItems = (Get-TgtMailboxFolderStatistics -Identity $TargetUpn -FolderScope All |
             Measure-Object -Property ItemsInFolder -Sum).Sum

@(
  [pscustomobject]@{ Side='SOURCE'; Address=[string]$src.PrimarySmtpAddress
                     Type=$src.RecipientTypeDetails; ExchangeGuid=[string]$src.ExchangeGuid
                     Items=$srcItems; Size=[string]$srcStats.TotalItemSize
                     Created=$src.WhenMailboxCreated }
  [pscustomobject]@{ Side='TARGET'; Address=[string]$tgt.PrimarySmtpAddress
                     Type=$tgt.RecipientTypeDetails; ExchangeGuid=[string]$tgt.ExchangeGuid
                     Items=$tgtItems; Size=[string]$tgtStats.TotalItemSize
                     Created=$tgt.WhenMailboxCreated }
) | Format-List
```

**Expected shape of an accidental mailbox:**

| Signal | Live (source) | Accidental (target) |
|---|---|---|
| Item count | Thousands, many folders | Near zero, Inbox only |
| `WhenMailboxCreated` | Long before the project | During the migration window |
| `ExchangeGuid` | The real one | A **different**, auto-generated GUID |

**STOP if** the target mailbox holds a substantial item count. It is not an
accidental mailbox — it is a real mailbox somebody has been using, and this is a
different problem. Escalate rather than proceeding.

**STOP if** the two `ExchangeGuid` values are identical. That is not split-brain;
that is one mailbox visible from two places. Stop and establish what you are
actually looking at.

`[READ]` Confirm the causal chain — licensing preceded the mailbox:

```powershell
Get-MgUser -UserId $TargetUpn -Property 'createdDateTime,assignedLicenses' |
    Select-Object CreatedDateTime, @{ n='Skus'; e={ $_.AssignedLicenses.SkuId -join ';' } }
$tgt.WhenMailboxCreated
```

**Passing result:** the mailbox creation timestamp sits shortly after a license
assignment — the textbook accidental mailbox, visible in timestamps.

`[WRITE — local file only]` Record the verdict before acting:

```powershell
[pscustomobject]@{
    TimestampUTC = (Get-Date).ToUniversalTime().ToString('s')
    Identity     = $TargetUpn
    Verdict      = 'Accidental'
    Evidence     = "items=$tgtItems vs source=$srcItems; created $($tgt.WhenMailboxCreated); guid $($tgt.ExchangeGuid) differs from source $($src.ExchangeGuid)"
    DecidedBy    = $env:USERNAME
} | Export-Csv "$Evidence\triage-verdicts.csv" -NoTypeInformation -Append
```

---

## Phase R3 — Rescue the content

Even a near-empty accidental mailbox usually holds something. Rescue it before
anything destructive.

**If `$tgtItems` is genuinely zero**, record that fact and skip to R5 — but record
it, with the command output, so that "there was nothing in it" is evidence rather
than recollection.

`[READ]` Take the export per
[runbook 06](06-mailbox-content-rescue-and-merge.md#phase-e1--ediscovery-export).
For a small accidental mailbox the eDiscovery export path is usually fastest.

Summary of what R3 must produce:

1. A PST export of the accidental mailbox, **and**
2. A record of its item count taken **before** the export.

`[READ]` Record the pre-export count now — you cannot take it later:

```powershell
$folderDetail = Get-TgtMailboxFolderStatistics -Identity $TargetUpn -FolderScope All |
    Select-Object Name, FolderPath, ItemsInFolder, @{ n='Size'; e={ [string]$_.FolderSize } }

$folderDetail | Export-Csv "$Evidence\accidental-folders-$($tgt.ExchangeGuid).csv" -NoTypeInformation
$folderDetail | Where-Object { $_.ItemsInFolder -gt 0 } | Format-Table -AutoSize

"Total items to rescue: {0}" -f $tgtItems
```

**Passing result:** a per-folder breakdown, and a total you will check the PST
against at R4.

---

## Phase R4 — Verify the rescue

**Do not skip. Do not accept "the export completed."**

Follow [runbook 04 → C2](04-mailbox-deactivation-and-clear.md#phase-c2--verify-the-backup-is-real)
in full: open the PST, count the items recursively, compare against `$tgtItems`,
hash it to durable storage, and write the row to `backup-verification.csv`.

**Passing result:** PST item count within a few percent of `$tgtItems`, the file
opens, and a verification row exists.

**STOP if** the coverage is short or the file will not open. Everything after this
point destroys the original.

*Prevents: destroying a source before the backup has been proven to hold its contents.*

---

## Phase R5 — Clear the accidental mailbox, keep the user

**Keep the Entra user object.** Removing the mailbox does not require removing the
person.

### R5.1 — Remove the license

> **`[TWO-PERSON]`** Don't run this step alone. Before Enter is pressed, a second
> person reads the target and the command on your screen, and checks:
>
> - [ ] `$TargetUpn` is the **accidental** mailbox as recorded in the R2 verdict, matched by `ExchangeGuid` and item count
> - [ ] R4 verified the rescue: the PST was opened and counted
> - [ ] The licence is assigned directly, not by a group (the check below)
>
> They initial the step in section 11 of the
> [change authorization](../templates/change-authorization.md#two-person-checks).
> *Why:* With two look-alike mailboxes, the wrong one is a single typo away. Clearing the real one loses the user's live mail. See [escalation.md](../reference/escalation.md#steps-that-need-a-second-person).

`[READ]` Check the assignment source first
([L3](../reference/licensing.md#l3--group-based-licensing-does-not-release-at-the-user-level)):

```powershell
(Get-MgUser -UserId $TargetUpn -Property licenseAssignmentStates).LicenseAssignmentStates |
    Select-Object SkuId, AssignedByGroup, State
```

**STOP if** `AssignedByGroup` is populated — removing at user level will silently
do nothing, and the mailbox will not release.

`[WRITE — NO -WhatIf]`

```powershell
$skus = (Get-MgUser -UserId $TargetUpn -Property assignedLicenses).AssignedLicenses.SkuId
$skus
Set-MgUserLicense -UserId $TargetUpn -AddLicenses @() -RemoveLicenses $skus
```

### R5.2 — THE GATE — confirm the removal registered

`[READ]` Per [L2](../reference/licensing.md#l2--a-mailbox-stays-alive-while-it-is-licensed):

```powershell
1..20 | ForEach-Object {
    $entra = (Get-MgUser -UserId $TargetUpn -Property assignedLicenses).AssignedLicenses
    $rcp   = Get-TgtRecipient -Identity $TargetUpn -ErrorAction SilentlyContinue
    [pscustomobject]@{
        Time          = Get-Date -Format 'HH:mm:ss'
        EntraLicenses = @($entra).Count
        RecipientType = $rcp.RecipientTypeDetails
    }
    Start-Sleep -Seconds 60
} | Format-Table -AutoSize
```

**Passing result:** `EntraLicenses: 0`, and the recipient type stops being
`UserMailbox` — it becomes a soft-deleted mailbox, and the user object remains.

**STOP if** licenses reappear. Group-based licensing — R5.1.

**STOP if** it stays `UserMailbox` well beyond the grace period your tenant
applies. Do not force it with a delete; establish why first.

`[READ]` Confirm the mailbox is soft-deleted and note its GUID — **this is your
merge source at R8**:

```powershell
$softDeleted = Get-TgtMailbox -SoftDeletedMailbox -Identity $TargetUpn
$softDeleted | Select-Object DisplayName, PrimarySmtpAddress, ExchangeGuid, WhenSoftDeleted

$MergeSourceGuid = [string]$softDeleted.ExchangeGuid
$MergeSourceGuid
```

**Passing result:** a soft-deleted mailbox, whose `ExchangeGuid` matches the
accidental mailbox's GUID from R2 — **not** the source mailbox's.

**STOP if** the GUID matches the source mailbox's. You are looking at the wrong
object.

**Record `$MergeSourceGuid` somewhere outside the console.** If you lose it, the
merge at R8 becomes considerably harder.

---

## Phase R6 — Re-stage the target as a mail-enabled user

`[WRITE]` Mail-enable the existing user object — the same object, no deletion:

```powershell
$SourceRouting = ($src.EmailAddresses |
    Where-Object { $_ -clike 'smtp:*mail.onmicrosoft.com' } |
    Select-Object -First 1) -replace '^smtp:', ''

Enable-TgtMailUser -Identity $TargetUpn `
    -ExternalEmailAddress $SourceRouting `
    -PrimarySmtpAddress $TargetUpn `
    -WhatIf
```

Re-run without `-WhatIf` when clean.

### If this fails with "proxy address already in use"

The soft-deleted mailbox is holding the address. You now have a genuine fork, and
it is the one decision in this runbook that cannot be deferred:

| Option | Consequence |
|---|---|
| **A — Purge the soft-deleted mailbox first** | Frees the address immediately. **Destroys the R8 merge source.** The PST becomes your only copy, and the merge becomes a PST import. |
| **B — Use a temporary primary SMTP**, stage and move, then correct the address after the soft-deleted mailbox ages out | Keeps the merge source. Costs a later address change and a window where the user's primary address is wrong. |

**Prefer B when the accidental mailbox holds real mail.** Prefer A only when R3
confirmed it was empty, or the PST at R4 verified clean and a PST import is
acceptable.

**STOP and get the choice authorized** — option A is irreversible, and the
authorization must name the person accepting the loss of the merge source.

> **`[TWO-PERSON]`** Don't run this step alone. Before Enter is pressed, a second
> person reads the target and the command on your screen, and checks:
>
> - [ ] `$MergeSourceGuid` is the soft-deleted **accidental** mailbox, not the user's real one
> - [ ] R4's PST verification is complete, because after this the PST is the only copy
> - [ ] The written authorization for option A exists and names who accepts the loss
>
> They initial the step in section 11 of the
> [change authorization](../templates/change-authorization.md#two-person-checks).
> *Why:* This purge is permanent and destroys the R8 merge source. See [escalation.md](../reference/escalation.md#steps-that-need-a-second-person).

`[WRITE — NO RECOVERY]` Option A, if authorized:

```powershell
Remove-TgtMailbox -Identity $MergeSourceGuid -PermanentlyDelete -Confirm:$false
```

### R6.2 — Stamp the migration attributes

> **`[TWO-PERSON]`** Don't run this step alone. Before Enter is pressed, a second
> person reads the target and the command on your screen, and checks:
>
> - [ ] `$src` was read fresh from the **source** mailbox of this same person, not copied from a CSV or an earlier session
> - [ ] `$src.ExchangeGuid` matches this person's row in the discovery baseline and D1b's audit. Not another user's
> - [ ] `$TargetUpn` is the user re-staged at the start of Phase R6, read back as `MailUser`
>
> They initial the step in section 11 of the
> [change authorization](../templates/change-authorization.md#two-person-checks).
> *Why:* No dry-run exists. A GUID from the wrong person delivers one user's mailbox into another's account at the next move. See [escalation.md](../reference/escalation.md#steps-that-need-a-second-person).

`[WRITE — NO -WhatIf]` Per
[runbook 01 X2.3](01-cross-tenant-mailbox-migration.md#x23--stamp-the-migration-attributes):

```powershell
Set-TgtMailUser -Identity $TargetUpn `
    -ExchangeGuid $src.ExchangeGuid `
    -ArchiveGuid  $src.ArchiveGuid `
    -EmailAddresses @{ add = "X500:$($src.LegacyExchangeDN)" }
```

`[READ]` Verify mechanically, not by eye:

```powershell
$t = Get-TgtMailUser -Identity $TargetUpn
[pscustomobject]@{
    TargetIsMailUser  = ($t.RecipientTypeDetails -eq 'MailUser')
    ExchangeGuidMatch = ($t.ExchangeGuid -eq $src.ExchangeGuid)
    ArchiveGuidMatch  = ($t.ArchiveGuid  -eq $src.ArchiveGuid)
    X500Present       = [bool]($t.EmailAddresses -match [regex]::Escape($src.LegacyExchangeDN))
    ExternalAddress   = [string]$t.ExternalEmailAddress
}
```

**Passing result:** first four all `True`, and `ExternalAddress` is the source
routing address.

**STOP if** any is `False`. The batch will fail again, for the same reason.

### R6.3 — Re-license, and watch the gate again

> **`[TWO-PERSON]`** Don't run this step alone. Before Enter is pressed, a second
> person reads the target and the command on your screen, and checks:
>
> - [ ] R6.2's verification printed all four `True`
> - [ ] `$mailboxSku` and `$migrationSku` are the intended SKUs, read from `Get-MgSubscribedSku`, not typed from memory
> - [ ] No group-based assignment still targets this user, so it can't re-provision a mailbox ([L3](../reference/licensing.md#l3--group-based-licensing-does-not-release-at-the-user-level))
>
> They initial the step in section 11 of the
> [change authorization](../templates/change-authorization.md#two-person-checks).
> *Why:* Licensing can't be dry-run. If anything re-provisions a mailbox here, you're back at the start of this runbook. See [escalation.md](../reference/escalation.md#steps-that-need-a-second-person).

`[WRITE — NO -WhatIf]`

```powershell
Set-MgUserLicense -UserId $TargetUpn `
    -AddLicenses @( @{ SkuId = $mailboxSku }, @{ SkuId = $migrationSku } ) `
    -RemoveLicenses @()
```

`[READ]` **The same gate that was missed the first time:**

```powershell
1..15 | ForEach-Object {
    $r = Get-TgtRecipient -Identity $TargetUpn -ErrorAction SilentlyContinue
    '{0:HH:mm:ss}  {1}' -f (Get-Date), $r.RecipientTypeDetails
    Start-Sleep -Seconds 60
}
```

**Passing result:** stays `MailUser` for at least 15 minutes.

**STOP if** it becomes `UserMailbox` again. Something is re-provisioning it —
commonly a group-based license assignment you removed at the user level but not at
the group. Do not loop through this runbook a second time; find the assignment
source ([L3](../reference/licensing.md#l3--group-based-licensing-does-not-release-at-the-user-level))
before re-staging again.

---

## Phase R7 — Run the move

Return to [runbook 01 Phase X3](01-cross-tenant-mailbox-migration.md#phase-x3--run-the-batch)
(or [runbook 02 H4](02-hybrid-mailbox-move.md#phase-h4--move) for hybrid).

Run the X3.2 pre-flight on this user specifically before adding them back to a
batch. A remediated user is exactly the user most likely to have one attribute
still wrong.

**Passing result:** batch completes, `FailedCount: 0`, and
[runbook 01 X4](01-cross-tenant-mailbox-migration.md#phase-x4--verify-provisioning-is-not-done-until-verified)
verification passes.

**STOP if** it fails again with the same error. Do not retry a third time. Go back
to R6.2 and read the attributes — something is not what the verification said it
was.

---

## Phase R8 — Merge the rescued content

The migrated mailbox now holds the source content. The mail that landed in the
accidental mailbox is **not** in it. Merge it in.

### Option 1 — Restore from the soft-deleted mailbox (preferred)

Available only if you did **not** purge at R6. Same tenant, no PST handling, and
the fidelity is far better than an import.

`[READ]` Confirm the merge source still exists:

```powershell
Get-TgtMailbox -SoftDeletedMailbox -Identity $MergeSourceGuid |
    Select-Object DisplayName, PrimarySmtpAddress, ExchangeGuid, WhenSoftDeleted
```

**Passing result:** it resolves, and `WhenSoftDeleted` is inside the retention
window.

**STOP if** it does not resolve. The window has closed or it was purged. Use
Option 2.

`[WRITE]`

```powershell
New-TgtMailboxRestoreRequest `
    -SourceMailbox $MergeSourceGuid `
    -TargetMailbox $TargetUpn `
    -TargetRootFolder "Rescued-$(Get-Date -Format yyyyMMdd)" `
    -AllowLegacyDNMismatch `
    -Name "Rescue-$TargetUpn" `
    -WhatIf
```

Re-run without `-WhatIf` when clean.

> `-AllowLegacyDNMismatch` is **required** here: the accidental mailbox has a
> different `LegacyExchangeDN` from the migrated one. Without it the request is
> rejected.
>
> `-TargetRootFolder` puts the rescued mail in its own folder rather than merging
> it invisibly into the Inbox. The user can then see exactly what was recovered —
> and so can you, when they ask.

`[READ]`

```powershell
Get-TgtMailboxRestoreRequest -Name "Rescue-$TargetUpn" | Get-TgtMailboxRestoreRequestStatistics |
    Select-Object Name, Status, PercentComplete, ItemsTransferred, BytesTransferred, BadItemsEncountered
```

**Passing result:** `Status: Completed`, `ItemsTransferred` comparable to
`$tgtItems` from R2, `BadItemsEncountered: 0`.

**STOP if** `ItemsTransferred` is materially below `$tgtItems`. Read the report
before telling anyone the rescue is complete:

```powershell
Get-TgtMailboxRestoreRequestStatistics -Identity "Rescue-$TargetUpn" -IncludeReport |
    Select-Object -ExpandProperty Report | Format-List
```

### Option 2 — PST import

Use only where Option 1 is unavailable. Follow
[runbook 06 → Phase E3](06-mailbox-content-rescue-and-merge.md#phase-e3--pst-import-into-exchange-online).

---

## Phase R9 — Verify the whole remediation

`[READ]` The single read that proves the person ended up with everything:

```powershell
$final      = Get-TgtMailbox -Identity $TargetUpn
$finalStats = Get-TgtMailboxStatistics -Identity $TargetUpn
$finalItems = (Get-TgtMailboxFolderStatistics -Identity $TargetUpn -FolderScope All |
               Measure-Object -Property ItemsInFolder -Sum).Sum

$baseline = Import-Csv "$Evidence\mailbox-profile-Src.csv" |
            Where-Object { $_.PrimarySmtpAddress -eq $SourceUpn }

[pscustomobject]@{
    Mailbox           = $TargetUpn
    Type              = $final.RecipientTypeDetails
    ExchangeGuid      = [string]$final.ExchangeGuid
    GuidMatchesSource = ([string]$final.ExchangeGuid -eq $baseline.ExchangeGuid)
    SourceBaseline    = [int]$baseline.ItemCount
    RescuedItems      = $tgtItems
    ExpectedMinimum   = [int]$baseline.ItemCount + $tgtItems
    ActualItems       = $finalItems
    Shortfall         = ([int]$baseline.ItemCount + $tgtItems) - $finalItems
    X500Present       = [bool]($final.EmailAddresses -match [regex]::Escape($src.LegacyExchangeDN))
}
```

**Passing result:**

- `Type: UserMailbox`
- `GuidMatchesSource: True`
- `Shortfall` zero or negative (negative means extra mail arrived — fine)
- `X500Present: True`

**STOP if** `Shortfall` is positive by more than a handful of items. Content is
missing. The PST from R4 is still your safety net — use it before the retention
windows close, not after.

`[READ]` Confirm the user object survived intact — the thing that goes wrong when
someone "fixes" this by deleting the user:

```powershell
Get-MgUser -UserId $TargetUpn -Property 'id,displayName,userPrincipalName,createdDateTime,assignedLicenses' |
    Format-List DisplayName, UserPrincipalName, CreatedDateTime, Id
```

**Passing result:** the **same object ID** as before the remediation, with its
original `CreatedDateTime`.

**STOP if** the object ID changed. The user was recreated, not repaired. OneDrive,
Teams history and group memberships have gone with the old object. That is now a
separate incident and it needs declaring today — not when the user notices.

Then complete
[templates/post-migration-verification.md](../templates/post-migration-verification.md).

---

## Phase R10 — Prevent the recurrence in this project

Before the next wave, confirm the cause is gone:

- [ ] The gate at [runbook 01 X2.5](01-cross-tenant-mailbox-migration.md#x25--the-gate) is in the wave's task list, per user, with a named owner
- [ ] No in-scope target user is licensed before its MEU is staged — re-read the whole wave:

```powershell
# [READ]
Import-Csv "$Evidence\wave2-mailboxes.csv" | ForEach-Object {
    $r = Get-TgtRecipient -Identity $_.TargetUpn -ErrorAction SilentlyContinue
    $u = Get-MgUser -UserId $_.TargetUpn -Property assignedLicenses -ErrorAction SilentlyContinue
    [pscustomobject]@{
        TargetUpn    = $_.TargetUpn
        Type         = $r.RecipientTypeDetails
        LicenseCount = @($u.AssignedLicenses).Count
        Risky        = ($r.RecipientTypeDetails -ne 'MailUser' -and @($u.AssignedLicenses).Count -gt 0)
    }
} | Where-Object Risky | Format-Table -AutoSize
```

**Passing result:** nothing returned.

- [ ] Group-based license assignments that could re-provision a mailbox are identified and excluded for in-scope users
- [ ] The failure and its fix are recorded in [reference/failure-catalog.md](../reference/failure-catalog.md)

---

## Failure quick reference

| Symptom | Go to |
|---|---|
| Target became `UserMailbox` before the move | R1 — start here |
| `Enable-MailUser` fails, address in use | R6 — the A/B fork |
| Target became `UserMailbox` **again** after re-staging | R6.3 — find the group-based assignment |
| Rescued items missing after merge | R8 — read the restore report |
| Restore request rejected | R8 — `-AllowLegacyDNMismatch` |
| Soft-deleted merge source gone | R8 Option 2 — PST import |
| User's OneDrive/Teams history lost | R9 — the user object was recreated; declare it |
