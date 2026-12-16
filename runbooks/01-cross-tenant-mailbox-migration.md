# Runbook 01 — Cross-tenant mailbox migration

**Moving mailboxes from one Microsoft 365 tenant to another, using native
cross-tenant mailbox migration.**

| | |
|---|---|
| **Applies to** | Tenant-to-tenant mailbox moves |
| **Prerequisite** | [Discovery complete](../discovery/00-discovery-checklist.md), all D11 rows ticked |
| **Prerequisite** | Two prefixed EXO sessions per [connecting.md → C2](../reference/connecting.md#c2--the-two-tenant-problem) |
| **Licensing** | [L1](../reference/licensing.md#l1--cross-tenant-mailbox-migration-license), [L6](../reference/licensing.md#l6--provisioning-latency-is-not-failure), [L7](../reference/licensing.md#l7--entitlements-that-are-easy-to-miss) |
| **Second person** | Required for the irreversible steps. See [escalation.md](../reference/escalation.md#steps-that-need-a-second-person) |
| **Out of scope** | Mail routing, connectors, DNS, DMARC — client-specific by design |

> **Feature parameters change.** Cross-tenant mailbox migration has evolved
> through preview and GA. Where a step says *verify against current Microsoft
> documentation*, do that — do not trust this file's parameter list over the
> vendor's.

---

## The one thing that goes wrong

**A license lands on a target identity before its mail-enabled user is staged.**
Exchange Online auto-provisions a mailbox. The identity the move needs is now
occupied by an empty mailbox, the batch fails, and you are in
[runbook 05](05-accidental-mailbox-remediation.md).

Every gate in phase X2 exists to stop that.

---

## Phase X0 — Confirm you are in the right two tenants

`[READ]`

```powershell
Get-SrcOrganizationConfig | Select-Object Name, Identity
Get-TgtOrganizationConfig | Select-Object Name, Identity
(Get-MgContext) | Select-Object TenantId, Account, Scopes
```

**Passing result:** two different organizations, both recognised, and a Graph
context pointed at the **target** tenant.

**STOP if** the two EXO sessions return the same organization, or the Graph
context is the source tenant. Disconnect everything and reconnect.
*Prevents: a correct command run against the wrong tenant — the most expensive
single mistake available in this runbook.*

`[WRITE — local file only]` Start a transcript. Every phase from here writes.

```powershell
$log = "$HOME\Documents\migration-logs\{0:yyyyMMdd-HHmm}-xtenant.txt" -f (Get-Date)
New-Item -ItemType Directory -Path (Split-Path $log) -Force | Out-Null
Start-Transcript -Path $log
```

---

## Phase X1 — Tenant pair trust (one-time per tenant pair)

Done once, by a senior engineer, before any batch. If it already exists, verify
it rather than rebuilding it.

### X1.1 — Verify before you build

`[READ]`

```powershell
Get-SrcOrganizationRelationship | Select-Object Name, DomainNames, MailboxMoveEnabled, MailboxMoveCapability, MailboxMovePublishedScopes, Enabled
Get-TgtOrganizationRelationship | Select-Object Name, DomainNames, MailboxMoveEnabled, MailboxMoveCapability, Enabled
Get-TgtMigrationEndpoint | Select-Object Identity, EndpointType, RemoteTenant, ApplicationId
```

**Passing result (if already configured):**

- Source relationship: `MailboxMoveEnabled: True`, `MailboxMoveCapability: RemoteOutbound`, `MailboxMovePublishedScopes` naming the permitted group, `DomainNames` containing the **target tenant ID**.
- Target relationship: `MailboxMoveEnabled: True`, `MailboxMoveCapability: Inbound`, `DomainNames` containing the **source tenant ID**.
- A migration endpoint of type `ExchangeRemoteMove` naming the source tenant.

**If all three are present and correct, skip to Phase X2.**

**STOP if** a relationship exists but `MailboxMoveEnabled` is `False`, or the
capability is wrong. Do not create a second relationship — fix the existing one.
Duplicate relationships for the same tenant pair cause non-obvious batch failures.

### X1.2 — Target tenant: application identity

The target tenant registers an Entra application holding the `Mailbox.Migration`
permission; the source tenant admin consents to it. The application secret is
stored in Azure Key Vault, and the migration endpoint references the secret's URI
— not the secret itself.

**This is a tenant-level change in both tenants.** It requires a completed
[change-authorization form](../templates/change-authorization.md) signed by
someone with authority in **each** tenant.

`[WRITE — NO -WhatIf]` Portal and Graph work, performed by a senior engineer:

1. Target tenant — register the application; add the `Mailbox.Migration`
   permission; create a client secret.
2. Target tenant — store the secret in Azure Key Vault; record the secret **URI**.
3. Source tenant — a Global Administrator grants admin consent via the consent URL
   for that application.

`[READ]` Confirm consent actually landed, in the **source** tenant:

```powershell
# Graph context must be the SOURCE tenant for this read.
Get-MgServicePrincipal -Filter "appId eq '<application-id>'" |
    Select-Object DisplayName, AppId, Id
```

**Passing result:** a service principal exists in the source tenant for that
application ID.

**STOP if** nothing returns. Consent has not been granted, whatever the portal
showed. The batch will fail at authentication with an error that does not say so.

> Reset your Graph context back to the target tenant before continuing, and
> re-read `(Get-MgContext).TenantId` to prove it.

### X1.3 — Source tenant: scope group

Only mailboxes in this group may be migrated. It is the source tenant's safety
boundary — the thing that stops a misconfigured batch reaching mailboxes nobody
agreed to move.

`[WRITE]`

```powershell
# Dry run first.
New-SrcDistributionGroup -Name 'MigrationScope-ToTarget' -Type Security -WhatIf

# Execute.
New-SrcDistributionGroup -Name 'MigrationScope-ToTarget' -Type Security

# Add only the in-scope mailboxes, from the discovery evidence - not by hand.
Import-Csv "$Evidence\in-scope-mailboxes.csv" | ForEach-Object {
    Add-SrcDistributionGroupMember -Identity 'MigrationScope-ToTarget' `
        -Member $_.PrimarySmtpAddress -ErrorAction Continue
}
```

`[READ]` Confirm the membership equals the scope, exactly:

```powershell
$inScope = (Import-Csv "$Evidence\in-scope-mailboxes.csv").PrimarySmtpAddress | Sort-Object
$members = (Get-SrcDistributionGroupMember -Identity 'MigrationScope-ToTarget' -ResultSize Unlimited).PrimarySmtpAddress | Sort-Object
Compare-Object $inScope $members
```

**Passing result:** `Compare-Object` returns **nothing**. The group is exactly the
scope.

**STOP if** it returns anything. `=>` means a mailbox is in the group that is not
in scope — remove it. `<=` means an in-scope mailbox will be silently skipped by
the batch.

### X1.4 — Organization relationships

`[WRITE]` Source tenant — publishes the scope outbound:

```powershell
$TargetTenantId = '<target-tenant-guid>'
$AppId          = '<application-id>'

New-SrcOrganizationRelationship `
    -Name 'CrossTenantMoveOut' `
    -DomainNames $TargetTenantId `
    -Enabled:$true `
    -MailboxMoveEnabled:$true `
    -MailboxMoveCapability 'RemoteOutbound' `
    -MailboxMovePublishedScopes 'MigrationScope-ToTarget' `
    -OAuthApplicationId $AppId `
    -WhatIf
```

`[WRITE]` Target tenant — accepts inbound:

```powershell
$SourceTenantId = '<source-tenant-guid>'

New-TgtOrganizationRelationship `
    -Name 'CrossTenantMoveIn' `
    -DomainNames $SourceTenantId `
    -Enabled:$true `
    -MailboxMoveEnabled:$true `
    -MailboxMoveCapability 'Inbound' `
    -WhatIf
```

Re-run each without `-WhatIf` once the dry run is clean.

`[READ]` Read both back:

```powershell
Get-SrcOrganizationRelationship -Identity 'CrossTenantMoveOut' | Format-List Name, DomainNames, Enabled, MailboxMoveEnabled, MailboxMoveCapability, MailboxMovePublishedScopes
Get-TgtOrganizationRelationship -Identity 'CrossTenantMoveIn'  | Format-List Name, DomainNames, Enabled, MailboxMoveEnabled, MailboxMoveCapability
```

**Passing result:** every field matches what you set, and `DomainNames` holds the
**other** tenant's ID on each side.

**STOP if** `DomainNames` holds a domain name rather than a tenant GUID, or holds
the tenant's own ID. Both are common typos and both fail at batch time with
unhelpful errors.
*Prevents: the "provisioning isn't done until verified" failure, applied to
tenant-level config.*

### X1.5 — Migration endpoint (target tenant)

`[WRITE]`

```powershell
New-TgtMigrationEndpoint `
    -Name 'XTenant-Source' `
    -ExchangeRemoteMove `
    -RemoteTenant 'sourcetenant.onmicrosoft.com' `
    -ApplicationId $AppId `
    -AppSecretKeyVaultUrl 'https://<vault>.vault.azure.net/secrets/<secret>/<version>'
```

> *Verify the parameter set against current Microsoft documentation before
> running.* `-AppSecretKeyVaultUrl` and `-RemoteTenant` in particular have
> changed shape across releases.

`[READ]`

```powershell
Test-TgtMigrationServerAvailability -Endpoint 'XTenant-Source'
```

**Passing result:** `Result: Success`.

**STOP if** it fails. Do not create a batch against an endpoint that does not
test clean. Read the error: authentication failures point back to X1.2 consent;
"tenant not found" points at X1.4 `DomainNames`.

---

## Phase X2 — Stage target objects (the gate that prevents split-brain)

**Order is not negotiable. Do not assign a license before the MEU exists.**

For each mailbox in scope:
**create MEU with matching ExchangeGuid** → **stamp addresses** → **license** →
**confirm still a MailUser** → only then batch.

### X2.1 — Read the source values you must reproduce

`[READ]`

```powershell
$SourceUpn = 'user@source.example.com'

$src = Get-SrcMailbox -Identity $SourceUpn
$src | Format-List DisplayName, Alias, PrimarySmtpAddress, ExchangeGuid, ArchiveGuid,
                   ArchiveState, LegacyExchangeDN, RecipientTypeDetails

# The source routing address the target MEU must point at.
$SourceRouting = ($src.EmailAddresses |
    Where-Object { $_ -clike 'smtp:*mail.onmicrosoft.com' } |
    Select-Object -First 1) -replace '^smtp:', ''
$SourceRouting
```

**Passing result:** `ExchangeGuid` is a non-empty GUID, and `$SourceRouting`
resolves to an address at the source tenant's `.mail.onmicrosoft.com` domain.

**STOP if** `ExchangeGuid` is empty — the mailbox cannot be staged.

**STOP if** `$SourceRouting` is empty. The source mailbox has no routing address;
mail will not follow the move. Add it to the source mailbox first and re-read.

**STOP if** `ArchiveState` is `Local` but `ArchiveGuid` is empty, or vice versa.
An inconsistent archive state fails the batch at completion, after hours of sync.

### X2.2 — Create the target object as a MailUser

`[WRITE]`

```powershell
$TargetUpn     = 'user@target.example.com'
$TargetPrimary = 'user@target.example.com'

New-TgtMailUser `
    -Name $src.Name `
    -DisplayName $src.DisplayName `
    -Alias $src.Alias `
    -MicrosoftOnlineServicesID $TargetUpn `
    -ExternalEmailAddress $SourceRouting `
    -PrimarySmtpAddress $TargetPrimary `
    -Password (Read-Host -AsSecureString 'Initial password') `
    -WhatIf
```

Re-run without `-WhatIf` when clean.

> If the target identity is synced from on-premises AD, **do not create it here**.
> Create it on-prem and let it sync — a cloud-created object that collides with a
> synced one is its own incident. See
> [runbook 03](03-identity-upn-cutover.md) for where the write has to happen.

### X2.3 — Stamp the migration attributes

`[WRITE — NO -WhatIf]` `Set-MailUser` does not support `-WhatIf` for all of these.
Re-read the target object immediately before running.

```powershell
Set-TgtMailUser -Identity $TargetUpn `
    -ExchangeGuid $src.ExchangeGuid `
    -ArchiveGuid  $src.ArchiveGuid `
    -EmailAddresses @{ add = "X500:$($src.LegacyExchangeDN)" }
```

Then add every source proxy address that belongs on the target. Take them from
the discovery inventory, not from memory:

```powershell
$proxies = $src.EmailAddresses |
    Where-Object { $_ -clike 'smtp:*' -and $_ -notlike '*mail.onmicrosoft.com' }

foreach ($p in $proxies) {
    Set-TgtMailUser -Identity $TargetUpn -EmailAddresses @{ add = $p } -ErrorAction Continue
}
```

**What the X500 is for:** without `LegacyExchangeDN` stamped as an X500 address,
replies to pre-migration mail and Outlook autocomplete entries fail with
"undeliverable — the address is no longer valid". It is invisible until the first
user tries to reply to an old thread, and by then you are in remediation.

`[READ]` Confirm the stamp:

```powershell
Get-TgtMailUser -Identity $TargetUpn |
    Format-List Name, RecipientTypeDetails, ExchangeGuid, ArchiveGuid,
                ExternalEmailAddress, PrimarySmtpAddress, EmailAddresses
```

**Passing result:** all four of these are true —

1. `RecipientTypeDetails` is `MailUser`
2. `ExchangeGuid` **exactly equals** the source mailbox's `ExchangeGuid`
3. `ArchiveGuid` matches the source (or both are empty)
4. `EmailAddresses` contains `X500:<source LegacyExchangeDN>`

**STOP if** any one of the four fails. The batch will fail, and it will fail after
consuming migration time and a cross-tenant license unit.

`[READ]` Prove the GUID match mechanically rather than by eye:

```powershell
$s = Get-SrcMailbox  -Identity $SourceUpn
$t = Get-TgtMailUser -Identity $TargetUpn

[pscustomobject]@{
    ExchangeGuidMatch = ($s.ExchangeGuid -eq $t.ExchangeGuid)
    ArchiveGuidMatch  = ($s.ArchiveGuid  -eq $t.ArchiveGuid)
    X500Present       = [bool]($t.EmailAddresses -match [regex]::Escape($s.LegacyExchangeDN))
    TargetIsMailUser  = ($t.RecipientTypeDetails -eq 'MailUser')
}
```

**Passing result:** all four `True`.
*Prevents: comparing two 36-character GUIDs by eye.*

### X2.4 — License the target identity

**Only now.** See [L1](../reference/licensing.md#l1--cross-tenant-mailbox-migration-license).

`[WRITE — NO -WhatIf]` Graph licensing does not support `-WhatIf`.

```powershell
# Confirm the Graph context is the TARGET tenant. Again.
(Get-MgContext).TenantId

$mailboxSku   = '<sku-guid-from-Get-MgSubscribedSku>'
$migrationSku = '<cross-tenant-migration-sku-guid>'

Set-MgUserLicense -UserId $TargetUpn `
    -AddLicenses @(
        @{ SkuId = $mailboxSku },
        @{ SkuId = $migrationSku }
    ) -RemoveLicenses @()
```

### X2.5 — THE GATE

`[READ]` Wait for provisioning to settle, then read the type.
Latency is expected — see [L6](../reference/licensing.md#l6--provisioning-latency-is-not-failure).

```powershell
1..15 | ForEach-Object {
    $r = Get-TgtRecipient -Identity $TargetUpn -ErrorAction SilentlyContinue
    '{0:HH:mm:ss}  {1}' -f (Get-Date), $r.RecipientTypeDetails
    Start-Sleep -Seconds 60
}
```

**Passing result:** `MailUser`, consistently, for at least 15 minutes after
licensing.

**STOP — GO TO [RUNBOOK 05](05-accidental-mailbox-remediation.md) — if** it
becomes `UserMailbox`.

An accidental mailbox has provisioned. **Do not delete it yet** — it may already
have caught inbound mail, and deleting it before rescue destroys that mail. Runbook
05 handles it in the right order.

*Prevents: the unverified-provisioning failure.*

---

## Phase X3 — Run the batch

### X3.1 — Build the batch CSV from evidence

`[WRITE — local file only]`

```powershell
$batchCsv = "$Evidence\batch-wave1.csv"

Import-Csv "$Evidence\in-scope-mailboxes.csv" |
    Select-Object @{ n = 'EmailAddress'; e = { $_.TargetPrimarySmtpAddress } } |
    Export-Csv -Path $batchCsv -NoTypeInformation -Encoding UTF8

Get-Content $batchCsv -TotalCount 3
```

**Passing result:** the first line is exactly `"EmailAddress"` and every row
carries the **target MEU's primary SMTP address**.

That form is used because it is unambiguous — it is guaranteed to resolve in the
tenant where the batch runs. **The requirement is not which domain the address is
in; it is that every row resolves to the staged MailUser in the target.** X3.2
proves that per row, and that proof is the gate.

> **Why this is stated as a test rather than a rule.** Source-domain addresses
> may *also* resolve in the target, because [X2.3](#x23--stamp-the-migration-attributes)
> stamps every source proxy address onto the target MEU. Whether a given CSV
> works therefore depends on how the MEU was staged — which is exactly why the
> runbook verifies resolution instead of asserting an address form.
>
> If you have observed a specific failure tied to address form, capture the
> verbatim error and the staging state that produced it, and add it then.
> See [F41](../reference/failure-catalog.md).

### X3.2 — Pre-flight every row

`[READ]` Run the X2.3 verification across the whole batch. Ten minutes here saves
a failed overnight run.

```powershell
# Resolve each row in the TARGET tenant - that is the requirement, whatever
# address form the CSV uses - then follow ExternalEmailAddress back to the source.
$scope = Get-SrcDistributionGroupMember -Identity 'MigrationScope-ToTarget' -ResultSize Unlimited

$results = Import-Csv $batchCsv | ForEach-Object {
    $addr = $_.EmailAddress
    $t = Get-TgtRecipient -Identity $addr -ErrorAction SilentlyContinue
    $srcRouting = ([string]$t.ExternalEmailAddress) -replace '^(?i)smtp:', ''
    $s = if ($srcRouting) { Get-SrcMailbox -Identity $srcRouting -ErrorAction SilentlyContinue }

    [pscustomobject]@{
        Address          = $addr
        TargetFound      = [bool]$t
        TargetType       = $t.RecipientTypeDetails
        SourceFound      = [bool]$s
        SourceAddress    = [string]$s.PrimarySmtpAddress
        GuidMatch        = ($s -and $t -and $s.ExchangeGuid -eq $t.ExchangeGuid)
        InScopeGroup     = [bool]($scope | Where-Object { $_.PrimarySmtpAddress -eq [string]$s.PrimarySmtpAddress })
        Ready            = $false
    }
}

$results | ForEach-Object {
    $_.Ready = $_.SourceFound -and $_.TargetFound -and
               $_.TargetType -eq 'MailUser' -and $_.GuidMatch -and $_.InScopeGroup
}

$results | Export-Csv "$Evidence\batch-preflight.csv" -NoTypeInformation
$results | Where-Object { -not $_.Ready } | Format-Table -AutoSize
"Ready: {0} of {1}" -f @($results | Where-Object Ready).Count, @($results).Count
```

**Passing result:** `Ready` equals the total, and the "not ready" table is empty.

**STOP if** any row is not ready. Fix it, or remove it from this wave. Do not run
a batch containing a row you know will fail — a partially failing batch is
substantially harder to reason about than a smaller clean one.

### X3.3 — Create the batch

`[WRITE]` Run in the **target** tenant.

```powershell
New-TgtMigrationBatch `
    -Name 'Wave1' `
    -SourceEndpoint 'XTenant-Source' `
    -CSVData ([System.IO.File]::ReadAllBytes($batchCsv)) `
    -TargetDeliveryDomain 'targettenant.onmicrosoft.com' `
    -NotificationEmails 'migrations@example.com' `
    -AutoStart:$false `
    -WhatIf
```

Re-run without `-WhatIf`, then start it deliberately:

```powershell
Start-TgtMigrationBatch -Identity 'Wave1'
```

> `-AutoStart:$false` then an explicit start is the convention here: it gives you
> one last read of the batch's parsed contents before data moves.
>
> *Verify `-TargetDeliveryDomain` against current Microsoft documentation* —
> whether it takes `<tenant>.onmicrosoft.com` or `<tenant>.mail.onmicrosoft.com`
> has varied.

### X3.4 — Monitor to sync completion

`[READ]`

```powershell
Get-TgtMigrationBatch -Identity 'Wave1' | Format-List Identity, Status, TotalCount, ActiveCount, SyncedCount, FinalizedCount, FailedCount

Get-TgtMigrationUser -BatchId 'Wave1' |
    Select-Object Identity, Status, SkippedItemCount |
    Sort-Object Status | Format-Table -AutoSize
```

**Passing result:** batch `Status: Synced`, every user `Synced`, `FailedCount: 0`.

**STOP if** any user is `Failed`. Read the actual error before retrying:

```powershell
Get-TgtMigrationUserStatistics -Identity 'user@source.example.com' -IncludeReport |
    Select-Object -ExpandProperty Report |
    Select-Object -ExpandProperty Failures |
    Select-Object -Last 5 | Format-List
```

Common causes, in the order you should check them:

| Error shape | Cause | Fix |
|---|---|---|
| `MailboxGuidMismatch` / target object mismatch | ExchangeGuid not stamped, or wrong | X2.3 |
| Target is a mailbox, not a MailUser | Accidental mailbox | [Runbook 05](05-accidental-mailbox-remediation.md) |
| Access denied / authentication | Consent or endpoint | X1.2, X1.5 |
| User not in published scope | Missing from scope group | X1.3 |
| Archive-related failure at completion | ArchiveGuid or Plan 2 missing on target | X2.3, [L7](../reference/licensing.md#l7--entitlements-that-are-easy-to-miss) |

**Do not "retry and see".** Each retry consumes time and can consume a license
unit. Read the failure, fix the cause, then retry.

### X3.5 — Complete

**This is the cutover moment.** Mail delivery changes tenant here.

`[DESTRUCTIVE — point of no return for routing]`

**Before running, confirm all three:**

- [ ] Batch status is `Synced` with `FailedCount: 0`
- [ ] Change authorization signed, cutover window open
- [ ] Discovery baseline `mailbox-profile-Src.csv` is to hand for the X4 comparison

```powershell
Complete-TgtMigrationBatch -Identity 'Wave1' -WhatIf
Complete-TgtMigrationBatch -Identity 'Wave1'
```

**What makes this irreversible:** completion converts the **source** mailbox to a
mail-enabled user pointing at the target. The source mailbox object, as a mailbox,
is gone. Reversing means migrating back — a fresh project, not an undo.

**What must exist first:** the batch at `Synced` with zero failures, and the
discovery baseline captured. Reversal is not a rollback plan; the plan is to not
complete a batch that is not clean.

`[READ]`

```powershell
Get-TgtMigrationBatch -Identity 'Wave1' | Select-Object Identity, Status, FinalizedCount, FailedCount
```

**Passing result:** `Status: Completed`, `FinalizedCount` equals the batch size,
`FailedCount: 0`.

---

## Phase X4 — Verify (provisioning is not done until verified)

Run for **every** migrated mailbox. Not a sample.

### X4.1 — Target is now a real mailbox

`[READ]`

```powershell
Get-TgtMailbox -Identity $TargetUpn |
    Format-List Name, RecipientTypeDetails, ExchangeGuid, ArchiveGuid, PrimarySmtpAddress, EmailAddresses
```

**Passing result:** `RecipientTypeDetails` is `UserMailbox`, `ExchangeGuid`
unchanged from the source value, X500 present.

### X4.2 — Item counts match the baseline

The verification that actually proves the data arrived.

`[READ]`

```powershell
$baseline = Import-Csv "$Evidence\mailbox-profile-Src.csv" |
            Where-Object { $_.PrimarySmtpAddress -eq $SourceUpn }

$after = Get-TgtMailboxStatistics -Identity $TargetUpn

[pscustomobject]@{
    Mailbox        = $TargetUpn
    BaselineItems  = [int]$baseline.ItemCount
    MigratedItems  = $after.ItemCount
    Delta          = $after.ItemCount - [int]$baseline.ItemCount
    BaselineSize   = $baseline.TotalItemSize
    MigratedSize   = [string]$after.TotalItemSize
}
```

**Passing result:** `Delta` is zero or slightly **positive** — mail delivered
during the sync window legitimately increases the count.

**STOP if** `Delta` is negative by more than a handful of items. Items were
skipped. Read the skipped-item report before telling anyone the move succeeded:

```powershell
Get-TgtMigrationUserStatistics -Identity $SourceUpn -IncludeSkippedItems |
    Select-Object -ExpandProperty SkippedItems |
    Select-Object Subject, Kind, FolderName, DateReceived | Format-Table -AutoSize
```

Some skipped items are expected and harmless (corrupt items, oversize messages).
The requirement is that you **read the list and can say what was skipped** — not
that the list is empty.

*Prevents: "the job said done" being accepted as verification.*

### X4.3 — Source is now a mail-enabled user

`[READ]`

```powershell
Get-SrcRecipient -Identity $SourceUpn |
    Select-Object Name, RecipientTypeDetails, ExternalEmailAddress
```

**Passing result:** `MailUser`, with `ExternalEmailAddress` pointing at the
target tenant's routing address.

**STOP if** it is still a `UserMailbox`. The completion did not finish cleanly.
Do **not** start decommissioning the source.

### X4.4 — Archive

`[READ]` Only where the source had one.

```powershell
Get-TgtMailbox -Identity $TargetUpn | Select-Object ArchiveGuid, ArchiveState, ArchiveStatus
Get-TgtMailboxStatistics -Identity $TargetUpn -Archive |
    Select-Object ItemCount, TotalItemSize
```

**Passing result:** archive present, item count comparable to the baseline's.

**STOP if** the source had an archive and the target does not. The archive content
is still in the source tenant; treat it as a rescue —
[runbook 06](06-mailbox-content-rescue-and-merge.md).

### X4.5 — Full checklist

Complete [templates/post-migration-verification.md](../templates/post-migration-verification.md)
per mailbox. **The move is not done until it passes.**

`[WRITE — local file only]` Stop the transcript and file it with the change record.

```powershell
Stop-Transcript
```

---

## Phase X5 — Source decommission

**Not part of this runbook, and not the same day.**

Leave the source objects in place until post-migration verification has passed for
every mailbox and the client has had working days — not hours — to report problems.
Then go to [runbook 04](04-mailbox-deactivation-and-clear.md).

**STOP if** anyone asks you to remove source licenses on cutover night to save
cost. The source mail-enabled user is your only cheap route back to evidence if a
verification gap surfaces on day three. The saving is days of licensing; the risk
is unrecoverable data.

---

## Failure quick reference

| Symptom | Go to |
|---|---|
| Target became `UserMailbox` before the batch | [Runbook 05](05-accidental-mailbox-remediation.md) |
| Batch fails with GUID mismatch | X2.3 |
| Batch fails with access denied | X1.2, then X1.5 |
| User silently skipped by the batch | X1.3 scope group |
| Replies to old mail bounce after cutover | X2.3 — X500 missing |
| Archive absent on target | X4.4, then [runbook 06](06-mailbox-content-rescue-and-merge.md) |
| Item count short after completion | X4.2 — read the skipped items |
