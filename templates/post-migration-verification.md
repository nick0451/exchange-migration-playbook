# Template — Post-migration verification checklist

**Provisioning is not done until verified. One of these per mailbox — not per
wave, not per sample.**

Copy, fill in, attach to the project record. A migration with no completed
verification sheets has not been verified, regardless of what the batch reported.

---

## Header

| Field | Value |
|---|---|
| Mailbox (target) | |
| Mailbox (source) | |
| Migration type | Cross-tenant / Hybrid |
| Batch / wave | |
| Completed (UTC) | |
| Verified by | |
| Verified at (UTC) | |
| Discovery baseline file | `mailbox-profile-*.csv` |

---

## Run this first

The single read that fills most of the sheet. Run it against the **target**
tenant.

```powershell
# [READ]
function Test-MigratedMailbox {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $TargetUpn,
        [Parameter(Mandatory)][string] $SourceUpn,
        [Parameter(Mandatory)][string] $BaselineCsv
    )

    $baseline = Import-Csv $BaselineCsv | Where-Object { $_.PrimarySmtpAddress -eq $SourceUpn }
    if (-not $baseline) { throw "No baseline row for $SourceUpn in $BaselineCsv" }

    $m = Get-Mailbox -Identity $TargetUpn -ErrorAction Stop
    $s = Get-MailboxStatistics -Identity $TargetUpn
    $f = (Get-MailboxFolderStatistics -Identity $TargetUpn -FolderScope All |
          Measure-Object -Property ItemsInFolder -Sum).Sum
    $u = Get-MgUser -UserId $TargetUpn -Property 'userPrincipalName,assignedLicenses' -ErrorAction SilentlyContinue

    $arch = if ($m.ArchiveGuid -and $m.ArchiveGuid -ne [guid]::Empty) {
                Get-MailboxStatistics -Identity $TargetUpn -Archive -ErrorAction SilentlyContinue
            }

    [pscustomobject]@{
        TargetUpn           = $TargetUpn
        RecipientType       = $m.RecipientTypeDetails
        IsUserMailbox       = ($m.RecipientTypeDetails -eq 'UserMailbox')
        ExchangeGuid        = [string]$m.ExchangeGuid
        GuidMatchesBaseline = ([string]$m.ExchangeGuid -eq $baseline.ExchangeGuid)
        PrimarySmtpAddress  = [string]$m.PrimarySmtpAddress
        UpnMatchesSmtp      = ($u.UserPrincipalName -ieq [string]$m.PrimarySmtpAddress)
        X500Present         = [bool]($m.EmailAddresses -match [regex]::Escape($baseline.LegacyExchangeDN))
        ProxyCount          = @($m.EmailAddresses | Where-Object { $_ -match '^smtp:' }).Count
        BaselineProxyCount  = @(($baseline.EmailAddresses -split ';') | Where-Object { $_ -match '^smtp:' }).Count
        BaselineItems       = [int]$baseline.ItemCount
        ActualItems         = $s.ItemCount
        FolderItemTotal     = $f
        ItemDelta           = $s.ItemCount - [int]$baseline.ItemCount
        BaselineSize        = $baseline.TotalItemSize
        ActualSize          = [string]$s.TotalItemSize
        BaselineHasArchive  = [bool]($baseline.HasArchive -eq 'True')
        ArchivePresent      = [bool]$arch
        ArchiveItems        = $arch.ItemCount
        LicenseCount        = @($u.AssignedLicenses).Count
        Litigation          = $m.LitigationHoldEnabled
        VerifiedAtUTC       = (Get-Date).ToUniversalTime().ToString('s')
        VerifiedBy          = $env:USERNAME
    }
}

Test-MigratedMailbox -TargetUpn 'user@target.example.com' `
                     -SourceUpn 'user@source.example.com' `
                     -BaselineCsv "$Evidence\mailbox-profile-Src.csv" |
    Tee-Object -Variable v | Format-List

$v | Export-Csv "$Evidence\post-migration-verification.csv" -NoTypeInformation -Append
```

---

## V1 — The mailbox exists and is the right object

| # | Check | Field | Pass |
|---|---|---|---|
| V1.1 | Target resolves as a mailbox | `IsUserMailbox: True` | ☐ |
| V1.2 | `ExchangeGuid` matches the discovery baseline | `GuidMatchesBaseline: True` | ☐ |
| V1.3 | Primary SMTP is the intended address | `PrimarySmtpAddress` | ☐ |
| V1.4 | Licensed | `LicenseCount` ≥ 1 | ☐ |

**STOP if V1.2 fails.** The mailbox is not the one that was migrated. Do not
continue — establish what object you are looking at.

---

## V2 — The content arrived

| # | Check | Field | Pass |
|---|---|---|---|
| V2.1 | Item count ≥ baseline | `ItemDelta` ≥ 0 | ☐ |
| V2.2 | Size comparable to baseline | `ActualSize` vs `BaselineSize` | ☐ |
| V2.3 | Skipped/bad items read and recorded | see below | ☐ |
| V2.4 | Folder structure present (not a flat Inbox) | see below | ☐ |

`[READ]` V2.3 — read the skipped items. **Not "was the count zero" — read them:**

```powershell
# Cross-tenant
Get-MigrationUserStatistics -Identity 'user@source.example.com' -IncludeSkippedItems |
    Select-Object -ExpandProperty SkippedItems |
    Select-Object Subject, Kind, FolderName, DateReceived | Format-Table -AutoSize

# Hybrid
Get-MoveRequestStatistics -Identity 'user@target.example.com' -IncludeReport |
    Select-Object -ExpandProperty Report |
    Select-Object -ExpandProperty BadItems | Format-List
```

| Field | Value |
|---|---|
| Skipped / bad item count | |
| What they were | |
| Disclosed to the client? | Yes / No — when |

> A non-zero count is not automatically a failure. Accepting it **without reading
> it** is. The requirement is that you can say what was lost.

`[READ]` V2.4 — folder structure:

```powershell
Get-MailboxFolderStatistics -Identity 'user@target.example.com' -FolderScope All |
    Select-Object FolderPath, ItemsInFolder |
    Sort-Object ItemsInFolder -Descending | Select-Object -First 20 | Format-Table -AutoSize
```

**Passing result:** the user's real folder hierarchy, not just default folders.

**STOP if V2.1 is materially negative.** Content is missing. Do not sign off, do
not begin source decommissioning, and do not let the change be closed.

---

## V3 — Addressing and mail flow to the mailbox

> Client-specific routing — connectors, transport rules, DNS, DMARC — is **out of
> scope** for this playbook. These checks cover the mailbox's own addressing only.

| # | Check | Field | Pass |
|---|---|---|---|
| V3.1 | All expected SMTP proxies present | `ProxyCount` vs `BaselineProxyCount` | ☐ |
| V3.2 | X500 from source `LegacyExchangeDN` stamped | `X500Present: True` | ☐ |
| V3.3 | UPN and primary SMTP as intended | `UpnMatchesSmtp` | ☐ |
| V3.4 | Test message delivered and read | see below | ☐ |
| V3.5 | Reply to a **pre-migration** message succeeds | see below | ☐ |

`[READ]` V3.1 — compare the actual proxy sets, not just the counts:

```powershell
$baseline = Import-Csv "$Evidence\mailbox-profile-Src.csv" |
            Where-Object { $_.PrimarySmtpAddress -eq 'user@source.example.com' }
$actual   = Get-Mailbox -Identity 'user@target.example.com'

Compare-Object ($baseline.EmailAddresses -split ';') $actual.EmailAddresses |
    Select-Object InputObject, @{ n='Side'; e={ if ($_.SideIndicator -eq '<=') { 'Baseline only' } else { 'Target only' } } }
```

**Passing result:** differences are only the ones you intended — the source
routing address dropping off, the target one appearing. Nothing a user actually
uses should be "Baseline only".

**V3.5 is the check people skip and users find.** Have the user reply to a message
received **before** the migration. If X500 is missing, this NDRs — and no other
check in this sheet catches it.

| Field | Value |
|---|---|
| Test message sent at | |
| Received at | |
| Reply to pre-migration message | Delivered / NDR |
| If NDR, action taken | |

---

## V4 — Archive

Complete only where `BaselineHasArchive: True`.

| # | Check | Field | Pass |
|---|---|---|---|
| V4.1 | Archive present on target | `ArchivePresent: True` | ☐ |
| V4.2 | Archive item count comparable to baseline | `ArchiveItems` | ☐ |
| V4.3 | Archive accessible in Outlook / OWA | manual | ☐ |

**STOP if V4.1 fails** and the source had an archive. The content is still in the
source. Treat it as a rescue —
[runbook 06](../runbooks/06-mailbox-content-rescue-and-merge.md) — **before** the
source is decommissioned.

---

## V5 — Permissions and delegation

Cross-mailbox permissions do **not** migrate cross-tenant. They must be rebuilt
and verified.

| # | Check | Pass |
|---|---|---|
| V5.1 | Full Access rebuilt against discovery `mailbox-permissions.csv` | ☐ |
| V5.2 | Send As rebuilt against `sendas-permissions.csv` | ☐ |
| V5.3 | Send on Behalf rebuilt against `sendonbehalf.csv` | ☐ |
| V5.4 | Delegate can actually open the mailbox (tested, not assumed) | ☐ |

```powershell
# [READ]
Get-MailboxPermission   -Identity 'user@target.example.com' | Where-Object { -not $_.IsInherited } |
    Select-Object User, AccessRights
Get-RecipientPermission -Identity 'user@target.example.com' |
    Where-Object { $_.Trustee -notlike 'NT AUTHORITY\*' } | Select-Object Trustee, AccessRights
```

**STOP if** the baseline had delegation and the target has none. Somebody will
discover it on Monday morning, and it will be reported as "the migration broke
everything."

---

## V6 — Client experience

| # | Check | Pass |
|---|---|---|
| V6.1 | Outlook desktop connects and completes an initial sync | ☐ |
| V6.2 | OWA opens and shows the expected folders | ☐ |
| V6.3 | Mobile device reconnects | ☐ |
| V6.4 | Free/busy visible to colleagues | ☐ |
| V6.5 | Calendar items and recurring meetings present | ☐ |
| V6.6 | Contacts present | ☐ |
| V6.7 | Rules present, or the user has been told they need rebuilding | ☐ |
| V6.8 | MDM-managed devices: the **applied** policy and its version number read **on a device**, not in the console ([why](../reference/post-move-client-issues.md#mdm-policy-changes-that-dont-reach-the-device)) | ☐ |
| V6.9 | Desktop Office signs in once and stops prompting. If not, see [the sign-in loop fix](../reference/post-move-client-issues.md#desktop-office-keeps-asking-the-user-to-sign-in) | ☐ |

```powershell
# [READ] Calendar and contacts, server-side.
Get-MailboxFolderStatistics -Identity 'user@target.example.com' -FolderScope Calendar |
    Select-Object Name, ItemsInFolder
Get-MailboxFolderStatistics -Identity 'user@target.example.com' -FolderScope Contacts |
    Select-Object Name, ItemsInFolder
```

**Passing result:** counts comparable to the source baseline.

---

## V7 — Source side

| # | Check | Pass |
|---|---|---|
| V7.1 | **Cross-tenant:** source is now a `MailUser` pointing at the target | ☐ |
| V7.1 | **Hybrid:** on-prem is now a `RemoteUserMailbox` with a `RemoteRoutingAddress` | ☐ |
| V7.2 | Source objects **left in place** — not decommissioned on cutover day | ☐ |

```powershell
# [READ] Cross-tenant
Get-SrcRecipient -Identity 'user@source.example.com' |
    Select-Object Name, RecipientTypeDetails, ExternalEmailAddress

# [READ] Hybrid
Get-OnPremRemoteMailbox -Identity 'user@contoso.com' |
    Select-Object Name, RecipientTypeDetails, RemoteRoutingAddress
```

**STOP if V7.1 fails.** The conversion did not complete. Mail may still be
delivered to the source. Do not begin decommissioning.

**V7.2 is deliberate.** The source object is the cheapest route back to evidence
if a gap surfaces on day three. Decommissioning is
[runbook 04](../runbooks/04-mailbox-deactivation-and-clear.md), days later, as its
own authorized change.

---

## V8 — Sign-off

**All boxes above ticked, or each exception recorded below with a named owner and
a date.**

### Exceptions

| # | Check | Why it did not pass | Owner | Resolve by |
|---|---|---|---|---|
| | | | | |

### Verification sign-off

> I have completed every check above against this mailbox. Where a check did not
> pass, the exception is recorded with an owner and a date. I have read the
> skipped/bad item list rather than accepting its count.

| Name | Role | Date | Signature |
|---|---|---|---|
| | | | |

### Client acceptance

| Name | Role | Date | Signature |
|---|---|---|---|
| | | | |

---

## Wave roll-up

Complete once per wave, from the individual sheets.

| Field | Value |
|---|---|
| Wave | |
| Mailboxes in wave | |
| Sheets completed | |
| Fully passed | |
| Passed with exceptions | |
| Open exceptions | |
| Source decommissioning may begin after | (date — not cutover day) |

**STOP if** "sheets completed" is fewer than "mailboxes in wave". The wave is not
verified. A sampled verification tells you nothing about the mailbox that failed —
and it is always the unsampled one.
