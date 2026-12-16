# Tenant setup — provisioning a lab for a live read-only pass

**What has to exist before the discovery scripts can be run against a real
tenant, and which parts only you can do.**

The [mock harness](README.md) proves the scripts' logic. It cannot prove the real
cmdlets return what the stubs return. This document covers closing that gap.

Everything here is **read-only**: no mailbox is moved, no licence is changed, no
object is deleted. The write-path runbooks (01–06) are not validated by this and
should not be rehearsed against anything holding real mail.

---

## T0 — What you need to decide first

| Question | Why it matters |
|---|---|
| One tenant or two? | One validates every discovery script. **Two** are needed for the `-Prefix Src` / `-Prefix Tgt` two-tenant path and for collision detection. |
| Lab or client tenant? | A client tenant means real people's data. Read-only or not, it needs [change authorization](../templates/change-authorization.md) and a named approver. |
| Attended or unattended? | Attended (you sign in at a browser prompt) is simpler. Unattended needs certificate auth — T3. |

**Recommendation:** two lab tenants, unattended certificate auth. One tenant
still gets you most of the value if two is a problem.

> **Microsoft 365 developer tenants:** eligibility and provisioning for the
> developer programme have changed more than once, and at times have required an
> active Visual Studio subscription. **Verify current eligibility before planning
> around it** — do not assume a free tenant is available.
>
> A paid trial tenant, or an existing internal lab, works equally well for this.

---

## T1 — Machine prerequisites

This machine currently has **none** of these installed, and PowerShell 5.1 only.

`[READ]` Confirm the starting state:

```powershell
$PSVersionTable.PSVersion
Get-Module -ListAvailable ExchangeOnlineManagement, Microsoft.Graph.Authentication |
    Select-Object Name, Version
```

`[WRITE — local machine only]`

```powershell
Install-Module ExchangeOnlineManagement -Scope CurrentUser -Force -AllowClobber
Install-Module Microsoft.Graph          -Scope CurrentUser -Force -AllowClobber
```

**Passing result:** `ExchangeOnlineManagement` 3.x or later, `Microsoft.Graph` 2.x
or later.

> **PowerShell 7 is worth installing** (`winget install Microsoft.PowerShell`).
> The scripts run correctly on 5.1 — the test suite proves it — but 7.x is where
> the Graph SDK is best supported, and its `.Count` semantics are less surprising.
> Not a blocker.

`[READ]` Confirm the scripts still parse under whichever version you install:

```powershell
Get-ChildItem ..\discovery\scripts\*.ps1 | ForEach-Object {
    $e = $null; $t = $null
    [System.Management.Automation.Language.Parser]::ParseFile($_.FullName, [ref]$t, [ref]$e) | Out-Null
    '{0,-32} {1}' -f $_.Name, $(if ($e.Count) { "FAIL: $($e[0].Message)" } else { 'OK' })
}
```

---

## T1b — Which SKU to buy

**The short version: Microsoft 365 Business Basic is not enough on its own.** It
includes Entra ID **Free**, and three of the things this lab is meant to prove
need **Entra ID P1**.

| Capability | Needs | Basic | Standard | Premium |
|---|---|---|---|---|
| Mailboxes, GUIDs, proxies, `LegacyExchangeDN`, folder stats | Exchange Online P1 | ✅ | ✅ | ✅ |
| Shared mailboxes | Exchange Online P1 | ✅ | ✅ | ✅ |
| `signInActivity` — **D4** | Entra ID P1 | ❌ | ❌ | ✅ |
| Group-based licensing — **[L3](../reference/licensing.md#l3--group-based-licensing-does-not-release-at-the-user-level)** | Entra ID P1 | ❌ | ❌ | ✅ |
| Dynamic groups — L3 escalation path | Entra ID P1 | ❌ | ❌ | ✅ |
| Archive mailbox — **[L7](../reference/licensing.md#l7--entitlements-that-are-easy-to-miss)** | Exchange Online Archiving | ❌ | ❌ | ✅ |
| Litigation hold — **[L4](../reference/licensing.md#l4--preserve-or-destroy-the-fork-that-licensing-decides)** fork | EOA / Plan 2 | ❌ | ❌ | ✅ |
| Content Search / eDiscovery export — **[L5](../reference/licensing.md#l5--ediscovery-global-admin-does-not-inherit-it)** | E3-class | ❌ | ❌ | ❌ |

> **Verify two of these against the current SKU comparison before purchasing**,
> rather than trusting this table: whether Business Basic includes an archive
> mailbox at all, and whether a single P1 seat enables `signInActivity`
> tenant-wide or only for licensed users. Microsoft's licensing terms read as
> per-user for whose data you consume; the API typically gates at tenant level.

### Recommended

**A 1-month Microsoft 365 Business Premium trial in each tenant.** The signup
creates the tenant, includes Entra ID P1 and Exchange Online Archiving, and
covers every row above except eDiscovery. Free, 25 seats, enough for the whole
pass.

**If buying outright**, mix within each tenant rather than levelling everyone up.
A lab needs roughly 5 source mailboxes and 3 target:

| Per tenant | Purpose |
|---|---|
| 4 × Business Basic | The bulk of the test mailboxes — real Exchange objects |
| 1 × Business Premium *(or Basic + an Entra ID P1 add-on)* | Unlocks sign-in activity, group-based licensing, archive and hold |

Roughly $48/month across both tenants, cancellable monthly.

### Out of reach regardless of SKU

- **The hybrid routing-address gate ([F13](../reference/failure-catalog.md))** needs
  on-premises Exchange. It is a topology requirement, not a licensing one — a
  cloud-only lab cannot reproduce it, and EXO resists removing the
  `mail.onmicrosoft.com` proxy. The mock covers that path.
- **The cross-tenant move itself** needs the cross-tenant user data migration
  add-on ([L1](../reference/licensing.md#l1--cross-tenant-mailbox-migration-license)).
  Only relevant if the goal extends past discovery to runbook 01's write path.
- **Mixed write authority (F18)** needs directory sync, not a licence.

---

## T1c — Licensing a tenant you already have

A tenant with no subscriptions is not a write-off. **Trials can be started from
inside an existing tenant** — a new tenant is not required.

**Admin centre → Billing → Purchase services → search the SKU → Start free trial.**

### First — check the tenant actually has Exchange

A tenant can hold a paid, active subscription and still have **no Exchange Online
at all**. `Microsoft 365 Apps for business` / `for enterprise` are the common
case: Office desktop apps and OneDrive, no mail. See
[L8](../reference/licensing.md#l8--licensed-does-not-mean-has-a-mailbox) / F39.

`[READ]`

```powershell
Get-MgSubscribedSku | Select-Object SkuPartNumber,
    @{n='Enabled';e={$_.PrepaidUnits.Enabled}}, ConsumedUnits | Format-Table -AutoSize

Connect-ExchangeOnline -UserPrincipalName you@tenant.onmicrosoft.com -ShowBanner:$false
Get-AcceptedDomain | Select-Object DomainName, DomainType, Default
```

**Passing result:** a `*.mail.onmicrosoft.com` domain exists — that is also the
`-TargetDeliveryDomain` value the UPN inventory needs.

**STOP if** it returns nothing or the connection is refused. There is no Exchange
organisation in this tenant; treat it as unlicensed for lab purposes and take a
trial below, however healthy the subscription list looks.

### Which trial to take

| Trial | Covers | Verdict for this lab |
|---|---|---|
| **Microsoft 365 E5** | Exchange Plan 2, Entra ID P2, archiving, litigation hold, **Content Search / eDiscovery** | **Best.** The only option that also covers [L5](../reference/licensing.md#l5--ediscovery-global-admin-does-not-inherit-it) / F4 and [runbook 06](../runbooks/06-mailbox-content-rescue-and-merge.md) |
| **Microsoft 365 Business Premium** | Exchange, Entra ID P1, archiving, hold | Fine fallback; no eDiscovery |
| **Office 365 E3** | Exchange Plan 2, eDiscovery | ❌ No Entra ID P1 — `signInActivity` still returns null |
| **Entra ID P1** (standalone, Entra portal) | P1 only | Unlocks D4 and [L3](../reference/licensing.md#l3--group-based-licensing-does-not-release-at-the-user-level), but provisions **no mailboxes** |

**One trial per SKU per tenant.** A tenant that has already consumed its Business
Premium trial will usually still offer E5 or E3 — they are tracked separately, so
check what the tenant actually offers before assuming it is unusable.

> Trial duration, seat count and availability vary by region and change over time.
> **Read what the admin centre offers** rather than planning around the figures
> here.

### Turn off recurring billing immediately

`[WRITE — billing]` **Billing → Your products → select the trial → Turn off
recurring billing.**

Trials generally take a payment method and convert to paid silently at day 30.
Do this at signup, not at day 29.

### If every trial is exhausted

**Shared mailboxes require no licence** (under 50 GB, no archive, no hold). That
makes the test corpus almost free:

| Buy | Cost | For |
|---|---|---|
| 1 × Business Basic | ~$6.48 | Provisions Exchange Online in the tenant at all |
| N × shared mailboxes | **$0** | Real GUIDs, folder stats, proxy addresses, `LegacyExchangeDN` |
| 1 × Entra ID P1 | ~$6 | `signInActivity`, group-based licensing, dynamic groups |

≈ **$12.50/month**, against ~$32 if every test mailbox is licensed.

Two caveats:

- At least one Exchange-bearing licence must exist in the tenant **first**, or the
  Exchange Online organisation is never provisioned and there is nothing to read.
- Shared mailboxes generate **no interactive sign-ins**. Ideal for the F31 case,
  but D4 needs two or three licensed users as well to produce any spread.

### Expect provisioning latency

After the trial activates and licences are assigned, mailbox provisioning is
asynchronous. `Get-Mailbox` returning nothing for the first stretch is expected —
that is [L6](../reference/licensing.md#l6--provisioning-latency-is-not-failure),
and responding by re-assigning licences is how accidental mailboxes get made.

---

## T2 — Tenant prerequisites

| # | Requirement | Why | Without it |
|---|---|---|---|
| T2.1 | **Entra ID P1 or P2** | `signInActivity` is not populated otherwise | `Get-SignInActivity.ps1` returns null for every user — the exact condition it is written to STOP on ([F32](../reference/failure-catalog.md)) |
| T2.2 | At least ~10 mailboxes with real folder structure | Item counts and folder totals are the identity signals | Triage logic is untested |
| T2.3 | At least one **shared mailbox** | Type handling, and the non-interactive sign-in case | F31 path untested |
| T2.4 | At least one mailbox with an **archive** | `ArchiveGuid` detection | F9 path untested |
| T2.5 | Some sign-in history (days, not minutes) | Staleness triage needs a spread | Every user looks identically active |
| T2.6 | Directory sync, if you want to test write authority | `onPremisesSyncEnabled` per object | `Get-DirSyncStatus.ps1` reports cloud-only for everything and the mixed-authority warning never fires |

> E5 developer/trial tenants include Entra ID P2, which covers T2.1. If you use a
> tenant without P1/P2, expect `Get-SignInActivity.ps1` to STOP — and note that
> **that is the script behaving correctly**, not a failure.

### Optional — seed the failure cases

To exercise the gates end to end rather than just the happy path. Each takes
minutes and maps to a specific catalog entry:

| Seed | Exercises |
|---|---|
| A **shared mailbox**, accessed by a delegate so it accrues non-interactive sign-ins only | F31 — the live mailbox that looks dormant |
| One mailbox with an **archive** enabled | F9 — `ArchiveGuid` detection |
| Two users sharing a **display name and alias** | F3 — collision / triage |
| One user licensed **via group** rather than directly | F22 / [L3](../reference/licensing.md#l3--group-based-licensing-does-not-release-at-the-user-level) |
| One user with **UPN ≠ primary SMTP** | F19 — two values, two writes |
| One account left **dormant** (no sign-in for months) | staleness triage needs a spread |

The last four need P1 or Premium per **T1b**; the first two work on Basic.

**Do not create any of them in a client tenant.**

> **Not seedable here:** the routing-address gate (F13). It is a hybrid
> condition — EXO will not let you remove the `mail.onmicrosoft.com` proxy from a
> cloud-only mailbox, and `EmailAddressPolicyEnabled` is an on-premises property.
> The live pass can only confirm the detection logic reads real `EmailAddresses`
> correctly; the mock covers the gate itself. See T1b.

---

## T3 — Unattended (certificate) authentication

Needed only if the scripts should run without a human at a browser prompt — a
scheduled run, or anything backgrounded. For a one-off attended pass, skip to T4.

### T3.1 — Create the certificate (your machine, local only)

`[WRITE — local machine only]`

```powershell
$cert = New-SelfSignedCertificate `
    -Subject 'CN=MigrationDiscovery' `
    -CertStoreLocation 'Cert:\CurrentUser\My' `
    -KeyExportPolicy Exportable `
    -KeySpec Signature `
    -NotAfter (Get-Date).AddYears(1)

$cert | Select-Object Subject, Thumbprint, NotAfter

# Public key only - this is what gets uploaded. Never export the private key.
Export-Certificate -Cert $cert -FilePath "$HOME\Documents\MigrationDiscovery.cer"
```

**Passing result:** a thumbprint, and a `.cer` file.

**STOP if** you are about to upload a `.pfx`. That contains the private key.
Only the `.cer` goes to the tenant.

### T3.2 — Register the application (portal — you must do this)

In the **target** tenant, Entra admin centre → App registrations → New:

1. Name it something identifiable, e.g. `Migration-Discovery`.
2. Certificates & secrets → upload the `.cer` from T3.1.
3. API permissions → **Application** permissions (not delegated):

| API | Permission | For |
|---|---|---|
| Microsoft Graph | `User.Read.All` | user inventory |
| Microsoft Graph | `Group.Read.All` | licensing groups (L3) |
| Microsoft Graph | `Directory.Read.All` | sync state |
| Microsoft Graph | `AuditLog.Read.All` | **`signInActivity`** |
| Microsoft Graph | `Organization.Read.All` | SKUs, verified domains |
| Microsoft Graph | `OnPremDirectorySynchronization.Read.All` | soft-match posture (discovery D2b) |
| Office 365 Exchange Online | `Exchange.ManageAsApp` | Exchange Online cmdlets |

4. **Grant admin consent.** The permissions do nothing until consented.
5. Assign the app a **read-only** Entra directory role — **Global Reader** is
   sufficient for everything in `/discovery`.

> **Do not assign Exchange Administrator or Global Administrator.** Everything in
> `/discovery` is read-only; a read-only role is the point. If a script fails for
> want of permission, the fix is to identify the specific permission — not to
> widen the role.

`[READ]` Record, for T3.3:

- Application (client) ID
- Directory (tenant) ID
- Certificate thumbprint from T3.1
- The tenant's `*.onmicrosoft.com` domain

### T3.3 — Connect and prove it

`[READ]`

```powershell
$AppId      = '<application-id>'
$TenantId   = '<directory-id>'
$Thumbprint = '<thumbprint-from-T3.1>'
$Org        = '<tenant>.onmicrosoft.com'

Connect-ExchangeOnline -AppId $AppId -CertificateThumbprint $Thumbprint `
    -Organization $Org -Prefix Src -ShowBanner:$false

Connect-MgGraph -ClientId $AppId -TenantId $TenantId -CertificateThumbprint $Thumbprint

Get-SrcOrganizationConfig | Select-Object Name, Identity
(Get-MgContext) | Select-Object TenantId, AppName, Scopes
```

**Passing result:** the organization you expect, and a Graph context listing the
application permissions from T3.2.

**STOP if** the organization is not the one you intended. See
[connecting.md → C2](../reference/connecting.md#c2--the-two-tenant-problem) —
running against the wrong tenant is its own failure mode ([F34](../reference/failure-catalog.md)).

**STOP if** `AuditLog.Read.All` is absent from the scopes. `Get-SignInActivity.ps1`
will STOP, correctly, and you will have learned nothing about the script.

---

## T4 — Attended alternative

Simpler, and fine for a one-off pass. Needs you at the keyboard for each prompt.

`[READ]`

```powershell
Connect-ExchangeOnline -UserPrincipalName you@tenant.onmicrosoft.com -Prefix Src -ShowBanner:$false
Connect-MgGraph -Scopes 'User.Read.All','Group.Read.All','Directory.Read.All','AuditLog.Read.All','Organization.Read.All'
```

The account needs **Global Reader** plus **View-Only Recipients** (or Global
Administrator in a lab, where the blast radius is nil).

---

## T5 — The read-only pass

`[READ]` Everything below changes nothing.

```powershell
$Evidence = "$HOME\Documents\migration-evidence\lab-$(Get-Date -Format yyyyMMdd-HHmm)"
New-Item -ItemType Directory -Path $Evidence -Force | Out-Null

cd ..\discovery\scripts
.\Get-RecipientInventory.ps1 -Prefix Src -OutputPath $Evidence
.\Get-UpnInventory.ps1       -Prefix Src -OutputPath $Evidence -TargetDeliveryDomain '<tenant>.mail.onmicrosoft.com'
.\Get-MailboxProfile.ps1     -Prefix Src -OutputPath $Evidence -IncludeFolderCounts
.\Get-SignInActivity.ps1     -OutputPath $Evidence
.\Get-DirSyncStatus.ps1      -OutputPath $Evidence
```

`-IncludeFolderCounts` walks every folder of every mailbox. On a lab tenant that
is fine. On anything large, scope it with `-Identity` first.

### What you are checking

This pass is not looking for a clean run. It is looking for the places where the
**real** cmdlets differ from the stubs:

| Check | What a problem looks like |
|---|---|
| Every script completes without a terminating error | `Cmdlet not found` → a prefix or module problem, not a script bug |
| No column is entirely blank across all rows | A property name that does not exist on the real object |
| `SizeGB` is populated and plausible | The `TotalItemSize` byte parser does not match the real string format |
| `ExchangeGuid` populated for every mailbox | Expected; an empty one is a real finding |
| `signInActivity` populated for known-active users | Null everywhere = T2.1 or the `AuditLog.Read.All` scope |
| Counts in warnings are numbers, never blank | The `.Count` bug has reappeared — see [tests/README.md](README.md) |
| Row counts match the tenant's own totals | The scripts are missing recipients — check `-ResultSize Unlimited` |

`[READ]` Reconcile against the tenant's own figures:

```powershell
'Recipients : {0}' -f @(Get-SrcRecipient -ResultSize Unlimited).Count
'Mailboxes  : {0}' -f @(Get-SrcMailbox   -ResultSize Unlimited).Count
'CSV rows   : {0}' -f @(Import-Csv "$Evidence\recipients-Src.csv").Count
```

**Passing result:** the CSV row count equals the recipient count.

---

## T6 — Feed the findings back

Anything the live pass reveals goes back into the repo, not into a note:

1. **A property that does not exist** → fix the script, then fix
   `MockM365.psm1` so the stub matches reality and the suite would have caught it.
2. **A cmdlet parameter that has changed** → fix the script and the runbook step
   that shows it.
3. **A new failure mode** → add it to
   [failure-catalog.md](../reference/failure-catalog.md) with all five fields, and
   add the preventing step to a runbook.
4. Re-run `Invoke-DiscoveryTests.ps1` — it must stay at exit 0.
5. Update the maturity table in [ROADMAP.md](../ROADMAP.md).

**The mock and the tenant are not alternatives.** Every difference the live pass
finds should end up encoded in the mock, so the next person catches it without a
tenant.

---

## What I need from you to take this further

I can install the modules, write the connection scaffolding, run the pass and
interpret the output. I cannot:

- Create a tenant, or confirm your eligibility for a developer one
- Register an Entra application or grant admin consent — both need an
  administrator signing in
- Authorize a read-only pass against a client tenant

If you provision T2 and T3.2 and give me the application ID, tenant ID and
thumbprint, the rest is mine.
