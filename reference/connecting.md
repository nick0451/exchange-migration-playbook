# Reference — Sessions, roles, and two-tenant hygiene

Read this once before your first runbook. Every runbook assumes the sessions
described here are open and that you know which one you are typing into.

---

## C1 — Modules

> **Never installed these before?** [module-setup.md](module-setup.md) is the
> step-by-step version, including the execution-policy, TLS and PSGallery
> settings that block a stock Windows build.

```powershell
# [READ] What is installed.
Get-Module -ListAvailable ExchangeOnlineManagement, Microsoft.Graph.Authentication |
    Select-Object Name, Version | Sort-Object Name, Version
```

**Passing result:** `ExchangeOnlineManagement` 3.x or later, `Microsoft.Graph` 2.x
or later.

**STOP if** `ExchangeOnlineManagement` is v2.x. Several cmdlets used in these
runbooks (and the REST-backed `Get-EXOMailbox` family) behave differently or are
absent. Upgrade first:

```powershell
# [WRITE — local machine only]
Install-Module ExchangeOnlineManagement -Scope CurrentUser -Force
Install-Module Microsoft.Graph -Scope CurrentUser -Force
```

> The MSOnline and AzureAD modules are retired. If a step you found elsewhere uses
> `Get-MsolUser` or `Set-MsolUserPrincipalName`, it is out of date — the Graph
> equivalents are used throughout this playbook.

---

## C2 — The two-tenant problem

Cross-tenant work means two Exchange Online sessions in one console. The single
most expensive mistake available to you is running a correct command against the
wrong tenant.

**Never open two unprefixed EXO sessions.** Use `-Prefix` so the tenant is visible
in every command you type.

```powershell
# [READ] Source tenant — cmdlets become Get-SrcMailbox, Get-SrcRecipient, ...
Connect-ExchangeOnline -UserPrincipalName admin@source.example.com -Prefix Src -ShowBanner:$false

# [READ] Target tenant — cmdlets become Get-TgtMailbox, Get-TgtRecipient, ...
Connect-ExchangeOnline -UserPrincipalName admin@target.example.com -Prefix Tgt -ShowBanner:$false
```

**Passing result:** `Get-SrcMailbox` and `Get-TgtMailbox` both exist and return
different organizations.

```powershell
# [READ] Prove the two sessions are the two tenants you meant.
Get-SrcOrganizationConfig | Select-Object Name, Identity
Get-TgtOrganizationConfig | Select-Object Name, Identity
```

**STOP if** the two return the same organization, or either returns an
organization you do not recognise. Disconnect everything and start again:

```powershell
Disconnect-ExchangeOnline -Confirm:$false
```

> `EXO` is a reserved prefix and will be rejected. `Src`/`Tgt` are the convention
> for this playbook — use them consistently so a colleague reading your transcript
> can tell which tenant every line hit.
>
> Graph has no prefix equivalent. `Connect-MgGraph` holds **one** context at a
> time. Before every Graph command in a cross-tenant runbook, confirm the context:
>
> ```powershell
> # [READ]
> (Get-MgContext) | Select-Object TenantId, Account, Scopes
> ```
>
> *Prevents: removing a license in the source tenant that you meant to remove in
> the target.*

---

## C3 — Graph scopes the discovery scripts need

```powershell
# [READ] — consent prompt on first use.
Connect-MgGraph -Scopes @(
    'User.Read.All',
    'Group.Read.All',
    'Directory.Read.All',
    'AuditLog.Read.All',          # required for signInActivity
    'Organization.Read.All',
    'OnPremDirectorySynchronization.Read.All'   # D2b soft-match posture
)
```

**Passing result:** `(Get-MgContext).Scopes` contains every scope above.

**STOP if** `AuditLog.Read.All` is missing. `signInActivity` will return null for
every user and your staleness triage will be silently wrong — which is worse than
having no data, because it looks like data.

For the write phases (licensing changes, UPN writes) add
`User.ReadWrite.All` and `Directory.ReadWrite.All` in a **separate, deliberate**
connect — do not carry write scopes through discovery.

---

## C4 — Security & Compliance session (rescue work only)

`Connect-ExchangeOnline` does **not** give you compliance cmdlets.

```powershell
# [READ]
Connect-IPPSSession -UserPrincipalName admin@contoso.com
Get-ComplianceSearch | Select-Object -First 1
```

**Passing result:** the command runs (an empty result is fine — an error is not).

**STOP if** it errors with an access denied. You are missing the eDiscovery
Manager role group. See [licensing.md → L5](licensing.md#l5--ediscovery-global-admin-does-not-inherit-it).

---

## C5 — On-prem session (hybrid only)

Run from the Exchange Management Shell on an Exchange server, or:

```powershell
# [READ]
$s = New-PSSession -ConfigurationName Microsoft.Exchange `
        -ConnectionUri http://exch01.contoso.local/PowerShell/ `
        -Authentication Kerberos
Import-PSSession $s -Prefix OnPrem -DisableNameChecking
Get-OnPremExchangeServer | Select-Object Name, ServerRole, AdminDisplayVersion
```

**Passing result:** your Exchange servers list, with versions.

**STOP if** the version is below Exchange 2013 CU21 / 2016 CU11 — hybrid mailbox
moves from older builds have separate prerequisites not covered here.

---

## C6 — Roles required, by activity

| Activity | Role | Where |
|---|---|---|
| Read recipients, mailbox stats | View-Only Recipients / View-Only Organization Management | EXO |
| Move requests, migration batches | Recipient Management or Organization Management | EXO |
| Create/modify migration endpoints, org relationships | Organization Management | EXO |
| Assign/remove licenses | License Administrator or User Administrator | Entra |
| Change UPN | User Administrator (or Global Admin for admin-role holders) | Entra |
| Delete user accounts | User Administrator | Entra |
| Permanently delete from Entra recycle bin | User Administrator | Entra |
| Content search + export | **eDiscovery Manager** (see L5) | Purview |
| On-prem mailbox moves | Recipient Management | On-prem Exchange |

> Global Administrator covers most of the above **except eDiscovery**. Do not
> assume it covers the last row. It does not.

---

## C7 — Transcript every session that writes

```powershell
# [WRITE — local file only]
$log = "$HOME\Documents\migration-logs\{0:yyyyMMdd-HHmm}-$env:USERNAME.txt" -f (Get-Date)
New-Item -ItemType Directory -Path (Split-Path $log) -Force | Out-Null
Start-Transcript -Path $log
```

**Passing result:** transcript path echoed back.

Stop it with `Stop-Transcript` when the phase ends, and attach the transcript to
the change record. A transcript is the difference between reconstructing what
happened from evidence and reconstructing it from memory.

*Prevents: post-incident reconstruction from memory.*
