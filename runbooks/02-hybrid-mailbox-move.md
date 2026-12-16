# Runbook 02 — Hybrid mailbox move (on-premises → Exchange Online)

**Onboarding a mailbox from on-premises Exchange to Exchange Online in a hybrid
configuration.**

| | |
|---|---|
| **Applies to** | On-prem Exchange 2013 CU21+ / 2016 / 2019, hybrid configured |
| **Prerequisite** | [Discovery complete](../discovery/00-discovery-checklist.md), all D11 rows ticked |
| **Prerequisite** | On-prem + EXO sessions per [connecting.md → C2, C5](../reference/connecting.md) |
| **Licensing** | [L6](../reference/licensing.md#l6--provisioning-latency-is-not-failure), [L7](../reference/licensing.md#l7--entitlements-that-are-easy-to-miss) |
| **Second person** | Required for the irreversible steps. See [escalation.md](../reference/escalation.md#steps-that-need-a-second-person) |
| **Out of scope** | Connectors, transport rules, MX/DNS, DMARC — client-specific by design |

---

## The one thing that goes wrong

**The routing address is missing.**

Every on-prem mailbox needs `<alias>@<tenant>.mail.onmicrosoft.com` as a secondary
proxy address before it moves. Without it, the move either refuses to complete or
completes and the mailbox stops receiving mail — and the failure surfaces to users,
not to your console.

Phase H2 is that gate. It is the reason this runbook exists.

---

## Phase H0 — Confirm the sessions

`[READ]`

```powershell
Get-OnPremExchangeServer | Select-Object Name, ServerRole, AdminDisplayVersion, Edition
Get-OrganizationConfig   | Select-Object Name, Identity      # Exchange Online
```

**Passing result:** your on-prem servers with versions, and the correct Exchange
Online organization.

**STOP if** either is wrong or absent. See [connecting.md](../reference/connecting.md).

`[READ]` Establish the target delivery domain from the tenant, not from memory:

```powershell
Get-AcceptedDomain | Where-Object { $_.DomainName -like '*.mail.onmicrosoft.com' } |
    Select-Object DomainName, DomainType, Default
```

**Passing result:** exactly one `*.mail.onmicrosoft.com` domain.

```powershell
$TargetDeliveryDomain = (Get-AcceptedDomain |
    Where-Object { $_.DomainName -like '*.mail.onmicrosoft.com' }).DomainName
$TargetDeliveryDomain
```

**STOP if** more than one returns. Pick deliberately and record which — a wrong
choice here propagates into every routing address you stamp.

`[WRITE — local file only]`

```powershell
$log = "$HOME\Documents\migration-logs\{0:yyyyMMdd-HHmm}-hybrid.txt" -f (Get-Date)
New-Item -ItemType Directory -Path (Split-Path $log) -Force | Out-Null
Start-Transcript -Path $log
```

---

## Phase H1 — Hybrid plumbing

Verify. Do not rebuild. Re-running the Hybrid Configuration Wizard against a
working hybrid to "make sure" is itself a change with tenant-wide blast radius.

### H1.1 — MRSProxy

`[READ]` On-prem:

```powershell
Get-OnPremWebServicesVirtualDirectory | Select-Object Identity, Server, MRSProxyEnabled, ExternalUrl
```

**Passing result:** `MRSProxyEnabled: True` and a resolvable `ExternalUrl` on at
least the servers that will handle the move.

**STOP if** `MRSProxyEnabled` is `False` everywhere. Moves cannot run. Enabling it
is a `[WRITE]` on a production virtual directory — authorize it, then:

```powershell
Set-OnPremWebServicesVirtualDirectory -Identity '<identity>' -MRSProxyEnabled $true -WhatIf
```

### H1.2 — Migration endpoint

`[READ]` In Exchange Online:

```powershell
Get-MigrationEndpoint | Select-Object Identity, EndpointType, RemoteServer, MaxConcurrentMigrations
```

**Passing result:** an `ExchangeRemoteMove` endpoint pointing at the on-prem
external URL host.

If absent, `[WRITE]`:

```powershell
$onPremCred = Get-Credential   # on-prem account with Recipient Management
New-MigrationEndpoint -ExchangeRemoteMove `
    -Name 'OnPrem-Hybrid' `
    -RemoteServer 'mail.contoso.com' `
    -Credentials $onPremCred `
    -WhatIf
```

`[READ]` Always test, whether you created it or found it:

```powershell
Test-MigrationServerAvailability -ExchangeRemoteMove `
    -RemoteServer 'mail.contoso.com' -Credentials $onPremCred
```

**Passing result:** `Result: Success`.

**STOP if** it fails. An endpoint that does not test clean produces move requests
that stall at `Queued` with no useful error.

### H1.3 — Organization relationship / OAuth

`[READ]`

```powershell
Get-OnPremOrganizationRelationship | Select-Object Name, DomainNames, Enabled, MailboxMoveEnabled
Get-OrganizationRelationship       | Select-Object Name, DomainNames, Enabled, MailboxMoveEnabled
```

**Passing result:** relationships exist on both sides, `Enabled: True`,
`MailboxMoveEnabled: True`.

**STOP if** `MailboxMoveEnabled` is `False` on either side.

---

## Phase H2 — THE ROUTING ADDRESS GATE

**Do not skip this. Do not sample it. Check every mailbox in the wave.**

### H2.1 — Is the address policy stamping it?

`[READ]` On-prem:

```powershell
Get-OnPremEmailAddressPolicy |
    Select-Object Name, Priority, RecipientFilter,
                  @{ n='Templates'; e={ $_.EnabledEmailAddressTemplates -join ' ; ' } } |
    Format-List
```

**Passing result:** at least one policy whose templates include
`smtp:@<tenant>.mail.onmicrosoft.com`. The Hybrid Configuration Wizard normally
adds this to the default policy.

**STOP if** no policy contains the target delivery domain template. New mailboxes
will keep being created without a routing address for the whole project. Fix the
policy before moving anything — otherwise you are stamping addresses by hand
forever.

### H2.2 — Which mailboxes are actually missing it?

`[READ]` The policy being correct does **not** mean every mailbox has the address.
Mailboxes with `EmailAddressPolicyEnabled: $false` are excluded from stamping, and
they are exactly the mailboxes somebody customised — VIPs, shared mailboxes,
anything with a special address.

```powershell
$wave = Import-Csv "$Evidence\wave1-mailboxes.csv"

$check = foreach ($row in $wave) {
    $m = Get-OnPremMailbox -Identity $row.PrimarySmtpAddress -ErrorAction SilentlyContinue
    [pscustomobject]@{
        DisplayName        = $m.DisplayName
        PrimarySmtpAddress = [string]$m.PrimarySmtpAddress
        Alias              = $m.Alias
        PolicyEnabled      = $m.EmailAddressPolicyEnabled
        HasRoutingAddress  = [bool]($m.EmailAddresses -match [regex]::Escape($TargetDeliveryDomain))
        RoutingAddress     = ($m.EmailAddresses |
                              Where-Object { $_ -match [regex]::Escape($TargetDeliveryDomain) }) -join ';'
    }
}

$check | Export-Csv "$Evidence\routing-address-check.csv" -NoTypeInformation
$missing = @($check | Where-Object { -not $_.HasRoutingAddress })

"Wave size        : {0}" -f @($check).Count
"Missing routing  : {0}" -f $missing.Count
$missing | Format-Table DisplayName, PrimarySmtpAddress, PolicyEnabled -AutoSize
```

**Passing result:** `Missing routing` is **0**.

**STOP if** it is not zero. Those mailboxes will fail. Fix them at H2.3 and re-run
this read until it returns zero.

*Prevents: mailboxes that move successfully and then silently stop receiving mail —
a failure users find before you do.*

### H2.3 — Stamp the missing ones

Two routes. Prefer the targeted one.

**Route A — per mailbox (preferred; blast radius is one object).**

`[WRITE]`

```powershell
foreach ($m in $missing) {
    $addr = '{0}@{1}' -f $m.Alias, $TargetDeliveryDomain
    Set-OnPremMailbox -Identity $m.PrimarySmtpAddress `
        -EmailAddresses @{ add = $addr } -WhatIf
}
```

Review the `-WhatIf` output, confirm each generated address is what you expect,
then re-run without `-WhatIf`.

**Route B — re-apply the address policy.**

`[WRITE — high blast radius]`

```powershell
Update-OnPremEmailAddressPolicy -Identity 'Default Policy' -WhatIf
```

> `Update-EmailAddressPolicy` re-stamps **every recipient the policy matches**,
> not just your wave. On an organization whose addresses have drifted from policy
> over the years, this can rewrite primary SMTP addresses on mailboxes that are
> not in your project.
>
> **Requires [change authorization](../templates/change-authorization.md).**
> Run Route A unless someone with authority has accepted Route B's scope in
> writing.

`[READ]` Re-run **H2.2** in full.

**Passing result:** `Missing routing` is 0.

**STOP if** not. Do not proceed on "most of them have it."

### H2.4 — Let it sync, then confirm the cloud agrees

The routing address has to reach Entra ID before the move can use it.

`[READ]`

```powershell
Get-MailUser -Identity 'user@contoso.com' |
    Select-Object Name, RecipientTypeDetails, ExternalEmailAddress,
                  @{ n='Addresses'; e={ $_.EmailAddresses -join ';' } }
```

**Passing result:** the cloud `MailUser` shows the routing address, and
`ExternalEmailAddress` points at the on-prem primary SMTP.

**STOP if** the cloud object does not yet show it. Directory sync has not run.
Wait a cycle and re-read — do **not** start the batch. A batch started against a
stale cloud object fails in a way that looks like a plumbing problem.

---

## Phase H3 — Licensing, and the same gate as cross-tenant

In hybrid, the move itself creates the cloud mailbox; the license is what keeps
it. But licensing a cloud object whose on-prem attributes are wrong can
auto-provision a mailbox **before** the move, and you are in split-brain again.

`[READ]` Before licensing, confirm the cloud object is a `MailUser`:

```powershell
Get-Recipient -Identity 'user@contoso.com' |
    Select-Object Name, RecipientTypeDetails, IsDirSynced
```

**Passing result:** `MailUser`, `IsDirSynced: True`.

**STOP if** it is a `UserMailbox` already. A cloud mailbox exists for a user whose
mailbox is supposed to be on-premises. Go to
[runbook 05](05-accidental-mailbox-remediation.md) — you have two mailboxes for
one person.

`[WRITE — NO -WhatIf]`

```powershell
Set-MgUserLicense -UserId 'user@contoso.com' `
    -AddLicenses @(@{ SkuId = '<sku-guid>' }) -RemoveLicenses @()
```

`[READ]` **The gate.** Same as cross-tenant X2.5:

```powershell
1..10 | ForEach-Object {
    $r = Get-Recipient -Identity 'user@contoso.com' -ErrorAction SilentlyContinue
    '{0:HH:mm:ss}  {1}' -f (Get-Date), $r.RecipientTypeDetails
    Start-Sleep -Seconds 60
}
```

**Passing result:** stays `MailUser` for at least 10 minutes after licensing.

**STOP — [RUNBOOK 05](05-accidental-mailbox-remediation.md) — if** it becomes
`UserMailbox` before you have run the move. Do not delete it; it may have caught
mail.

---

## Phase H4 — Move

### H4.1 — Batch CSV

`[WRITE — local file only]`

```powershell
$batchCsv = "$Evidence\hybrid-wave1.csv"
$wave | Select-Object @{ n='EmailAddress'; e={ $_.PrimarySmtpAddress } } |
    Export-Csv $batchCsv -NoTypeInformation -Encoding UTF8
Get-Content $batchCsv -TotalCount 3
```

**Passing result:** header `"EmailAddress"`, rows are on-prem primary SMTP
addresses.

### H4.2 — Create and start

`[WRITE]` In Exchange Online:

```powershell
New-MigrationBatch `
    -Name 'HybridWave1' `
    -SourceEndpoint 'OnPrem-Hybrid' `
    -CSVData ([System.IO.File]::ReadAllBytes($batchCsv)) `
    -TargetDeliveryDomain $TargetDeliveryDomain `
    -NotificationEmails 'migrations@example.com' `
    -AutoStart:$false `
    -CompleteAfter ([datetime]'2026-09-20 22:00') `
    -WhatIf
```

Re-run clean, then:

```powershell
Start-MigrationBatch -Identity 'HybridWave1'
```

> `-CompleteAfter` is a guard, not a convenience: it stops a batch finalising
> during business hours because somebody left `-AutoComplete` on. Set it to the
> start of your agreed window.

**Single mailbox alternative** — `[WRITE]`, from Exchange Online:

```powershell
New-MoveRequest -Identity 'user@contoso.com' `
    -Remote -RemoteHostName 'mail.contoso.com' `
    -RemoteCredential $onPremCred `
    -TargetDeliveryDomain $TargetDeliveryDomain `
    -SuspendWhenReadyToComplete `
    -WhatIf
```

`-SuspendWhenReadyToComplete` syncs the data but holds at 95%, so completion is a
decision you make inside the window rather than something that happens to you.

### H4.3 — Monitor

`[READ]`

```powershell
Get-MigrationBatch -Identity 'HybridWave1' |
    Format-List Identity, Status, TotalCount, SyncedCount, FailedCount

Get-MigrationUser -BatchId 'HybridWave1' |
    Select-Object Identity, Status, SkippedItemCount |
    Sort-Object Status | Format-Table -AutoSize

Get-MoveRequest | Get-MoveRequestStatistics |
    Select-Object DisplayName, Status, PercentComplete, BytesTransferred,
                  ItemsTransferred, BadItemsEncountered |
    Format-Table -AutoSize
```

**Passing result:** all users `Synced`, `FailedCount: 0`.

**STOP if** `BadItemsEncountered` is climbing. Read them before deciding anything:

```powershell
Get-MoveRequestStatistics -Identity 'user@contoso.com' -IncludeReport |
    Select-Object -ExpandProperty Report |
    Select-Object -ExpandProperty BadItems | Format-List
```

> Raising `-BadItemLimit` does not fix bad items. It agrees to lose them. If you
> raise it, record how many items and what they were, in the change record, and
> tell the client **before** completion — not after they ask where a message went.

### H4.4 — Complete

`[DESTRUCTIVE — point of no return for delivery]`

**Confirm all three first:**

- [ ] Every user `Synced`, `FailedCount: 0`
- [ ] Bad items read and accepted in writing if non-zero
- [ ] Cutover window open, change authorization signed

```powershell
Complete-MigrationBatch -Identity 'HybridWave1' -WhatIf
Complete-MigrationBatch -Identity 'HybridWave1'
```

**What makes this irreversible:** the on-prem mailbox is converted to a remote
mailbox pointing at Exchange Online. Mail delivery moves to the cloud. Going back
means an offboarding move — a separate project.

**What must exist first:** a clean `Synced` state and your discovery baseline.
There is no rollback; there is only not completing a batch that is not clean.

---

## Phase H5 — Verify

### H5.1 — Cloud mailbox exists and matches

`[READ]`

```powershell
Get-Mailbox -Identity 'user@contoso.com' |
    Format-List Name, RecipientTypeDetails, ExchangeGuid, PrimarySmtpAddress,
                @{ n='Addresses'; e={ $_.EmailAddresses -join ';' } }
```

**Passing result:** `UserMailbox`, `ExchangeGuid` equal to the on-prem value from
the discovery baseline, primary SMTP unchanged.

**STOP if** the primary SMTP address changed. Something re-stamped it — usually an
address policy in the cloud. Users' addresses changing during a migration is an
incident, not a detail.

### H5.2 — On-prem is now a remote mailbox

`[READ]`

```powershell
Get-OnPremRemoteMailbox -Identity 'user@contoso.com' |
    Format-List Name, RecipientTypeDetails, RemoteRoutingAddress, ExchangeGuid
```

**Passing result:** `RecipientTypeDetails: RemoteUserMailbox`, with
`RemoteRoutingAddress` = `<alias>@<tenant>.mail.onmicrosoft.com`.

**STOP if** it is still `UserMailbox` on-prem, or `RemoteRoutingAddress` is empty.
The conversion did not complete. Mail will be delivered on-premises to a mailbox
that no longer holds the user's data. This is urgent.

### H5.3 — Item count against the baseline

`[READ]`

```powershell
$baseline = Import-Csv "$Evidence\mailbox-profile-onprem.csv" |
            Where-Object { $_.PrimarySmtpAddress -eq 'user@contoso.com' }
$after = Get-MailboxStatistics -Identity 'user@contoso.com'

[pscustomobject]@{
    BaselineItems = [int]$baseline.ItemCount
    MigratedItems = $after.ItemCount
    Delta         = $after.ItemCount - [int]$baseline.ItemCount
    BadItems      = (Get-MoveRequestStatistics -Identity 'user@contoso.com' -ErrorAction SilentlyContinue).BadItemsEncountered
}
```

**Passing result:** `Delta` zero or slightly positive; `BadItems` zero, or a number
you have already recorded and disclosed.

**STOP if** `Delta` is materially negative. Read the move report before declaring
success.

### H5.4 — Archive

`[READ]`

```powershell
Get-Mailbox -Identity 'user@contoso.com' | Select-Object ArchiveGuid, ArchiveState, ArchiveStatus
Get-MailboxStatistics -Identity 'user@contoso.com' -Archive | Select-Object ItemCount, TotalItemSize
```

**Passing result:** where the source had an archive, the target has one with a
comparable item count.

**STOP if** the archive is missing. Check the Plan 2 entitlement
([L7](../reference/licensing.md#l7--entitlements-that-are-easy-to-miss)) — an
archive cannot land on a Plan 1 target.

### H5.5 — Full checklist

Complete [templates/post-migration-verification.md](../templates/post-migration-verification.md).

```powershell
Stop-Transcript
```

---

## Phase H6 — What stays behind

After a hybrid move, the on-prem object **remains** as a `RemoteUserMailbox`. That
is correct and permanent while directory sync is in place.

**Do not delete it.** Deleting the on-prem object deletes the synced cloud
identity, and the cloud mailbox with it. If on-prem Exchange is being
decommissioned entirely, that is its own project with its own runbook — it is not
a cleanup step at the end of this one.

**STOP if** anyone proposes removing on-prem objects "now the mailboxes have
moved." Ask where identity is authoritative afterwards. If the answer is not
immediate and specific, the answer is no.

---

## Failure quick reference

| Symptom | Go to |
|---|---|
| Move stalls at `Queued` | H1.2 — endpoint test |
| Move completes, user stops receiving mail | H2 — routing address |
| Cloud object was a mailbox before the move | [Runbook 05](05-accidental-mailbox-remediation.md) |
| On-prem still `UserMailbox` after completion | H5.2 — urgent |
| Primary SMTP changed during move | H5.1 — address policy |
| Archive missing after move | H5.4, [L7](../reference/licensing.md#l7--entitlements-that-are-easy-to-miss) |
| Bad items climbing | H4.3 — read them, do not raise the limit blindly |
