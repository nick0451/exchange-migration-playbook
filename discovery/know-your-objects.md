# Discovery — Know your objects

**Telling live, accidental, and stale mailboxes apart — before touching anything.**

This document exists because of one specific failure: two mailboxes existed for
one person, the wrong one was identified as the real one, and the decision was
made from the plan rather than from the objects' own counts.

**The rule:** an object's identity is established by its **own authoritative
counts** — item count, size, GUID, last activity — never by what the plan says it
should be, never by its name, and never by which one you created.

---

## K1 — The three categories

| Category | What it is | What you do with it |
|---|---|---|
| **Live** | Users are actively sending/receiving from it. It holds the current record. | Migrate it. Never destroy it. |
| **Accidental** | Created by the migration process itself — usually a mailbox auto-provisioned when a license landed on an identity before its MEU was staged. Holds little or nothing, but may have caught mail. | Rescue anything it caught, verify the rescue, then clear it. Runbook 05. |
| **Stale** | A real mailbox that nobody uses any more. Left over from a departure, a rename, or a previous project. | Decide preserve vs. destroy. Runbook 04. Do **not** migrate by default. |

**Accidental and stale are not the same thing** and must not be handled the same
way. An accidental mailbox is in the way of the migration and is cleared as part
of it. A stale mailbox is somebody's data with an unclear retention obligation,
and clearing it is a separate decision with a separate authorization.

---

## K2 — The triage read

Run this for every object where the category is not obvious. It gathers the
evidence for all three signals in one place.

`[READ]`

```powershell
function Get-ObjectTriage {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $Identity,
        [string] $Prefix = ''
    )

    $get  = "Get-${Prefix}Mailbox"
    $stat = "Get-${Prefix}MailboxStatistics"
    $rcp  = "Get-${Prefix}Recipient"

    $r = & $rcp -Identity $Identity -ErrorAction SilentlyContinue
    if (-not $r) { Write-Warning "No recipient: $Identity"; return }

    $m = & $get  -Identity $Identity -ErrorAction SilentlyContinue
    $s = if ($m) { & $stat -Identity $Identity -ErrorAction SilentlyContinue }

    [pscustomobject]@{
        Identity          = $Identity
        RecipientType     = $r.RecipientTypeDetails
        ExchangeGuid      = $m.ExchangeGuid
        ArchiveGuid       = $m.ArchiveGuid
        WhenCreatedUTC    = $r.WhenCreatedUTC
        ItemCount         = $s.ItemCount
        TotalItemSize     = $s.TotalItemSize
        DeletedItemCount  = $s.DeletedItemCount
        LastLogonTime     = $s.LastLogonTime      # weak signal - see K4
        IsDirSynced       = $r.IsDirSynced
        HoldsPresent      = [bool]($m.LitigationHoldEnabled -or $m.InPlaceHolds)
        PrimarySmtp       = $r.PrimarySmtpAddress
        ProxyAddresses    = ($r.EmailAddresses -join ';')
    }
}

# Both candidates, side by side, from the same command.
'user@contoso.com' | ForEach-Object { Get-ObjectTriage -Identity $_ -Prefix 'Src' } | Format-List
'user@contoso.com' | ForEach-Object { Get-ObjectTriage -Identity $_ -Prefix 'Tgt' } | Format-List
```

**Passing result:** a populated record for each candidate.

**STOP if** either returns nothing where you expected a mailbox. Resolve what the
object actually is before proceeding — an object you cannot read is an object you
cannot safely act on.

---

## K3 — Reading the signals

Take them in this order. Stop at the first one that gives an unambiguous answer.

### Signal 1 — Folder-level item count (strongest)

The mailbox's own count of what it holds. It cannot be faked by the plan, a name,
or a creation date.

```powershell
# [READ] Item count that includes every folder, not just the visible ones.
Get-SrcMailboxFolderStatistics -Identity user@contoso.com -FolderScope All |
    Measure-Object -Property ItemsInFolder -Sum |
    Select-Object @{n='TotalItems';e={$_.Sum}}
```

**How to read it:**

- **Thousands of items, spread across many folders** → live, or a real mailbox
  that has gone stale. Never accidental.
- **Zero to a few dozen items, concentrated in Inbox** → almost certainly
  accidental. A freshly auto-provisioned mailbox catches only what arrived after
  it appeared.
- **Zero items, zero folders beyond the defaults** → accidental, or never used.

**STOP if** the count contradicts the creation date — e.g. an object created last
Tuesday holding 40,000 items. Something has been restored, merged, or misread.
Do not guess. Establish what happened before continuing.

### Signal 2 — Creation timestamp against the project timeline

```powershell
# [READ]
Get-TgtRecipient -Identity user@contoso.com |
    Select-Object Name, RecipientTypeDetails, WhenCreatedUTC
```

**How to read it:** an object created **during the migration window**, in the
tenant where you were staging, that you did not deliberately create, is
accidental until proven otherwise.

Compare against when the licence was assigned:

```powershell
# [READ] When did licensing touch this identity?
Get-MgUser -UserId user@contoso.com -Property "createdDateTime,assignedLicenses,licenseAssignmentStates" |
    Select-Object CreatedDateTime, @{n='Skus';e={$_.AssignedLicenses.SkuId -join ';'}}
```

A mailbox whose `WhenCreatedUTC` sits minutes after a license assignment is the
textbook accidental mailbox — that is the causal chain, visible in timestamps.

### Signal 3 — Sign-in activity, both columns

```powershell
# [READ] Requires AuditLog.Read.All + Entra ID P1/P2. See D4.
Get-MgUser -UserId user@contoso.com -Property "displayName,signInActivity" |
    Select-Object DisplayName -ExpandProperty SignInActivity |
    Select-Object LastSignInDateTime, LastNonInteractiveSignInDateTime
```

**How to read it:**

- Recent **interactive** sign-in → a human uses this. Live.
- No interactive, but recent **non-interactive** → a device, a delegate, or a
  service is using it. **Still live.** This is the column that gets missed.
- Neither, for months → stale candidate. Confirm with item count and with the
  business before acting.

**STOP if** you are about to classify a mailbox as unused on interactive sign-in
alone. Shared mailboxes, resource mailboxes, and mobile-only users routinely show
no interactive sign-in and are fully live.
*Prevents: split-brain misidentification — deciding which of two mailboxes is real from a single column.*

### Signal 4 — ExchangeGuid, for collisions specifically

```powershell
# [READ] Same person, two tenants - do the GUIDs relate?
Get-SrcMailbox   -Identity user@contoso.com | Select-Object PrimarySmtpAddress, ExchangeGuid, ArchiveGuid
Get-TgtRecipient -Identity user@contoso.com | Select-Object PrimarySmtpAddress, RecipientTypeDetails, ExchangeGuid
```

**How to read it:**

- Target is a `MailUser` whose `ExchangeGuid` **matches** the source mailbox →
  correctly staged. This is what you want.
- Target is a `MailUser` whose `ExchangeGuid` is empty or **different** → staged
  wrongly. Fix the stamp; do not delete the object.
- Target is a `UserMailbox` → accidental mailbox. It has taken the identity the
  move needs. Runbook 05.

---

## K4 — Signals that do not settle it

Do not make a destroy decision on any of these alone:

| Signal | Why it is unreliable |
|---|---|
| `LastLogonTime` from `Get-MailboxStatistics` | Updated by retention assistants, indexing, and other service processes. A mailbox nobody has opened in a year can show a recent logon. |
| Display name / alias | Duplicates and accidental objects usually carry the *correct* name. That is why they are confusing. |
| "The plan says user X is in the target already" | The plan is a statement of intent. The object is a statement of fact. |
| `TotalItemSize` alone | A mailbox with a single large attachment can outweigh one with 20,000 messages. Pair size with item count. |
| Mailbox exists ⇒ mailbox is used | Auto-provisioning creates mailboxes nobody asked for. Existence proves licensing, not use. |

---

## K5 — Decision table

Read left to right. Every row requires **all** its columns to match.

| Item count | Created | Sign-in (either column) | Target type | Verdict | Runbook |
|---|---|---|---|---|---|
| High | Before project | Recent | — | **Live** | 01 / 02 |
| High | Before project | None for months | — | **Stale** | 04 |
| Near zero | During migration window | None | `UserMailbox` | **Accidental** | 05 |
| Near zero | Before project | None ever | — | **Never used** — treat as stale | 04 |
| Near zero | During window | Recent | `UserMailbox` | **Accidental, but catching live mail** | 05, rescue first |
| Anything | Anything | Anything | `MailUser`, GUID matches source | **Correctly staged** | 01 |
| Conflicting signals | | | | **STOP — escalate** | — |

**The last row is not a formality.** If item count says one thing and sign-in
activity says another, you do not yet understand the object. Destroying it is
irreversible; asking a colleague costs ten minutes.

---

## K6 — Record the verdict before acting

Every object you triage gets a row. This table is the evidence that a destructive
step later in the project was authorized against a specific, reasoned finding —
not a plan assumption.

```powershell
# [WRITE - local file only] Append a triage verdict to the evidence folder.
function Add-TriageVerdict {
    param(
        [Parameter(Mandatory)][string] $Identity,
        [Parameter(Mandatory)][ValidateSet('Live','Accidental','Stale','NeverUsed','Escalate')]
        [string] $Verdict,
        [Parameter(Mandatory)][string] $Evidence,   # the counts that drove it
        [Parameter(Mandatory)][string] $DecidedBy,
        [Parameter(Mandatory)][string] $Path
    )
    [pscustomobject]@{
        TimestampUTC = (Get-Date).ToUniversalTime().ToString('s')
        Identity     = $Identity
        Verdict      = $Verdict
        Evidence     = $Evidence
        DecidedBy    = $DecidedBy
    } | Export-Csv -Path $Path -NoTypeInformation -Append
}

Add-TriageVerdict -Identity 'user@contoso.com' -Verdict 'Accidental' `
    -Evidence 'items=3; created 2026-09-14 11:42Z, 4 min after license; no interactive or non-interactive sign-in; target type UserMailbox' `
    -DecidedBy $env:USERNAME -Path "$Evidence\triage-verdicts.csv"
```

**Passing result:** a row exists for every object before any destructive runbook
step runs against it.

**STOP if** a destructive step is about to run against an object with no triage
row. An object with no recorded verdict has not been triaged.
