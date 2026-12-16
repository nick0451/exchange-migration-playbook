# Reference — Installing the modules

**Appendix. Getting a workstation ready to run the discovery scripts, from
nothing.**

Written for someone who has not done this before. If you already have
ExchangeOnlineManagement 3.x and the Graph modules working, skip to
[connecting.md](connecting.md).

Everything here is a **local machine change**. Nothing touches a tenant.

---

## M0 — What you need, and why

| Module | Used by | Without it |
|---|---|---|
| `ExchangeOnlineManagement` | Every EXO step — D1, D1c, D3, D5, D7 | No `Connect-ExchangeOnline`, no `Get-Mailbox` |
| `Microsoft.Graph.Authentication` | All Graph steps | No `Connect-MgGraph` |
| `Microsoft.Graph.Users` | D2, D4 | No `Get-MgUser` |
| `Microsoft.Graph.Identity.DirectoryManagement` | D2, D2b, D6 | No `Get-MgOrganization`, `Get-MgSubscribedSku` |
| `Microsoft.Graph.Groups` | L3 licensing checks | No `Get-MgGroup` |

> **Install the four Graph sub-modules, not the whole `Microsoft.Graph`
> meta-module.** The meta-module pulls in around forty modules, takes a long time
> to install, and makes every `Import-Module` slow afterwards. The four above are
> all this playbook uses.

---

## M1 — Check what you already have

`[READ]`

```powershell
$PSVersionTable.PSVersion
```

```powershell
Get-Module -ListAvailable ExchangeOnlineManagement, Microsoft.Graph.* | Select-Object Name, Version | Sort-Object Name, Version
```

**Passing result:** `ExchangeOnlineManagement` 3.0.0 or later, and the four Graph
modules at 2.x or later.

**STOP if** `ExchangeOnlineManagement` is 2.x. Several cmdlets behave differently
or are absent. Upgrade at M4.

**STOP if** PowerShell is below 5.1. Nothing here will work.

---

## M2 — Prepare PowerShell to install anything

Three settings block installation on a stock or locked-down Windows build. All
three are per-user and reversible.

`[WRITE — local machine only]`

```powershell
Set-ExecutionPolicy -ExecutionPolicy RemoteSigned -Scope CurrentUser
```

Lets locally-created scripts run. Without it the discovery scripts refuse to
start with *"running scripts is disabled on this system"*.

```powershell
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
```

Forces TLS 1.2 for this session. On older Windows builds the PowerShell Gallery
connection fails without it, and the error talks about the repository being
unreachable rather than about TLS.

```powershell
Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Scope CurrentUser -Force
Set-PSRepository -Name PSGallery -InstallationPolicy Trusted
```

Stops the *"untrusted repository — are you sure?"* prompt on every install, which
is the thing most likely to stall an unattended run.

> `-Scope CurrentUser` throughout. **Do not install these machine-wide on a
> client server.** A per-user install needs no elevation and leaves nothing
> behind for the next person.

---

## M3 — Remove the retired modules first

`[READ]` Check whether they are present:

```powershell
Get-Module -ListAvailable MSOnline, AzureAD, AzureADPreview | Select-Object Name, Version
```

**If anything returns:** MSOnline and AzureAD are retired. Beyond being
unsupported, having them loaded alongside the Graph modules causes confusing
cmdlet conflicts — two modules claiming similar nouns, and the one that answers
depends on import order.

`[WRITE — local machine only]`

```powershell
Uninstall-Module MSOnline -AllVersions -ErrorAction SilentlyContinue
Uninstall-Module AzureAD -AllVersions -ErrorAction SilentlyContinue
```

**STOP if** uninstall fails because another process has the module loaded. Close
every PowerShell window and retry. Do not force it while a session is open.

---

## M4 — Install

`[WRITE — local machine only]`

```powershell
Install-Module ExchangeOnlineManagement -Scope CurrentUser -Force -AllowClobber
```

```powershell
'Microsoft.Graph.Authentication','Microsoft.Graph.Users','Microsoft.Graph.Identity.DirectoryManagement','Microsoft.Graph.Groups' | ForEach-Object { Install-Module $_ -Scope CurrentUser -Force -AllowClobber }
```

Expect a few minutes. The Graph modules are large.

**Already installed but out of date?** `Update-Module <name>` rather than
re-installing.

---

## M5 — Verify before you connect to anything

`[READ]`

```powershell
Get-Module -ListAvailable ExchangeOnlineManagement, Microsoft.Graph.Authentication, Microsoft.Graph.Users, Microsoft.Graph.Identity.DirectoryManagement, Microsoft.Graph.Groups | Select-Object Name, Version | Sort-Object Name
```

**Passing result:** all five listed, EXO at 3.x or later.

`[READ]` Confirm the cmdlets actually resolve:

```powershell
'Connect-ExchangeOnline','Connect-MgGraph','Get-MgUser','Get-MgOrganization','Get-MgSubscribedSku','Get-MgGroup' | ForEach-Object { '{0,-28} {1}' -f $_, $(if (Get-Command $_ -ErrorAction SilentlyContinue) { 'OK' } else { 'MISSING' }) }
```

**Passing result:** every line `OK`.

**STOP if** anything is `MISSING` while M5's first command listed the module. The
module is installed but not importable — usually an execution policy or a partial
install. `Import-Module <name> -Force` and read the error it gives you.

`[READ]` Confirm the discovery scripts themselves parse — two seconds, and it
catches a bad copy before a client session is involved:

```powershell
Get-ChildItem .\*.ps1 | ForEach-Object { $e=$null; $t=$null; [System.Management.Automation.Language.Parser]::ParseFile($_.FullName,[ref]$t,[ref]$e) | Out-Null; '{0,-34} {1}' -f $_.Name, $(if($e.Count){"FAIL line $($e[0].Extent.StartLineNumber)"}else{'OK'}) }
```

**Passing result:** every script `OK`.

---

## M6 — Connect, and confirm which client you are in

**Do this in the order below.** Signing in to Graph and Exchange Online as
different accounts is easy and the symptom is a report that looks fine and
describes the wrong tenant.

`[READ]` Exchange Online:

```powershell
Connect-ExchangeOnline -ShowBanner:$false
```

A browser window opens. **Sign in with the account for this client.**

```powershell
Get-AcceptedDomain | Where-Object { $_.Default } | Format-Table DomainName, DomainType -AutoSize
```

**Passing result:** the default domain is the client you intend.

**STOP if** it is a different client. `Disconnect-ExchangeOnline -Confirm:$false`
and start again. A read-only session against the wrong tenant still produces
evidence that gets filed against the wrong engagement.

`[READ]` Microsoft Graph:

```powershell
Connect-MgGraph -Scopes 'User.Read.All','Group.Read.All','Directory.Read.All','AuditLog.Read.All','Organization.Read.All','OnPremDirectorySynchronization.Read.All'
```

Another browser window. Sign in **as the same account**.

```powershell
(Get-MgOrganization -Property 'displayName,verifiedDomains') | Select-Object DisplayName, @{n='DefaultDomain';e={($_.VerifiedDomains | Where-Object IsDefault).Name}}
```

`[READ]` **The cross-check.** Graph and Exchange authenticate separately, so
prove they landed in the same place:

```powershell
$gph = (Get-MgContext).TenantId; $exo = @(Get-ConnectionInformation | ForEach-Object { $_.TenantId } | Select-Object -Unique); [pscustomobject]@{ Graph = $gph; ExchangeOnline = ($exo -join ', '); Match = ($exo -contains $gph) }
```

**Passing result:** `Match: True`.

**STOP if** `False`. The two sessions are in different tenants. Everything after
this point would mix two clients' data in one evidence folder.
`Disconnect-MgGraph` and reconnect with the right account.

> `Get-DirSyncStatus.ps1` runs this cross-check itself and warns, so you get a
> second chance even if this step is skipped. It warns rather than blocks — see
> the no-gating rule in [the checklist](../discovery/00-discovery-checklist.md).

---

## M7 — When it goes wrong

| Symptom | Cause | Fix |
|---|---|---|
| *"running scripts is disabled on this system"* | Execution policy | M2, first command |
| *"Unable to resolve package source"* / gallery unreachable | TLS 1.2 not enabled | M2, second command |
| Prompted *"untrusted repository"* on every install | PSGallery not trusted | M2, third block |
| *"Administrator rights are required"* | Missing `-Scope CurrentUser` | Re-run with it |
| Module listed by `Get-Module -ListAvailable` but cmdlet missing | Not importable | `Import-Module <name> -Force` and read the error |
| Odd cmdlet conflicts, wrong module answering | MSOnline / AzureAD still present | M3 |
| `Connect-MgGraph` fails, app disabled | Tenant hardening disables *Microsoft Graph Command Line Tools* | Not fixable locally. D4 and D6 move to the admin centre — record the deviation |
| Browser opens to the wrong account | Cached sign-in | Use a private window, or `Disconnect-MgGraph` / `Disconnect-ExchangeOnline -Confirm:$false` first |
| Script fails on a line near `param(` | The file does not parse — usually a bad copy | M5, last command |

---

## Which steps need which session

**This depends on the migration type, and getting it wrong does not produce an
error. It produces an empty result that reads as a pass.**

In a hybrid org, before any mailbox has moved, the mailboxes are **on-prem**.
In the cloud the same people are `MailUser` objects. So every per-mailbox read
— size, item count, folder counts, permissions, delegation, mobile devices —
returns almost nothing when it is run against Exchange Online, and returns it
without complaining.

| Step | Cross-tenant | Hybrid, before the move |
|---|---|---|
| D-1 session identity | EXO, both tenants | EXO **and** on-prem EMS |
| D1 recipient inventory | EXO, both tenants | On-prem EMS (source) **and** EXO (target) |
| D1a collision / gap check | EXO | Reads D1's two CSVs — see the note in D1a |
| D1b staged MEU audit | EXO, both tenants | **Does not apply** |
| D1c everything not a user mailbox | EXO | On-prem EMS, **and** EXO for cloud-only groups |
| D2 directory sync status | Graph; Entra Connect health on the sync server, if a tenant syncs | Graph; Entra Connect health on the sync server |
| D2b soft-match posture | Graph | Graph |
| D2c licensing on synced attributes | Entra admin centre | Entra admin centre |
| D3 UPN and proxy inventory | EXO, source | **On-prem EMS.** EXO reads the synced mirror and is valid for address checks only |
| D3a RemoteRoutingAddress audit | — | **On-prem EMS** |
| D3b what else keys on the UPN | Entra admin centre | Entra admin centre |
| D4 sign-in activity | Graph | Graph |
| D5 mailbox profile baseline | EXO, source | **On-prem EMS** |
| D6 licensing readiness | EXO **and** Graph | EXO **and** Graph |
| D7 permissions, delegation, mobile devices | EXO, source | **On-prem EMS** (Send-As via `Get-ADPermission`); ActiveSync org settings in EXO |
| D10a public folders | EXO | **On-prem EMS** |
| D10b service and catch-all identities | EXO | On-prem EMS |
| D10c archives, retention and holds | EXO, source | **On-prem EMS** |

### The tell that you are on the wrong side

**A denominator far smaller than D1's recipient count.** If D1 counted 150
recipients and D3 reports "0 of 2", you are reading the wrong side — not
passing.

`Get-UpnInventory.ps1` warns about this itself: when a session holds many mail
users and almost no mailboxes, it says so and names the reads that have to move
on-prem. But it can only warn about its own output. D5 and D7 have no
equivalent check yet, so when any of them returns near-empty output, confirm
the session before recording a pass. An empty `sendas-permissions.csv` from the
cloud side of a hybrid is not "no delegation" — it is no data.
