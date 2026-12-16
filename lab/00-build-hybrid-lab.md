# Lab build — hybrid Exchange on Proxmox

**Phase 0. Builds the on-premises half of the test lab: a domain controller, an
Exchange server published for MRS Proxy, directory sync, and a hybrid
configuration.**

| | |
|---|---|
| **Purpose** | Make runbooks 02, 03, 04 and 06 testable, and close [F13](../reference/failure-catalog.md) — the routing-address gate, which cannot be reproduced cloud-only |
| **Runs on** | The Exchange VM, except B1–B2 |
| **Produces** | A hybrid org whose mailboxes can move to Exchange Online |
| **Cost** | Exchange evaluation (180 days), ~$12/yr domain, E5 trial |

> **This is a lab.** Several steps here would need a signed
> [change authorization](../templates/change-authorization.md) against a client
> forest. They are labelled so the habit survives contact with production.

---

## B0 — Decide and confirm before building anything

### B0.1 — The three prerequisites that stop the build dead

| # | Requirement | Why | Check it **now** |
|---|---|---|---|
| 1 | **A public DNS domain you control** | HCW needs a verified custom domain matching an on-prem accepted domain. `.onmicrosoft.com` alone will not configure hybrid. | You own it and can edit its DNS records |
| 2 | **Inbound TCP 443 from the internet to the Exchange VM** | Exchange Online reaches your EWS endpoint directly for MRS moves. No inbound 443, no moves. | Static IP or dynamic DNS, and a router you can port-forward |
| 3 | **Inbound TCP 80**, at least temporarily | HTTP-01 certificate issuance | Same router |

**STOP if** any of the three is unavailable. Nothing later in this runbook
works around them, and discovering it at B6 costs a day of building first.

> If your ISP blocks 443 inbound, stop here and say so — the lab plan needs
> rethinking, not improvising.

### B0.2 — Record the decisions

Fill this in before touching Proxmox. Every later step references it.

| Field | Value |
|---|---|
| Public domain | `example.com` |
| AD forest root | `lab.example.com` *(see note)* |
| NetBIOS domain | `LAB` |
| DC hostname / IP | `dc01` / `10.10.10.10` |
| Exchange hostname / IP | `exch01` / `10.10.10.11` |
| External Exchange FQDN | `mail.example.com` |
| Autodiscover FQDN | `autodiscover.example.com` |
| Public IP | |
| Tenant | `labtenant.onmicrosoft.com` |
| Target delivery domain | read from `Get-AcceptedDomain` at B8, do not guess |

> **Use a subdomain of a domain you own as the AD forest root** —
> `lab.example.com`, not `lab.local`. A routable namespace avoids the split-brain
> DNS and certificate problems that `.local` creates, and matches what you will
> meet in the field.

### B0.3 — Version choice

| Build | When |
|---|---|
| **Exchange Server SE** on Windows Server 2022 | **Default.** Functionally equivalent to Exchange 2019 CU15, so it behaves like the estate most clients run, while still being a supported build |
| Exchange 2019 | Only if you must mirror a specific client build. Out of support since October 2025 |

Installs unlicensed and runs in **evaluation for 180 days** — ample. The free
HCW hybrid key will **not** work here: it permits recipient management only, and
this lab needs real on-premises mailboxes to move.

*Verify the current CU and prerequisite list against Microsoft's documentation
before downloading.* Exchange prerequisites change between cumulative updates.

---

## B1 — Proxmox VMs

`[WRITE — hypervisor]`

| | DC01 | EXCH01 |
|---|---|---|
| vCPU | 2 | 4 (2 absolute minimum) |
| RAM | 4 GB | **12 GB** (8 GB floor, and it will crawl) |
| Disk | 60 GB | 80 GB OS **+ 50 GB** second disk for databases and logs |
| CPU type | `host` | `host` |
| NIC | VirtIO | VirtIO |
| SCSI controller | VirtIO SCSI single | VirtIO SCSI single |
| **Ballooning** | off | **off — not optional** |

**Three Proxmox-specific gotchas:**

- **Disable the memory balloon on EXCH01.** Exchange is unsupported on dynamic
  memory and behaves badly under it — store driver thrashing, content index
  failures. Set minimum memory equal to maximum.
- **Mount the VirtIO driver ISO** at install, or Windows setup will not see a
  VirtIO disk. Load `vioscsi` at the disk selection screen.
- **CPU type `host`**, not the default `kvm64`. Exchange setup checks CPU
  features and the generic model is measurably slower.

Install Windows Server 2022 on both. Static IPs. Join EXCH01 to the domain after
B2.

`[READ]` Before continuing:

```powershell
Get-NetIPConfiguration | Select-Object InterfaceAlias, IPv4Address, DNSServer
```

**Passing result:** static IPv4, and on EXCH01 the DNS server is **DC01's IP**,
not a public resolver.

**STOP if** EXCH01 points at a public DNS server. Domain join will fail, and the
failure message will not mention DNS.

---

## B2 — Domain controller

`[WRITE]` On DC01:

```powershell
Install-WindowsFeature AD-Domain-Services, DNS -IncludeManagementTools

Install-ADDSForest `
    -DomainName 'lab.example.com' `
    -DomainNetbiosName 'LAB' `
    -ForestMode 'WinThreshold' `
    -DomainMode 'WinThreshold' `
    -InstallDns:$true `
    -NoRebootOnCompletion:$false
```

`[READ]` After reboot:

```powershell
Get-ADForest  | Select-Object Name, ForestMode, SchemaMaster, DomainNamingMaster
Get-ADDomain  | Select-Object DNSRoot, NetBIOSName, DomainMode, PDCEmulator
```

**Passing result:** forest and domain mode are Windows Server 2016 or later.

**STOP if** either is below Windows Server 2012 R2. Exchange 2019/SE will not
install.

### B2.1 — UPN suffix for the public domain

`[WRITE]` Users need a UPN matching the verified tenant domain, or sign-in and
sync get confusing fast.

```powershell
Get-ADForest | Set-ADForest -UPNSuffixes @{ Add = 'example.com' }
(Get-ADForest).UPNSuffixes
```

**Passing result:** `example.com` is listed.

**STOP if** absent. [Runbook 03 I2.2](../runbooks/03-identity-upn-cutover.md)
fails with an untrusted-suffix error, and that is the error you will spend an
hour on.

### B2.2 — An OU for test objects

`[WRITE]` Scoping sync to one OU keeps the lab's blast radius visible.

```powershell
New-ADOrganizationalUnit -Name 'LabUsers' -Path 'DC=lab,DC=example,DC=com' -ProtectedFromAccidentalDeletion $false
Get-ADOrganizationalUnit -Filter "Name -eq 'LabUsers'" | Select-Object Name, DistinguishedName
```

---

## B3 — DNS and certificate

### B3.1 — Internal DNS

`[WRITE]` On DC01, so internal clients reach Exchange by its external name
(split-brain, deliberately — it is what real hybrid orgs run):

```powershell
Add-DnsServerPrimaryZone -Name 'example.com' -ReplicationScope 'Forest'
Add-DnsServerResourceRecordA -ZoneName 'example.com' -Name 'mail'         -IPv4Address '10.10.10.11'
Add-DnsServerResourceRecordA -ZoneName 'example.com' -Name 'autodiscover' -IPv4Address '10.10.10.11'
```

`[READ]` From EXCH01:

```powershell
Resolve-DnsName mail.example.com
Resolve-DnsName autodiscover.example.com
```

**Passing result:** both return the **internal** IP.

### B3.2 — External DNS

`[WRITE — public DNS, at your registrar]`

| Record | Type | Value |
|---|---|---|
| `mail` | A | your public IP |
| `autodiscover` | A | your public IP |

`[READ]` From outside the lab network — your workstation is fine:

```powershell
Resolve-DnsName mail.example.com -Server 1.1.1.1
Resolve-DnsName autodiscover.example.com -Server 1.1.1.1
```

**Passing result:** both return the **public** IP.

**STOP if** they return the internal IP. Your resolver is using the internal
zone; test from a network outside the lab.

> **MX records are deliberately not covered here.** Mail routing is
> client-specific and [out of scope for this playbook by design](../README.md).
> The lab needs mailbox moves, which need EWS reachable — not inbound mail.

### B3.3 — Certificate

`[WRITE]` On EXCH01, using win-acme. Requires inbound 80 for HTTP-01.

```powershell
# Download win-acme from https://www.win-acme.com, then:
.\wacs.exe --target manual `
           --host mail.example.com,autodiscover.example.com `
           --installation iis `
           --emailaddress you@example.com `
           --accepttos
```

`[READ]`

```powershell
Get-ExchangeCertificate | Select-Object Thumbprint, Subject, Services, NotAfter, @{n='Domains';e={$_.CertificateDomains -join ', '}}
```

**Passing result:** a certificate covering **both** names, `Services` including
`IIS`, expiry in the future.

**STOP if** only one name is covered. Autodiscover failures from a partial SAN
are a classic time sink, and they present as unrelated client errors.

`[WRITE]` Bind it if win-acme did not:

```powershell
Enable-ExchangeCertificate -Thumbprint <thumbprint> -Services IIS,SMTP -WhatIf
```

---

## B4 — Exchange prerequisites and AD preparation

### B4.1 — Prerequisites

`[WRITE]` On EXCH01:

```powershell
Install-WindowsFeature Server-Media-Foundation, NET-Framework-45-Features, `
    RPC-over-HTTP-proxy, RSAT-Clustering, RSAT-Clustering-CmdInterface, `
    RSAT-Clustering-Mgmt, RSAT-Clustering-PowerShell, WAS-Process-Model, `
    Web-Asp-Net45, Web-Basic-Auth, Web-Client-Auth, Web-Digest-Auth, `
    Web-Dir-Browsing, Web-Dyn-Compression, Web-Http-Errors, Web-Http-Logging, `
    Web-Http-Redirect, Web-Http-Tracing, Web-ISAPI-Ext, Web-ISAPI-Filter, `
    Web-Lgcy-Mgmt-Console, Web-Metabase, Web-Mgmt-Console, Web-Mgmt-Service, `
    Web-Net-Ext45, Web-Request-Monitor, Web-Server, Web-Stat-Compression, `
    Web-Static-Content, Web-Windows-Auth, Web-WMI, Windows-Identity-Foundation, `
    RSAT-ADDS -Restart
```

Then install, in order, rebooting where asked:

1. .NET Framework 4.8 (or later, per the CU's requirements)
2. Visual C++ Redistributable 2012 **and** 2013 — both, they are different
3. IIS URL Rewrite Module
4. Unified Communications Managed API 4.0 Runtime

*Confirm this list against the release notes for the build you are installing.*
Prerequisites shift between CUs and a missing one fails setup at the readiness
check, not at the start.

`[READ]`

```powershell
(Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\NET Framework Setup\NDP\v4\Full').Release
Get-WindowsFeature | Where-Object Installed | Select-Object Name | Measure-Object
```

### B4.2 — Schema, AD and domain preparation

`[DESTRUCTIVE — forest-wide, irreversible]`

**What makes it irreversible:** the Active Directory schema cannot be
un-extended. There is no rollback, only forest recovery from backup.

**In a lab this is fine.** Against a client forest it requires a signed
[change authorization](../templates/change-authorization.md), a verified
system-state backup of the schema master, and a maintenance window. The step is
labelled so the habit holds.

`[READ]` Record the current schema version first:

```powershell
(Get-ADObject (Get-ADRootDSE).schemaNamingContext -Properties objectVersion).objectVersion
```

`[WRITE]` From the Exchange media, as a Schema Admin and Enterprise Admin:

```powershell
.\Setup.exe /PrepareSchema /IAcceptExchangeServerLicenseTerms_DiagnosticDataON
.\Setup.exe /PrepareAD /OrganizationName:"LabOrg" /IAcceptExchangeServerLicenseTerms_DiagnosticDataON
.\Setup.exe /PrepareAllDomains /IAcceptExchangeServerLicenseTerms_DiagnosticDataON
```

> The licence switch is `/IAcceptExchangeServerLicenseTerms_DiagnosticDataON`
> (or `..._OFF`). The older `/IAcceptExchangeServerLicenseTerms` was retired and
> setup rejects it — a two-minute failure that reads like a corrupt download.

`[READ]`

```powershell
(Get-ADObject (Get-ADRootDSE).schemaNamingContext -Properties objectVersion).objectVersion
Get-ADObject -Filter "objectClass -eq 'msExchOrganizationContainer'" -SearchBase (Get-ADRootDSE).configurationNamingContext |
    Select-Object Name, DistinguishedName
```

**Passing result:** `objectVersion` has increased, and the Exchange organisation
container exists.

**STOP if** `objectVersion` is unchanged. Schema prep did not run — do not
proceed to setup; it will fail in a way that leaves a half-prepared forest.

---

## B5 — Install Exchange

`[WRITE]` On EXCH01:

```powershell
.\Setup.exe /Mode:Install /Role:Mailbox `
            /DbFilePath:"E:\ExchangeDB\DB01\DB01.edb" `
            /LogFolderPath:"E:\ExchangeLogs\DB01" `
            /IAcceptExchangeServerLicenseTerms_DiagnosticDataON
```

Expect 40–90 minutes. Reboot after.

`[READ]`

```powershell
Get-ExchangeServer | Select-Object Name, ServerRole, Edition, AdminDisplayVersion
Get-MailboxDatabase -Status | Select-Object Name, Server, Mounted, DatabaseSize
```

**Passing result:** the server lists, and the database shows `Mounted: True`.

**STOP if** the database is not mounted. Nothing downstream works and the cause
is almost always disk path or permissions on `E:\`.

### B5.1 — Virtual directory URLs

`[WRITE]` Every URL points at the external name. Mismatched internal and
external URLs cause certificate warnings and Autodiscover failures that look
like unrelated client problems.

```powershell
$fqdn = 'mail.example.com'
$srv  = $env:COMPUTERNAME

Get-OwaVirtualDirectory      -Server $srv | Set-OwaVirtualDirectory      -InternalUrl "https://$fqdn/owa"                 -ExternalUrl "https://$fqdn/owa"
Get-EcpVirtualDirectory      -Server $srv | Set-EcpVirtualDirectory      -InternalUrl "https://$fqdn/ecp"                 -ExternalUrl "https://$fqdn/ecp"
Get-OabVirtualDirectory      -Server $srv | Set-OabVirtualDirectory      -InternalUrl "https://$fqdn/OAB"                 -ExternalUrl "https://$fqdn/OAB"
Get-ActiveSyncVirtualDirectory -Server $srv | Set-ActiveSyncVirtualDirectory -InternalUrl "https://$fqdn/Microsoft-Server-ActiveSync" -ExternalUrl "https://$fqdn/Microsoft-Server-ActiveSync"
Get-MapiVirtualDirectory     -Server $srv | Set-MapiVirtualDirectory     -InternalUrl "https://$fqdn/mapi"                -ExternalUrl "https://$fqdn/mapi"

Set-ClientAccessService -Identity $srv -AutoDiscoverServiceInternalUri "https://$fqdn/Autodiscover/Autodiscover.xml"
```

### B5.2 — MRS Proxy — the step the moves depend on

`[WRITE]` **Without this, no mailbox moves. At all.**

```powershell
Get-WebServicesVirtualDirectory -Server $srv |
    Set-WebServicesVirtualDirectory `
        -InternalUrl "https://$fqdn/EWS/Exchange.asmx" `
        -ExternalUrl "https://$fqdn/EWS/Exchange.asmx" `
        -MRSProxyEnabled $true
```

`[READ]`

```powershell
Get-WebServicesVirtualDirectory -Server $srv |
    Select-Object Identity, InternalUrl, ExternalUrl, MRSProxyEnabled
```

**Passing result:** `MRSProxyEnabled: True`, both URLs on the external FQDN.

**STOP if** `MRSProxyEnabled` is `False`. This is
[runbook 02 H1.1](../runbooks/02-hybrid-mailbox-move.md), and a move request
against it sits at `Queued` forever with no useful error.

`[WRITE]` Restart so IIS picks it up:

```powershell
Restart-Service MSExchangeServicesAppPool -ErrorAction SilentlyContinue
iisreset /noforce
```

---

## B6 — External reachability gate

**The build is not usable until this passes.** Everything so far is internal;
this proves Exchange Online can actually reach you.

`[WRITE — router]` Forward TCP 443 (and 80 for certificate renewal) from the
public IP to `10.10.10.11`.

`[READ]` From a machine **outside** the lab network:

```powershell
Test-NetConnection mail.example.com -Port 443

Invoke-WebRequest -Uri 'https://mail.example.com/EWS/Exchange.asmx' -UseBasicParsing -SkipHttpErrorCheck |
    Select-Object StatusCode
```

**Passing result:** `TcpTestSucceeded: True`, and HTTP **401** from EWS.

**401 is the correct answer.** It means the endpoint is live and demanding
authentication. A 200 would be odd; a timeout means the forward is wrong.

**STOP if** the connection times out. Check the forward, the Windows firewall on
EXCH01, and whether your ISP blocks 443 inbound. Nothing past here works.

`[READ]` Confirm the certificate the internet sees:

```powershell
$r = [Net.HttpWebRequest]::Create('https://mail.example.com/EWS/Exchange.asmx')
try { $r.GetResponse() | Out-Null } catch { }
$r.ServicePoint.Certificate | Select-Object Subject, Issuer,
    @{n='Expires';e={[datetime]$_.GetExpirationDateString()}}
```

**Passing result:** the Let's Encrypt certificate, not a self-signed Exchange one.

**STOP if** self-signed. Exchange Online will refuse the TLS connection and
`Test-MigrationServerAvailability` fails at B8.

---

## B7 — Directory synchronisation

`[WRITE]` Install Microsoft Entra Connect — on DC01 is acceptable in a lab.
Download from the Microsoft Download Centre.

Use **Customize**, not Express:

1. Password Hash Synchronisation
2. **Tick "Exchange hybrid deployment"** — required for attribute writeback
3. **Tick "Exchange Mail Public Folders"** only if testing those; otherwise skip
4. Filter to the `LabUsers` OU from B2.2
5. Sign in with a tenant Global Administrator

> **"Exchange hybrid deployment" is the one that gets missed.** Without it,
> cloud-side attribute changes do not write back on-premises and the identity
> behaviour in [runbook 03](../runbooks/03-identity-upn-cutover.md) will not
> match what a real hybrid org does.

`[READ]` On DC01:

```powershell
Import-Module ADSync
Get-ADSyncScheduler | Select-Object SyncCycleEnabled, NextSyncCyclePolicyType, SyncCycleInProgress
Start-ADSyncSyncCycle -PolicyType Initial
```

`[READ]` From your workstation, against the tenant:

```powershell
(Get-MgOrganization -Property 'onPremisesSyncEnabled,onPremisesLastSyncDateTime') |
    Select-Object OnPremisesSyncEnabled, OnPremisesLastSyncDateTime

Get-MgUser -All -Property 'displayName,userPrincipalName,onPremisesSyncEnabled' |
    Where-Object { $_.OnPremisesSyncEnabled } |
    Select-Object DisplayName, UserPrincipalName
```

**Passing result:** `OnPremisesSyncEnabled: True`, a recent sync time, and your
lab users listed.

**STOP if** no users appear. Check the OU filter — scoping to the wrong OU is
the usual cause and it fails silently.

---

## B8 — Hybrid Configuration Wizard

`[WRITE]` On EXCH01, from `https://aka.ms/HybridWizard`.

Choose **Full Hybrid**, not Minimal. Minimal permits moves but does not
configure the coexistence pieces, and — critically — does not give you the
email address policy behaviour that [F13](../reference/failure-catalog.md) is
about.

You will need on-premises Organization Management and a tenant Global
Administrator.

`[READ]` When it finishes:

```powershell
Get-HybridConfiguration | Format-List
Get-OrganizationRelationship | Select-Object Name, DomainNames, Enabled, MailboxMoveEnabled
Get-AcceptedDomain | Select-Object DomainName, DomainType, Default
```

**Passing result:** a hybrid configuration exists, the organisation relationship
shows `MailboxMoveEnabled: True`, and the accepted domains include
`labtenant.mail.onmicrosoft.com`.

**STOP if** `MailboxMoveEnabled` is `False` — [runbook 02 H1.3](../runbooks/02-hybrid-mailbox-move.md).

### B8.1 — The F13 gate: did HCW stamp the routing template?

**This is the single most important verification in the build.** It is the
condition runbook 02 exists to protect, and the reason this lab is worth
building at all.

`[READ]`

```powershell
Get-EmailAddressPolicy |
    Select-Object Name, Priority,
        @{ n='Templates'; e={ $_.EnabledEmailAddressTemplates -join ' ; ' } } |
    Format-List
```

**Passing result:** at least one policy's templates include
`smtp:@labtenant.mail.onmicrosoft.com`.

**STOP if** absent. Every mailbox created from here will lack its routing
address and will fail to move. Re-run HCW rather than hand-patching the policy —
a hand-patched policy diverges from what clients actually have, which defeats
the purpose of the lab.

`[READ]` Capture the real target delivery domain — **do not guess it**:

```powershell
$TargetDeliveryDomain = (Get-AcceptedDomain |
    Where-Object { $_.DomainName -like '*.mail.onmicrosoft.com' }).DomainName
$TargetDeliveryDomain
```

Put that value into `lab.config.psd1` (copied from `lab.config.example.psd1`) → `Cloud.TargetDeliveryDomain`.

---

## B9 — Seed the test corpus

The gates only fire if the conditions exist. Create these deliberately.

`[WRITE]` On EXCH01:

```powershell
$pw = Read-Host -AsSecureString 'Password for lab mailboxes'
$ou = 'OU=LabUsers,DC=lab,DC=example,DC=com'

# --- Ordinary mailboxes. The control group. ---
'alice','bob','carol','dave','erin' | ForEach-Object {
    New-Mailbox -Name $_ -Alias $_ -UserPrincipalName "$_@example.com" `
        -OrganizationalUnit $ou -Password $pw -FirstName $_ -DisplayName $_ -WhatIf
}

# --- Shared mailbox: no interactive sign-in, delegated. F31. ---
New-Mailbox -Shared -Name 'Sales' -Alias 'sales' -UserPrincipalName 'sales@example.com' `
    -OrganizationalUnit $ou -WhatIf
Add-MailboxPermission -Identity 'sales' -User 'alice' -AccessRights FullAccess -InheritanceType All -WhatIf

# --- Archive present. F9 / L7. ---
Enable-Mailbox -Identity 'dave' -Archive -WhatIf

# --- UPN differs from primary SMTP. F19. ---
Set-Mailbox -Identity 'erin' -WindowsEmailAddress 'e.hughes@example.com' -WhatIf
```

Re-run each without `-WhatIf` once the dry run reads correctly.

### B9.1 — The mailbox the address policy skips — F13

`[WRITE]` This is the object runbook 02 H2.2 must catch.

```powershell
# Opt it out of the policy, then strip the routing address.
Set-Mailbox -Identity 'carol' -EmailAddressPolicyEnabled $false -WhatIf

Set-Mailbox -Identity 'carol' `
    -EmailAddresses @{ remove = "carol@$TargetDeliveryDomain" } -WhatIf
```

`[READ]` Confirm the condition exists before relying on it as a test:

```powershell
Get-Mailbox carol | Select-Object Name, EmailAddressPolicyEnabled,
    @{ n='HasRouting'; e={ [bool]($_.EmailAddresses -match [regex]::Escape($TargetDeliveryDomain)) } }
```

**Passing result:** `EmailAddressPolicyEnabled: False`, `HasRouting: False`.

That is the F13 condition, reproduced on purpose. Runbook 02 H2.2 must flag
**exactly** carol and nobody else — which is the test.

### B9.2 — Confirm everyone else is compliant

`[READ]`

```powershell
Get-Mailbox -ResultSize Unlimited | ForEach-Object {
    [pscustomobject]@{
        Name          = $_.Name
        PolicyEnabled = $_.EmailAddressPolicyEnabled
        HasRouting    = [bool]($_.EmailAddresses -match [regex]::Escape($TargetDeliveryDomain))
        Upn           = [string]$_.UserPrincipalName
        PrimarySmtp   = [string]$_.PrimarySmtpAddress
        UpnMatchesSmtp = ([string]$_.UserPrincipalName -ieq [string]$_.PrimarySmtpAddress)
    }
} | Format-Table -AutoSize
```

**Passing result:** `HasRouting` is `True` for everyone except carol, and
`UpnMatchesSmtp` is `False` for erin.

**STOP if** more than one mailbox lacks the routing address. The address policy
is not doing its job and B8.1 did not really pass.

### B9.3 — Put some content in them

Mailboxes with no items make the item-count signals in
[know-your-objects.md](../discovery/know-your-objects.md) meaningless. Send a few
hundred messages, or import a PST. Uneven volumes are better than uniform ones —
the triage logic is about telling mailboxes apart.

Then force a sync and let sign-in history accumulate for a few days before
testing D4. Sign in as two or three users interactively; leave one alone entirely
so it reads as dormant.

---

## B10 — End-to-end smoke test

One mailbox moves. If this works, runbooks 02 through 06 are testable.

`[READ]` From your workstation:

```powershell
cd '<repo>\lab'
.\Connect-Lab.ps1 -Mode Hybrid
```

**Passing result:** on-prem servers, EXO organisation and Graph tenant all
reported.

`[READ]` The endpoint test — [runbook 02 H1.2](../runbooks/02-hybrid-mailbox-move.md):

```powershell
$cred = Get-Credential   # LAB\administrator
Test-MigrationServerAvailability -ExchangeRemoteMove `
    -RemoteServer 'mail.example.com' -Credentials $cred
```

**Passing result:** `Result: Success`.

**STOP if** it fails. The error names which of B3, B5.2 or B6 is wrong. Do not
create a batch against an endpoint that will not test clean.

Then follow [runbook 02](../runbooks/02-hybrid-mailbox-move.md) from H2 as
written — against alice first, not carol. Carol is the object that is *supposed*
to fail the H2 gate.

---

## Build sign-off

| # | Gate | Evidence | Done |
|---|---|---|---|
| B0 | Domain owned, 443 and 80 inbound confirmed | | ☐ |
| B2 | Forest at 2012 R2 FFL or later; UPN suffix added | `Get-ADForest` | ☐ |
| B3 | Both names resolve externally; SAN covers both | `Get-ExchangeCertificate` | ☐ |
| B4 | Schema `objectVersion` increased | before/after values | ☐ |
| B5 | Database mounted; vdir URLs on external FQDN | `Get-MailboxDatabase -Status` | ☐ |
| B5.2 | **`MRSProxyEnabled: True`** | `Get-WebServicesVirtualDirectory` | ☐ |
| B6 | EWS returns **401** from outside; public cert served | | ☐ |
| B7 | Users synced; "Exchange hybrid deployment" enabled | `Get-MgUser` | ☐ |
| B8 | `MailboxMoveEnabled: True`; routing domain accepted | `Get-HybridConfiguration` | ☐ |
| **B8.1** | **Routing template in the email address policy** | `Get-EmailAddressPolicy` | ☐ |
| B9 | Seed corpus created; exactly one mailbox missing routing | B9.2 output | ☐ |
| B10 | `Test-MigrationServerAvailability` returns Success | | ☐ |

**B8.1 is the one that matters.** If it fails, the lab cannot test the gate it
was built for, and everything else is a cloud-only pass you could have had
without Proxmox.

---

## What this unlocks

| Runbook | Testable after this build |
|---|---|
| [02 — Hybrid move](../runbooks/02-hybrid-mailbox-move.md) | Fully, including `Complete-MigrationBatch`. No cross-tenant licence needed. |
| [03 — Identity / UPN](../runbooks/03-identity-upn-cutover.md) | Fully — real write authority, real sync, F18 and F21 live |
| [04 — Deactivation](../runbooks/04-mailbox-deactivation-and-clear.md) | Fully |
| [06 — Rescue](../runbooks/06-mailbox-content-rescue-and-merge.md) | Fully, given E5's eDiscovery |
| Discovery D-1–D10 | Fully, including mixed write authority at D2 |
| [01](../runbooks/01-cross-tenant-mailbox-migration.md) / [05](../runbooks/05-accidental-mailbox-remediation.md) | X1 and X2 free; the batch needs the cross-tenant add-on |
