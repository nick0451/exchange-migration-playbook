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
| **Field status** | H4.1–H4.4 and H5.1–H5.2 have been run on a live hybrid engagement, across three production waves. H0–H3 and H6 have not yet been run from this document |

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

### H2.0 — Build the wave file from the directory, not from a list of names

Wave lists usually arrive as display names. In the field, roughly one name in
twelve didn't match the directory exactly, because of professional suffixes,
nicknames and middle initials. Users in different divisions were also on
different primary domains, so a typed address is wrong more often than a
looked-up one.

`[READ]` In Exchange Online. Put the names one per line in `wave1-names.txt`:

```powershell
$names = Get-Content "$Evidence\wave1-names.txt" | Where-Object { $_.Trim() }
$resolved = foreach ($n in $names) {
    $f = $n.Trim() -replace "'", "''"
    $r = @(Get-EXORecipient -Filter "DisplayName -like '$f*'" -ResultSize 10)
    if ($r.Count -eq 1) {
        [pscustomobject]@{ Requested = $n; DisplayName = $r[0].DisplayName; PrimarySmtpAddress = [string]$r[0].PrimarySmtpAddress; RecipientTypeDetails = $r[0].RecipientTypeDetails; Result = 'OK' }
    } else {
        [pscustomobject]@{ Requested = $n; DisplayName = ($r.DisplayName -join ' | '); PrimarySmtpAddress = ''; RecipientTypeDetails = ''; Result = $(if ($r.Count) { "AMBIGUOUS ($($r.Count))" } else { 'NOT FOUND' }) }
    }
}
$resolved | Format-Table Requested, DisplayName, RecipientTypeDetails, Result -AutoSize
```

**Passing result:** every row `OK`, and every `RecipientTypeDetails` is
`MailUser`. Before a hybrid move, that's the synced cloud object of an on-prem
mailbox.

**STOP if** any row is `NOT FOUND` or `AMBIGUOUS`. Resolve it with whoever sent
the list, by full name or address. Don't guess. **STOP if** any row resolves to
`UserMailbox`. That person already has a cloud mailbox; see H5.5 and
[runbook 05](05-accidental-mailbox-remediation.md).

`[WRITE — local file only]` Only once every row is `OK`:

```powershell
$resolved | Select-Object DisplayName, PrimarySmtpAddress | Export-Csv "$Evidence\wave1-mailboxes.csv" -NoTypeInformation
```

*Prevents: a wave that silently drops the names that didn't match, or moves the wrong person with a similar name. See [F60](../reference/failure-catalog.md#f60--a-wave-list-that-arrives-as-display-names).*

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

### H2.5 — Proxies on domains the tenant doesn't accept

Address policies often stamp a proxy on an internal, non-routable domain. Most
users carrying one move normally. Some fail at initial sync with:

> `You can't use the domain <domain> because it's not an accepted domain for your organization.`

`[READ]` Which users in the wave carry such a proxy. Run it where both sessions
are loaded: accepted domains come from **Exchange Online**, and mailboxes from
**on-prem**:

```powershell
$accepted = @((Get-AcceptedDomain).DomainName)
$unaccepted = foreach ($row in $wave) {
    $m = Get-OnPremMailbox -Identity $row.PrimarySmtpAddress
    $bad = @($m.EmailAddresses | ForEach-Object { "$_" } | Where-Object { $_ -match '^smtp:' -and ($_ -replace '^smtp:[^@]*@','') -notin $accepted })
    if ($bad) { [pscustomobject]@{ DisplayName = $m.DisplayName; PrimarySmtpAddress = [string]$m.PrimarySmtpAddress; PolicyEnabled = $m.EmailAddressPolicyEnabled; Unaccepted = $bad -join ';' } }
}
$unaccepted | Export-Csv "$Evidence\unaccepted-proxies.csv" -NoTypeInformation
$unaccepted | Format-Table DisplayName, PolicyEnabled, Unaccepted -AutoSize
```

**Passing result:** a list you have recorded. This is **not a STOP**.

**What was observed, and what wasn't proven:** in the field, nearly every
mailbox carried such a proxy, and only a few failed. Every one that failed had
previously been through dual-mailbox remediation
([runbook 05](05-accidental-mailbox-remediation.md)). Users without that history
completed in every wave. **The cause isn't proven.** Cross-reference this list
with remediation history, and expect failures there, but don't pre-emptively
change everyone. The fix is per mailbox, and only if the user fails: H4.3. See
[F59](../reference/failure-catalog.md#f59--a-proxy-on-a-domain-the-tenant-does-not-accept).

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

`[READ]` In Exchange Online: leftover **completed** move requests. A user moved
earlier (a pilot, or offboarded back on-prem) still carries the finished
request, and a new move for them fails with:

> `Mailbox '<guid>' has a completed move request associated with it. Before you create a new move request for the mailbox, run the Remove-MoveRequest cmdlet to clear the completed move request.`

```powershell
@(foreach ($a in $wave.PrimarySmtpAddress) { $r = Get-MoveRequest -Identity $a -ErrorAction SilentlyContinue; if ($r) { $s = Get-MoveRequestStatistics -Identity $a; [pscustomobject]@{ User = $a; Status = $r.Status; Direction = $s.Direction; CompletionTimestamp = $s.CompletionTimestamp } } }) | Format-Table -AutoSize
```

**Passing result:** nothing returned. Any row is an existing request for a wave member: `Completed` ones block the new move.

`[WRITE]` For each wave member listed. This clears the **request record** only,
not the mailbox:

```powershell
Remove-MoveRequest -Identity 'user@contoso.com' -WhatIf
Remove-MoveRequest -Identity 'user@contoso.com'
```

**STOP if** a listed user's `Direction` is `Push` (offboarded back on-prem) and
you didn't know they had been moved before. Confirm where their mailbox
actually is (H5.5) before moving them again.

*Observed on `New-MoveRequest`. Not yet observed on `New-MigrationBatch`, but
expect the same. See [F58](../reference/failure-catalog.md#f58--a-completed-move-request-blocks-the-next-move).*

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

> **Staging more batches adds queue, not speed.** The migration endpoint caps
> concurrent moves (`MaxConcurrentMigrations`; the default observed was 20).
> Users beyond the cap queue and start as slots free up. In the field, a few
> dozen mailboxes of several GB each took most of a working day to initially
> sync through one on-prem server. Stage early and let the queue run
> overnight. Size each day's **completions** by the per-user follow-up work
> (H5, client issues), not by sync time.
>
> ```powershell
> Get-MigrationEndpoint -Identity 'OnPrem-Hybrid' | Format-List MaxConcurrentMigrations, MaxConcurrentIncrementalSyncs   # [READ]
> ```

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

**Passing result:** all users `Synced`, `FailedCount: 0`, **and** skipped items
read and dispositioned (below).

#### Skipped items: read them before you agree to skip them

Users with `SkippedItemCount` above 0 need **per-user approval**. A batch-level
complete does **not** release them. They stay `Synced`, and the batch reads
`NeedsApproval`. Skipped items are neither failures nor bad items, so the
passing result above doesn't catch them.

`[READ]` What kind of items were skipped, per user:

```powershell
Get-MigrationUser -BatchId 'HybridWave1' | Where-Object { $_.SkippedItemCount -gt 0 } | ForEach-Object { $id = $_.Identity; Get-MigrationUserStatistics -Identity $id -IncludeSkippedItems | Select-Object -ExpandProperty SkippedItems | Group-Object Kind | ForEach-Object { [pscustomobject]@{ User = $id; Kind = $_.Name; Count = $_.Count } } } | Tee-Object -Variable skipped | Format-Table -AutoSize
```

**Passing result:** only permission kinds. The kinds observed in the field were
`CorruptFolderACL`, `CorruptMailboxSecurityDescriptor` and
`CorruptUserSecurityDescriptor`. All were permissions for principals that no
longer resolve.

**STOP if** any other kind appears. Those are **items**, not permissions. Treat
them as bad items: list them, and disclose them to the client before
completion.

`[READ]` On-prem: prove the mailbox-level entries are orphans:

```powershell
Get-OnPremMailboxPermission -Identity 'user@contoso.com' | Where-Object { -not $_.IsInherited -and $_.User -notlike 'NT AUTHORITY\*' } | Select-Object User, AccessRights
```

**Passing result:** the skipped permission entries are raw SIDs (`S-1-5-21-…`).
In the field, the count of `CorruptMailboxSecurityDescriptor` entries equalled
the count of raw-SID Full Access entries on every mailbox checked.

**STOP if** a **named** principal appears where you expected only SIDs. That's a
live grant, not an orphan. Record it and re-grant it at
[verification V5](../templates/post-migration-verification.md#v5--permissions-and-delegation)
before you approve.

The approval itself is at H4.4. See
[F56](../reference/failure-catalog.md#f56--skipped-items-park-the-completion).

#### A user fails with "not an accepted domain"

This is the H2.5 condition. Observed fix, per mailbox, **only for users who
failed**:

```powershell
# [WRITE] On-prem. Takes this one mailbox off its address policy, so it no longer
# receives policy-driven address changes. Record it in the change log.
Set-OnPremMailbox -Identity 'user@contoso.com' -EmailAddressPolicyEnabled $false -WhatIf
Set-OnPremMailbox -Identity 'user@contoso.com' -EmailAddresses @{ remove = 'smtp:user@internal.example' } -WhatIf
```

Re-run both without `-WhatIf`. **Policy first, then the address.** Removing the
address while `EmailAddressPolicyEnabled` is `True` appears to work, and then
the policy stamps it back within minutes.

```powershell
# [READ] On-prem. Confirm it STAYED gone, a few minutes later:
Get-OnPremMailbox -Identity 'user@contoso.com' | Select-Object -ExpandProperty EmailAddresses
```

Then run a delta sync on the sync server (`Start-ADSyncSyncCycle -PolicyType
Delta`), wait for it to finish, and restart the user:

```powershell
Start-MigrationUser -Identity 'user@contoso.com'   # [WRITE] Exchange Online
```

**Observed:** a user fixed this way synced and **completed** normally, so the
fix holds through completion.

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
- [ ] **Skipped items read at H4.3, and only permission kinds remain**
- [ ] Cutover window open, change authorization signed

`[WRITE]` **Approve skipped items per user first.** Approval doesn't cut anyone
over, so it's safe to do ahead of the window:

```powershell
Set-MigrationUser -Identity 'user@contoso.com' -ApproveSkippedItems -WhatIf
Set-MigrationUser -Identity 'user@contoso.com' -ApproveSkippedItems
```

**Order matters:** approve, **then** complete. A batch-level complete doesn't
release users who still need approval. A final sync can also surface new
skipped items and park a user again, so re-read H4.3 if anyone stays `Synced`.

```powershell
Complete-MigrationBatch -Identity 'HybridWave1' -WhatIf
Complete-MigrationBatch -Identity 'HybridWave1'
```

#### After you issue the complete: read the move, not the batch

For several minutes after completion, `Get-MigrationUser` can still show
`Synced` for users whose move has finished or is finishing. The two views update
on different schedules. In the field, the batch stayed `Completing` for a
quarter of an hour while all but one user were already `Completed`. The last
one was the wave's largest mailbox.

`[READ]` Before you intervene on any user who looks stuck:

```powershell
Get-MoveRequestStatistics -Identity 'user@contoso.com' | Select-Object DisplayName, Status, StatusDetail, PercentComplete
```

These states at completion are normal and need **no action**:
`IncrementalSync`, `ContentVerificationFinalSync`, `Cleanup`.

**Act only if** `StatusDetail` shows a suspended or failed state, or
`PercentComplete` has not moved for 15–20 minutes. Otherwise wait. **Don't**
re-issue the complete or re-approve because nothing changed in two minutes. See
[F57](../reference/failure-catalog.md#f57--the-migration-user-view-lags-the-move-at-completion).

**What makes this irreversible:** the on-prem mailbox is converted to a remote
mailbox pointing at Exchange Online. Mail delivery moves to the cloud. Going back
means an offboarding move — a separate project.

**What must exist first:** a clean `Synced` state and your discovery baseline.
There is no rollback; there is only not completing a batch that is not clean.

#### After every wave: per-mailbox client controls

`[WRITE]` *Not yet field-run.* A per-mailbox setting, such as one that blocks
a client, only reaches mailboxes that exist in Exchange Online when it runs. If
the project applies one, re-apply it to **each wave's** completed users. For
example (*verify the parameter against current Microsoft documentation*):

```powershell
Set-CASMailbox -Identity 'user@contoso.com' -OneWinNativeOutlookEnabled $false -WhatIf
```

See [post-move-client-issues.md](../reference/post-move-client-issues.md).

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

### H5.5 — Where every user actually is

**Run this after any rollback, partial wave, or pilot, and before planning the
next wave.** A rollback list with "if the move completed, offboard; otherwise
just remove the request" beside a name is a condition somebody has to **read**.
In the field, nobody did: the user stayed a cloud mailbox for weeks, with
client problems nobody could explain.

`[READ]` Exchange Online: who actually has a cloud mailbox:

```powershell
Get-EXOMailbox -ResultSize Unlimited -RecipientTypeDetails UserMailbox,SharedMailbox | Select-Object DisplayName, PrimarySmtpAddress, RecipientTypeDetails | Sort-Object DisplayName
```

`[READ]` On-prem, per user. `UserMailbox` means the mailbox is on-prem;
`RemoteUserMailbox` means it's in the cloud:

```powershell
Get-OnPremRecipient -Identity 'user@contoso.com' | Select-Object Name, RecipientTypeDetails
```

**Passing result:** each user is exactly one of: on-prem `UserMailbox` with a
cloud `MailUser`, or on-prem `RemoteUserMailbox` with a cloud `UserMailbox`. It
matches the project's record of who has moved.

**STOP if** anyone's real location differs from the record. Correct the record
first, then decide what to do, using
[know-your-objects.md](../discovery/know-your-objects.md). Never act on the plan's
version. See [F61](../reference/failure-catalog.md#f61--a-rollback-verified-by-plan-not-by-object).

### H5.6 — Full checklist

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
| Batch says `NeedsApproval`; some users stay `Synced` after complete | H4.3 skipped items, then H4.4 approve per user |
| User shows `Synced` minutes after complete | H4.4 — read `Get-MoveRequestStatistics` before doing anything |
| "has a completed move request associated with it" | H4.1 — leftover request |
| "not an accepted domain for your organization" | H2.5, then H4.3 fix |
| Wave list names don't resolve | H2.0 |
| Nobody is sure whether a user moved | H5.5 |
| Office keeps prompting for sign-in after the move | [post-move-client-issues.md](../reference/post-move-client-issues.md) |
