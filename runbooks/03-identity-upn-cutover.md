# Runbook 03 — Identity / UPN cutover

**Changing a user's UPN and primary SMTP address, and getting the write to land
in the place that is actually authoritative.**

| | |
|---|---|
| **Applies to** | Cross-tenant and hybrid; any rename, domain change, or post-merger identity alignment |
| **Prerequisite** | [Discovery D2 and D3 complete](../discovery/00-discovery-checklist.md) — you must know each object's write authority |
| **Licensing** | None directly, but see [L3](../reference/licensing.md#l3--group-based-licensing-does-not-release-at-the-user-level) if group membership drives licensing |
| **Second person** | Required for the irreversible steps. See [escalation.md](../reference/escalation.md#steps-that-need-a-second-person) |
| **Out of scope** | DNS, MX, autodiscover records — client-specific by design |

---

## The two things that go wrong

**1. The write goes to the wrong side.** A synced user's UPN is changed in the
cloud. It appears to work. At the next sync cycle it reverts, or worse, it does
not revert and the cloud and on-prem UPNs diverge permanently.

**2. UPN and primary SMTP are treated as one value.** They are two attributes,
changed by two different cmdlets, on possibly two different sides. Changing one
and assuming the other followed is the most common cutover defect in this
playbook.

---

## Phase I0 — Establish write authority (do this first, every time)

`[READ]`

```powershell
$Upn = 'user@contoso.com'

Get-MgUser -UserId $Upn -Property @(
    'id','displayName','userPrincipalName','mail','proxyAddresses',
    'onPremisesSyncEnabled','onPremisesUserPrincipalName',
    'onPremisesSamAccountName','onPremisesDistinguishedName',
    'onPremisesImmutableId','onPremisesLastSyncDateTime'
) | Format-List
```

**Read `onPremisesSyncEnabled`. It decides everything that follows.**

| `onPremisesSyncEnabled` | Write authority | Change UPN with | Change primary SMTP with |
|---|---|---|---|
| `True` | **On-premises AD** | `Set-ADUser -UserPrincipalName` on-prem | On-prem Exchange `Set-Mailbox`/`Set-RemoteMailbox`, or the address policy |
| `False` / null | **Cloud** | `Update-MgUser -UserPrincipalName` | EXO `Set-Mailbox -WindowsEmailAddress` |

**STOP if** the answer is `True` and you were about to run a cloud cmdlet. Stop
now — go to Phase I2.

**STOP if** `onPremisesUserPrincipalName` differs from `userPrincipalName` on a
synced object. The two sides have already diverged. Find out why before adding
another change on top; see I4.

`[READ]` Confirm the target UPN suffix is a verified domain in the tenant. A UPN
cannot be set to an unverified suffix, and the error does not say so clearly:

```powershell
(Get-MgOrganization -Property verifiedDomains).VerifiedDomains |
    Select-Object Name, Type, IsDefault, IsInitial | Format-Table -AutoSize
```

**Passing result:** the intended new suffix appears with `Type: Managed` (or
`Federated` where federation is in use).

**STOP if** it is absent. Domain verification is a prerequisite, not part of this
runbook.

---

## Phase I1 — Cloud-authoritative users

Use only where I0 returned `onPremisesSyncEnabled: False`.

### I1.1 — Capture the before state

`[READ]` You cannot verify a change whose starting point you did not record.

```powershell
$before = Get-MgUser -UserId $Upn -Property 'userPrincipalName,mail,proxyAddresses,displayName'
$before | Select-Object DisplayName, UserPrincipalName, Mail,
    @{ n='Proxies'; e={ $_.ProxyAddresses -join ';' } } |
    Export-Csv "$Evidence\upn-before-$($before.Id).csv" -NoTypeInformation
$before | Format-List
```

**Passing result:** a file exists with the pre-change values.

### I1.2 — Change the UPN

`[WRITE — NO -WhatIf]` Graph cmdlets do not support `-WhatIf`. Re-read the target
immediately before running.

```powershell
$NewUpn = 'user@new.example.com'

Update-MgUser -UserId $Upn -UserPrincipalName $NewUpn
```

`[READ]`

```powershell
Get-MgUser -UserId $NewUpn -Property 'userPrincipalName,mail,proxyAddresses' | Format-List
```

**Passing result:** `userPrincipalName` is the new value and the user resolves by
it.

**STOP if** the old UPN still resolves *and* the new one does too. That is two
objects, not one renamed object.

### I1.3 — Change the primary SMTP address — separately

**This is the step that gets skipped.** The UPN change above did **not** change the
mailbox's primary SMTP address.

`[READ]` Confirm what the mailbox actually has now:

```powershell
Get-Mailbox -Identity $NewUpn |
    Select-Object DisplayName, UserPrincipalName, PrimarySmtpAddress,
                  @{ n='Addresses'; e={ $_.EmailAddresses -join ';' } } |
    Format-List
```

**If `PrimarySmtpAddress` is not what you want**, `[WRITE]`:

```powershell
# Add the new address as a secondary first, so nothing is ever without it.
Set-Mailbox -Identity $NewUpn -EmailAddresses @{ add = 'smtp:user@new.example.com' } -WhatIf

# Then promote it to primary. The OLD address is retained as a secondary
# automatically - do not remove it. See the warning below.
Set-Mailbox -Identity $NewUpn -WindowsEmailAddress 'user@new.example.com' -WhatIf
```

Re-run each without `-WhatIf` once clean.

> **Do not remove the old SMTP address.** Retaining it as a secondary is what
> keeps mail sent to the previous address flowing. Removing it causes NDRs from
> every correspondent with the old address in their autocomplete — which is all
> of them.
>
> If removing it is genuinely required, that is a
> [change-authorization](../templates/change-authorization.md) decision with a
> named risk acceptor, not a tidy-up.

`[READ]` The confirming read — **both** values, together:

```powershell
$m = Get-Mailbox -Identity $NewUpn
$u = Get-MgUser -UserId $NewUpn -Property 'userPrincipalName'

[pscustomobject]@{
    UserPrincipalName  = $u.UserPrincipalName
    PrimarySmtpAddress = [string]$m.PrimarySmtpAddress
    TheyMatch          = ($u.UserPrincipalName -ieq [string]$m.PrimarySmtpAddress)
    OldAddressRetained = [bool]($m.EmailAddresses -match [regex]::Escape($before.UserPrincipalName))
}
```

**Passing result:** both values are what you intended, and `OldAddressRetained`
is `True`.

**STOP if** `TheyMatch` is `False` and you intended them to match. You have done
half the change. Users will authenticate as one identity and send as another —
which works, confusingly, until something breaks and nobody can explain why.

---

## Phase I2 — Synced users: the write happens on-premises

Use only where I0 returned `onPremisesSyncEnabled: True`.

### I2.1 — Find the on-prem object

`[READ]` On a domain controller or a machine with the AD module:

```powershell
$immutableId = (Get-MgUser -UserId $Upn -Property onPremisesImmutableId).OnPremisesImmutableId
$guidBytes   = [Convert]::FromBase64String($immutableId)
$objectGuid  = [guid]$guidBytes

Get-ADUser -Identity $objectGuid -Properties UserPrincipalName, mail, proxyAddresses, `
    sAMAccountName, targetAddress, distinguishedName |
    Format-List Name, UserPrincipalName, mail, sAMAccountName, targetAddress, DistinguishedName
```

**Passing result:** exactly one AD user, whose `UserPrincipalName` matches the
cloud object's current UPN.

**STOP if** no AD user is found for that immutable ID. The cloud object believes
it is synced from an on-prem object that does not exist — an orphaned sync link.
Resolve that before changing anything; it is a directory problem, not a mailbox
one.

> Deriving the object from `onPremisesImmutableId` rather than searching by name
> is deliberate. Names are ambiguous during a merger; the immutable ID is the
> actual sync anchor.

### I2.2 — Change the UPN on-premises

`[WRITE]`

```powershell
$NewUpn = 'user@new.example.com'

Set-ADUser -Identity $objectGuid -UserPrincipalName $NewUpn -WhatIf
```

Re-run without `-WhatIf` when clean.

**STOP if** this errors with an untrusted-suffix message. The new UPN suffix is
not present in the AD forest. Add it to the forest's UPN suffix list first
(Active Directory Domains and Trusts) — that is a forest-level change needing
authorization.

`[READ]`

```powershell
Get-ADUser -Identity $objectGuid -Properties UserPrincipalName |
    Select-Object Name, UserPrincipalName
```

**Passing result:** the new UPN, on-premises.

### I2.3 — Change the mail attributes on-premises too

For a mailbox that has already moved to Exchange Online in hybrid, the on-prem
object is a `RemoteMailbox` and the address is still managed on-prem.

`[WRITE]` From the Exchange Management Shell:

```powershell
Set-OnPremRemoteMailbox -Identity $objectGuid `
    -EmailAddresses @{ add = 'smtp:user@new.example.com' } -WhatIf

Set-OnPremRemoteMailbox -Identity $objectGuid `
    -PrimarySmtpAddress 'user@new.example.com' -EmailAddressPolicyEnabled $false -WhatIf
```

> Setting `-EmailAddressPolicyEnabled $false` stops the address policy reverting
> your change at the next stamp. It also means this mailbox no longer receives
> future policy updates — a real trade-off. Record the decision; do not set it
> reflexively on every object.

**STOP if** the on-prem object is a `UserMailbox` rather than a `RemoteMailbox`
and you believed the mailbox had already migrated. Go back to
[runbook 02 → H5.2](02-hybrid-mailbox-move.md#h52--on-prem-is-now-a-remote-mailbox).

### I2.4 — Force a sync and wait

`[WRITE]` On the directory sync server:

```powershell
Import-Module ADSync
Start-ADSyncSyncCycle -PolicyType Delta
```

`[READ]` Confirm it completed before reading the cloud:

```powershell
Get-ADSyncScheduler | Select-Object SyncCycleEnabled, NextSyncCyclePolicyType, SyncCycleInProgress
```

**Passing result:** `SyncCycleInProgress: False`.

**STOP if** a sync cycle is still running. Reading the cloud mid-cycle gives you a
half-applied picture, and acting on it is how people end up making the same change
twice.

### I2.5 — Confirm the change landed in the cloud

`[READ]`

```powershell
$u = Get-MgUser -UserId $NewUpn -Property 'userPrincipalName,onPremisesUserPrincipalName,onPremisesLastSyncDateTime,proxyAddresses'
$m = Get-Mailbox -Identity $NewUpn -ErrorAction SilentlyContinue

[pscustomobject]@{
    CloudUpn           = $u.UserPrincipalName
    OnPremUpn          = $u.OnPremisesUserPrincipalName
    UpnSidesAgree      = ($u.UserPrincipalName -ieq $u.OnPremisesUserPrincipalName)
    LastSyncUTC        = $u.OnPremisesLastSyncDateTime
    PrimarySmtpAddress = [string]$m.PrimarySmtpAddress
    UpnMatchesSmtp     = ($u.UserPrincipalName -ieq [string]$m.PrimarySmtpAddress)
}
```

**Passing result:** `UpnSidesAgree: True`, `LastSyncUTC` after your change, and
the primary SMTP as intended.

**STOP if** `UpnSidesAgree` is `False` after a completed sync cycle. The cloud UPN
is being held by something — commonly a prior cloud-side write, or a user with a
sync error. Do **not** "fix" it in the cloud; that entrenches the divergence.
Investigate the sync error first.

*Prevents: the UPN change that silently reverts, and the one that silently does
not.*

---

## Phase I3 — Cross-tenant identity considerations

In a cross-tenant move the target identity is a **different object in a different
directory**. Nothing about the source identity carries over except what you stamp.

### I3.1 — What must be reproduced on the target

| Attribute | Why | Where handled |
|---|---|---|
| `ExchangeGuid` | The move will not run without an exact match | [Runbook 01 X2.3](01-cross-tenant-mailbox-migration.md#x23--stamp-the-migration-attributes) |
| `ArchiveGuid` | Archive fails at completion without it | Runbook 01 X2.3 |
| `LegacyExchangeDN` as X500 | Replies to historic mail, Outlook autocomplete | Runbook 01 X2.3 |
| Every SMTP proxy in use | Mail to old addresses | Runbook 01 X2.3 |
| Mailbox permissions | Do **not** migrate; must be rebuilt | Discovery D7 |
| Group memberships | Do **not** migrate | Out of scope — client-specific |

### I3.2 — The X500 check, stated plainly

`[READ]`

```powershell
$srcLegacyDn = (Get-SrcMailbox -Identity 'user@source.example.com').LegacyExchangeDN
$tgt         = Get-TgtRecipient -Identity 'user@target.example.com'

[pscustomobject]@{
    SourceLegacyDN = $srcLegacyDn
    X500Stamped    = [bool]($tgt.EmailAddresses -match [regex]::Escape($srcLegacyDn))
}
```

**Passing result:** `X500Stamped: True`.

**STOP if** `False` and the move has already completed. Every reply to a
pre-migration message will NDR, and Outlook autocomplete entries will fail. Stamp
it now:

```powershell
# [WRITE - NO -WhatIf]
Set-TgtMailbox -Identity 'user@target.example.com' -EmailAddresses @{ add = "X500:$srcLegacyDn" }
```

Then tell users to clear their autocomplete cache — the stamp fixes delivery, but
a cached entry that has already failed may need clearing on the client.

---

## Phase I4 — When the two sides have already diverged

You will find users whose cloud UPN does not match their on-prem UPN, usually from
a previous project.

`[READ]` Enumerate them all before fixing any:

```powershell
Get-MgUser -All -Property 'displayName,userPrincipalName,onPremisesUserPrincipalName,onPremisesSyncEnabled,onPremisesLastSyncDateTime' |
    Where-Object {
        $_.OnPremisesSyncEnabled -and
        $_.OnPremisesUserPrincipalName -and
        $_.UserPrincipalName -ne $_.OnPremisesUserPrincipalName
    } |
    Select-Object DisplayName, UserPrincipalName, OnPremisesUserPrincipalName, OnPremisesLastSyncDateTime |
    Tee-Object -Variable diverged |
    Export-Csv "$Evidence\upn-diverged.csv" -NoTypeInformation

"Diverged: {0}" -f @($diverged).Count
```

**Passing result:** zero, or a list you can account for.

**Do not bulk-fix this.** For each user, decide which value is correct — and that
is a business decision, because it determines what people type to sign in.

Then align by writing to the **authoritative** side (on-premises), and let it
sync. Aligning by writing to the cloud appears to work and re-diverges at the next
change.

**STOP if** the divergence count is large and its cause is unknown. A directory
with widespread UPN divergence has a sync problem underneath it. Migrating on top
of that moves the problem into the new tenant rather than leaving it behind.

---

## Phase I5 — Verify (per user, not per wave)

`[READ]` The single read that covers the whole runbook:

```powershell
function Test-IdentityCutover {
    param([Parameter(Mandatory)][string] $Upn)

    $u = Get-MgUser -UserId $Upn -Property 'displayName,userPrincipalName,onPremisesSyncEnabled,onPremisesUserPrincipalName,proxyAddresses' -ErrorAction SilentlyContinue
    if (-not $u) { Write-Warning "Not found: $Upn"; return }
    $m = Get-Mailbox -Identity $Upn -ErrorAction SilentlyContinue

    [pscustomobject]@{
        DisplayName        = $u.DisplayName
        UserPrincipalName  = $u.UserPrincipalName
        Synced             = [bool]$u.OnPremisesSyncEnabled
        OnPremUpn          = $u.OnPremisesUserPrincipalName
        SidesAgree         = (-not $u.OnPremisesSyncEnabled) -or
                             ($u.UserPrincipalName -ieq $u.OnPremisesUserPrincipalName)
        PrimarySmtpAddress = [string]$m.PrimarySmtpAddress
        UpnMatchesSmtp     = ($u.UserPrincipalName -ieq [string]$m.PrimarySmtpAddress)
        MailboxResolves    = [bool]$m
        ProxyCount         = @($m.EmailAddresses | Where-Object { $_ -clike 'smtp:*' -or $_ -clike 'SMTP:*' }).Count
    }
}

Import-Csv "$Evidence\wave1-mailboxes.csv" |
    ForEach-Object { Test-IdentityCutover -Upn $_.NewUpn } |
    Tee-Object -Variable verify | Format-Table -AutoSize

$verify | Export-Csv "$Evidence\identity-cutover-verification.csv" -NoTypeInformation
$verify | Where-Object { -not $_.SidesAgree -or -not $_.MailboxResolves }
```

**Passing result:** every row has `SidesAgree: True` and `MailboxResolves: True`,
and the final filter returns nothing.

**STOP if** the final filter returns anything. Those users are mid-change.

---

## What users will experience (tell the service desk before, not after)

A UPN change is a sign-in change. Expect, within scope of this runbook:

- Outlook, Teams and OneDrive clients prompt for re-authentication.
- Cached Outlook profiles may need recreating where the UPN was the profile
  identity.
- Mobile mail accounts re-prompt and may need removing and re-adding.
- Autocomplete entries for the user's **old address** still work — provided the
  old SMTP address was retained as a secondary (I1.3).

None of this is a fault. All of it generates tickets. Give the service desk the
list of changed users and the window **before** the change, with the expected
symptoms — a ticket that arrives explained is a fraction of the cost of one that
arrives as a mystery.

---

## Failure quick reference

| Symptom | Go to |
|---|---|
| UPN change reverted after a sync cycle | I0 — write authority; the write went to the cloud |
| Cloud and on-prem UPNs differ | I4 |
| User signs in as one identity, sends as another | I1.3 — primary SMTP not changed |
| Mail to old address NDRs | I1.3 — old address was removed |
| Replies to old mail NDR after cross-tenant move | I3.2 — X500 missing |
| "Untrusted UPN suffix" on `Set-ADUser` | I2.2 — forest UPN suffix list |
| New UPN suffix rejected in cloud | I0 — domain not verified |
