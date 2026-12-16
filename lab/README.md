# Lab access

**One command, no prompts, a couple of seconds — on-prem Exchange, Exchange
Online and Graph.**

```powershell
.\Connect-Lab.ps1 -Mode Hybrid
```

Or dot-source it at the top of any working script, which is the normal pattern:

```powershell
. "$PSScriptRoot\..\lab\Connect-Lab.ps1" -Mode Hybrid -Quiet
Get-OnPremMailbox -ResultSize Unlimited | Measure-Object
```

---

## Why it reconnects every time

The agent driving this runs **each command in a fresh PowerShell process**.
Variables, modules and sessions do not survive between calls. So "automated
access" cannot mean a long-lived console — it has to mean *reconnect in one
line, non-interactively, fast*.

Two consequences shape everything here:

- **No interactive prompts, ever.** Cloud uses certificate auth; on-prem uses a
  DPAPI-stored credential. A single `Get-Credential` prompt stalls the run.
- **Session reuse where possible.** The on-prem session is created named and
  left disconnected; the next run reconnects to it rather than rebuilding.
  `-Force` tears it down and starts fresh.

---

## Setup — three steps, once

### 1. Store the on-prem credential

```powershell
.\Save-LabCredential.ps1
```

DPAPI-encrypted, written to `%LOCALAPPDATA%\ExchangeMigrationLab\OnPrem.cred.xml`.
Decryptable only by this Windows user on this machine.

It is deliberately **not** in the repo and **not** under `Documents`, which is
often OneDrive-synced — an encrypted credential still has no business leaving
the machine.

> Use an account with Exchange **Recipient Management**, or **View-Only
> Organization Management** for discovery only. Not Domain Admin. The runbooks
> are written against least privilege; the lab should prove that holds.

### 2. Fill in `lab.config.psd1` (copied from `lab.config.example.psd1`)

Replace every `CHANGEME`. `Connect-Lab.ps1` refuses to run while any remain and
names the exact key, rather than failing later with something unhelpful.

No secrets go in that file — it is safe in the repo. The cert thumbprint is not
a secret; the private key stays in `Cert:\CurrentUser\My`.

### 3. Connect

```powershell
.\Connect-Lab.ps1 -Mode Hybrid
```

**Passing result:** a summary listing the on-prem servers with versions, the EXO
organisation name, and the Graph tenant ID.

**STOP if** any organisation is not the one you expected. The script prints what
each session actually landed in precisely because "correct command, wrong
tenant" ([F34](../reference/failure-catalog.md)) has no other guard.

---

## Modes

| Mode | Sessions | For |
|---|---|---|
| `Hybrid` | on-prem + EXO + Graph | Runbooks 02, 03, 04, 06 — the current phase |
| `Cloud` | EXO + Graph | Discovery against the tenant only |
| `OnPrem` | on-premises only | Exchange-side work, no cloud round trip |
| `CrossTenant` | Src + Tgt EXO | Runbooks 01, 05 — once the add-on is bought |

`CrossTenant` throws if both prefixes resolve to the same organisation. That is a
real mistake, not a theoretical one.

---

## If the workstation is not domain-joined

Likely, since this is a Proxmox lab and the workstation is not part of it.

Kerberos may still work if the workstation resolves the lab DNS and can reach
the KDC. If it cannot, fall back to `Negotiate`, which needs the lab host in
TrustedHosts:

```powershell
# [WRITE - local machine, requires elevation]
# Adds ONE host. Review what is already there before changing it.
Get-Item WSMan:\localhost\Client\TrustedHosts
Set-Item WSMan:\localhost\Client\TrustedHosts -Value 'exch01.lab.example.com' -Concatenate
```

Then set `Authentication = 'Negotiate'` in the config.

> TrustedHosts tells this machine it may send credentials to that host without
> mutual authentication. Scope it to the one lab FQDN. Never `*`.

Name resolution also has to work. Either point the workstation at the lab DC for
DNS, or add a hosts entry for the Exchange server — the latter is less invasive
and easy to undo.

---

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `...is still a placeholder` | Config not filled in | Edit `lab.config.psd1` (copied from `lab.config.example.psd1`) |
| `No stored on-prem credential` | Step 1 not run | `.\Save-LabCredential.ps1` |
| `Could not open an on-premises Exchange session` | DNS, firewall, or auth | Check name resolves, 80/443 open, TrustedHosts above |
| Session opens, `Get-ExchangeServer` empty | RBAC on the account | Add to Recipient Management or View-Only Org Management |
| `Exchange Online connection failed` | `Exchange.ManageAsApp` not consented, or no directory role on the SP | [tenant-setup.md T3.2](../tests/tenant-setup.md) — the permission alone resolves to nothing |
| Graph connects, `signInActivity` null | `AuditLog.Read.All` missing, or no Entra ID P1/P2 | The script warns on the first; [L8](../reference/licensing.md) covers the second |
| Certificate not found | App registered against a different cert | Thumbprint must match `Cert:\CurrentUser\My` |
| Stale on-prem session errors | Reconnect to a dead session | `.\Connect-Lab.ps1 -Force` |

---

## Files

| File | Purpose |
|---|---|
| `Connect-Lab.ps1` | Establishes and **verifies** all sessions |
| `Save-LabCredential.ps1` | One-time DPAPI credential store |
| `lab.config.psd1` (copied from `lab.config.example.psd1`) | Hostnames, tenant IDs, thumbprint. No secrets. |
| [`00-build-hybrid-lab.md`](00-build-hybrid-lab.md) | Phase 0 — build the DC, Exchange server, sync and hybrid config |

Credentials live outside the repo in `%LOCALAPPDATA%\ExchangeMigrationLab\`.
