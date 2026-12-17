# Discovery — pre-flight checklist

**Run this before any move is designed, and again within 48 hours of cutover.**

Every failure this playbook exists to prevent was visible in discovery output that
nobody ran. Discovery is not paperwork; it is the evidence base every later
decision cites.

**Revision 3.** After the first live hybrid run, the list is down from 22 steps
to 19. The scope statement (D0) moved to contract stage, D2a folded into D2, D8
folded into D7, and every step is now tagged with the migration type it applies
to. Step numbers are stable identifiers, so the gaps (D0, D2a, D8, D9) are
deliberate. Each check carries a *Prevents:* line so its reason survives the
next edit.

**Applies to** tags, on every step:

| Tag | Meaning |
|---|---|
| **Both** | Run it on every engagement |
| **Cross-tenant** | Skip it on a hybrid. It reads a second tenant that a hybrid doesn't have |
| **Hybrid** | Skip it on cross-tenant. It reads on-prem Exchange or the sync server |

Where a step applies to both but runs in a **different session** for each
type, the step says so. The full table is in
[module-setup.md → Which steps need which session](../reference/module-setup.md#which-steps-need-which-session).
On a hybrid, before any move, most per-mailbox reads run in **on-prem EMS**,
not Exchange Online. In the cloud, those reads return near-empty results that
look like a pass.

> Failure modes are described mechanically, never tied to a named client,
> engagement or colleague. See the anonymity rule in
> [claude.md](../claude.md); it applies to every edit of this file.

> **Working through this in the field?** Open
> [`00-discovery-checklist.html`](00-discovery-checklist.html) in a browser — one
> step at a time, copy buttons on every command, a box for each output, and an
> exportable findings note at the end. Single local file, no network, no install.
> This document stays the reference text.

**Prerequisites:** sessions per [reference/connecting.md](../reference/connecting.md).
All steps here are `[READ]`. Nothing in this document changes state.

**Output:** one dated evidence folder. Every later runbook cites files from it.

```powershell
# [WRITE — local files only] Create the evidence folder for this run.
$Stamp = Get-Date -Format 'yyyyMMdd-HHmm'; $Evidence = "$HOME\Documents\migration-evidence\$Stamp"; New-Item -ItemType Directory -Path $Evidence -Force | Out-Null; $Evidence
```

**Evidence has two homes, because the work happens on two machines.** Exchange
Online and Graph run from your workstation; EMS runs on the Exchange server. Each
writes to its own folder:

| Where the command runs | Evidence folder |
|---|---|
| Workstation — EXO, Graph | `$HOME\Documents\migration-evidence\<stamp>` |
| Exchange server — EMS | a path the client has agreed to, e.g. `C:\<org>\migration-evidence\<stamp>` |

On a client server, never write to a personal profile. Most organisations have a
standard work folder on servers — use theirs.

**STOP if** the engagement is closing and the on-prem folder has not been
collected back. Those CSVs are part of the same record, and the server they are
sitting on is usually the thing being decommissioned.

**Passing result:** a path is echoed. Keep `$Evidence` in scope for the whole
session; every script below writes into it.

**All commands in this document are single-line on purpose.** Multi-line piped
blocks get mangled on paste in the EXO and EMS consoles — a missing `;` between
two statements silently runs the first and drops the second. If a command here
spans lines, it is a bug in the document.

---

## Before you start — inputs and contract-stage prerequisites

Discovery reads. It doesn't decide scope. Scope, sign-off authority, domain
disposition and mail path are fixed at **contract stage**, before a migration
is designed. Confirm they exist; don't re-gather them here.

**Inputs the commands below need.** Record them in your evidence folder or the
interactive checklist's setup step:

| Input | Notes |
|---|---|
| Migration type | cross-tenant / hybrid. Decides which steps apply and which session each runs in |
| Session prefixes | Cross-tenant: `Src` / `Tgt`, per [connecting.md](../reference/connecting.md). Hybrid: on-prem EMS **unprefixed**, Exchange Online with `-Prefix Cloud` if it's open in the same window |
| Target delivery domain | The domain ending in `.mail.onmicrosoft.com`. It's the routing domain, **not** the primary SMTP domain. See D3 |
| The list of mailboxes in scope | An actual list, not a count |

**Contract-stage prerequisites.** Confirm each one exists, in writing, before D1:

- [ ] The list of mailboxes in scope
- [ ] **A named person who signs off identity/UPN changes**
- [ ] Who accepts risk for tenant-level changes
- [ ] Post-cutover disposition of every source domain (move / park / retire, with date)
- [ ] Who holds the login for any third-party mail gateway, and that the login has been tested
- [ ] Who controls public DNS for every domain in scope
- [ ] The expiry date and named owner of every third-party add-on licence or trial that sits in the mail path. A lapsed one can reject mail (observed). The detail belongs in the client's routing document, not here

**STOP if** the in-scope list is "everyone" or unknown. You can't verify a move
you can't enumerate.

**STOP if** nobody is named to sign off identity changes. A federated
application may key on the old UPN; a batch change then locks users out of it.
No UPN or primary SMTP change happens without a per-population list approved in
writing by the named person. D3b finds the applications affected.

**STOP if** any other prerequisite is missing. Send it back to whoever owns
the contract stage. Don't fill the gap from discovery.

*Prevents: the SSO/UPN near-miss; discovery that never ends because nobody said
what was in scope; a broken gateway or DNS zone with nobody able to log in.*

---

## D-1 — Session identity (do this in every window, every time)

**Applies to: Both** · Cross-tenant: both tenants · Hybrid: Exchange Online **and** on-prem EMS

Two sessions is the minimum for any migration (source, target); hybrid adds EMS
on-prem, and you will usually have another client's tenant open somewhere. Every
session-confusion incident in this playbook's history happened to someone who
"knew" which window they were in.

`[READ]` Run in **each** window before anything else, and again after any
`Connect-`/`Disconnect-`:

```powershell
Get-ConnectionInformation | Format-Table ConnectionId, UserPrincipalName, TenantId, State -AutoSize
```
```powershell
Get-AcceptedDomain | Format-Table DomainName, DomainType, Default -AutoSize
```

On-prem EMS:

```powershell
Get-ExchangeServer | Format-Table Name, ServerRole, AdminDisplayVersion -AutoSize
```
```powershell
Get-HybridConfiguration | Format-List Domains, ExternalIPAddresses, OnPremisesSmartHost, Features
```

**Passing result:** the default accepted domain is the client you think it is,
and the `TenantId` matches the tenant named in the contract-stage scope.

Record each accepted domain's `DomainType` (`Authoritative` / `InternalRelay` /
`ExternalRelay`). It decides whether a domain shared during migration can
deliver to recipients that don't exist yet on that side.

On a hybrid, read `Features` from `Get-HybridConfiguration` and record it. If it
doesn't list `MoveMailbox`, the Hybrid Configuration Wizard wasn't run with
mailbox moves enabled. Confirm that with whoever ran the wizard before
runbook 02. *Verify the effect against current Microsoft documentation.* The
migration endpoint test in runbook 02 is the real proof.

> Use `Get-HybridConfiguration` to establish hybrid state. `Get-OrganizationConfig`
> has no `IsHybrid` property, and a `Format-List` wildcard that matches nothing
> prints a blank — which reads as "not hybrid" rather than "wrong property".

**STOP if** an EMS window also has `Connect-ExchangeOnline` loaded **unprefixed**.
EXO cmdlets shadow the on-prem ones and every `Get-Mailbox` you run is now
against the wrong org.

**Prevent it rather than curing it:** when you need cloud cmdlets in an EMS
window, connect with a prefix —

```powershell
Connect-ExchangeOnline -Prefix Cloud -ShowBanner:$false
```

so `Get-Mailbox` stays on-prem and `Get-CloudMailbox` is unambiguous. `EXO` is a
reserved prefix and is rejected; use `Cloud`.

If shadowing has already happened, `Disconnect-ExchangeOnline` clears it but may
also tear down the on-prem implicit-remoting module depending on module version —
reconnect via `RemoteExchange.ps1` and re-verify rather than assuming.

**STOP if** `Connect-MgGraph` fails with an app-disabled error. Some tenants
disable the *Microsoft Graph Command Line Tools* app as deliberate hardening. D4
and D6 then have to be done in the admin center; decide that now rather than on
cutover night.

*Prevents: read-only connector output taken from the wrong client's tenant; the
"which tenant is `-Prefix Src` in" loop; an EMS window silently shadowed by EXO.*

> `Get-MessageTrace` is retired. Use `Get-MessageTraceV2`, which has a **10-day
> window per query**; pass explicit `-StartDate`/`-EndDate` and walk back in
> 10-day slices for anything older. *Verify the current retention and window
> limits against Microsoft's documentation.*

---

## D1 — Recipient inventory, both sides

**Applies to: Both** · Cross-tenant: both tenants · Hybrid: on-prem EMS (source) **and** Exchange Online (target)

`[READ]` — [scripts/Get-RecipientInventory.ps1](scripts/Get-RecipientInventory.ps1)

```powershell
.\scripts\Get-RecipientInventory.ps1 -Prefix Src -Label Src -OutputPath $Evidence
```
```powershell
.\scripts\Get-RecipientInventory.ps1 -Prefix Tgt -Label Tgt -OutputPath $Evidence
```

**Hybrid:** run the source side in on-prem EMS with no prefix. Run the target
side in Exchange Online, with whatever prefix that session uses (`''` if none).
Keep the labels, so every later command finds its files:

```powershell
.\scripts\Get-RecipientInventory.ps1 -Prefix '' -Label Src -OutputPath $Evidence
```
```powershell
.\scripts\Get-RecipientInventory.ps1 -Prefix Cloud -Label Tgt -OutputPath $Evidence
```

> **Filenames follow `-Label`, not the session.** `-Label Src` writes
> `recipients-Src.csv`. Omit it and the label falls back to the prefix, or to
> `default` on an unprefixed session — which is legitimate, but then every
> command below that reads `recipients-Src.csv` will not find it. Pass `-Label`
> explicitly and producer and consumer always agree. The script prints the label
> it used.

**Passing result:** two CSVs, each with a row per recipient, and the console
summary's `Total` matching what the tenant admin believes they have.

**STOP if** either count differs materially from what the client stated. The gap
is the project. Find out what it is before designing anything.

**Compare by object class, not by total.** Group each CSV by
`RecipientTypeDetails` and compare class against class. On a hybrid before any
move, the cloud holds `MailUser` objects for the people whose mailboxes are
on-prem. "N mailboxes on-prem, M in the cloud" compares two different things.
See [F53](../reference/failure-catalog.md).

```powershell
foreach ($side in 'Src','Tgt') { "--- $side"; Import-Csv "$Evidence\recipients-$side.csv" | Group-Object RecipientTypeDetails | Sort-Object Count -Descending | Format-Table Count, Name -AutoSize }
```

What you are looking for in the output:

- `RecipientTypeDetails` — shared and room mailboxes move differently and have
  different licensing (see [L7](../reference/licensing.md#l7--entitlements-that-are-easy-to-miss)).
- Recipients that exist in **both** tenants. These are your collision candidates.
- `MailUser` objects in the target that already carry an `ExchangeGuid` —
  something staged them already, and possibly wrongly. **D1b audits them.**

### D1a — Collision check

**Applies to: Both** — but the finding is the opposite way round on each. Read the note below.

`[READ]`

```powershell
$src = Import-Csv "$Evidence\recipients-Src.csv"; $tgt = Import-Csv "$Evidence\recipients-Tgt.csv"; Compare-Object $src $tgt -Property PrimarySmtpAddress -IncludeEqual -ExcludeDifferent | Select-Object PrimarySmtpAddress | Export-Csv "$Evidence\collisions.csv" -NoTypeInformation; "Collisions: {0}" -f @(Import-Csv "$Evidence\collisions.csv").Count
```

**Passing result:** a number you can explain. Zero is fine. Non-zero is fine *if
each one is accounted for* — a staged MEU is an expected collision; an unexplained
`UserMailbox` in the target is not.

> **This check only catches shared-domain collisions.** It compares
> `PrimarySmtpAddress`, so in a normal cross-tenant project — source
> `user@source.example.com`, target `user@target.example.com` — it reports nothing even when the
> same person exists on both sides. **D1b is what covers the per-person case.**
> Zero collisions here is not evidence that the staging is sound.

> **Hybrid: matches are healthy; the finding is what *doesn't* match.** Every
> synced on-prem object should have a cloud counterpart, so a high match count
> is the expected result. What matters is the source objects with **no** cloud
> object. Those can't move until they're synced. Ignore Exchange system
> objects (system public folders, arbitration, Discovery):
>
> ```powershell
> $src = Import-Csv "$Evidence\recipients-Src.csv"; $tgt = Import-Csv "$Evidence\recipients-Tgt.csv"; Compare-Object $src $tgt -Property PrimarySmtpAddress | Where-Object SideIndicator -eq '<=' | ForEach-Object { $a = $_.PrimarySmtpAddress; $src | Where-Object PrimarySmtpAddress -eq $a } | Where-Object { $_.RecipientTypeDetails -notmatch 'PublicFolder|Arbitration|Discovery|SystemMailbox|Monitoring|AuditLog|AuxAudit' } | Select-Object DisplayName, PrimarySmtpAddress, RecipientTypeDetails | Format-Table -AutoSize
> ```
>
> **Passing result (hybrid):** nothing returned, or every row explained.
> **STOP if** a user mailbox, linked mailbox or group is listed and nobody knows
> why it isn't syncing.

**STOP if** any collision resolves to a `UserMailbox` in the target that nobody
intended. That is an accidental mailbox before the migration has even started.
Go to [know-your-objects.md](know-your-objects.md).

**STOP if** any person resolves to **more than one mailbox-bearing object** in
either tenant. A duplicate account created alongside an already-migrated mailbox
produces exactly this. One person, one `ExchangeGuid`.

### D1b — Staged MEU audit (the step no validator does for you)

**Applies to: Cross-tenant** · Skip on a hybrid. It joins two tenants, and a hybrid has only one. The script refusing to run on a hybrid is correct behaviour.

Batch validation checks that the target object is a `MailUser` and that the X500
addresses it needs are present. It does **not** check that the `ExchangeGuid` on
the target belongs to the same human.

Two staged MEUs can hold each other's `ExchangeGuid`. Validation then fails for
an unrelated reason — a missing X500 — and resolving it by adding whatever X500
the error names lets the batch run, delivering each mailbox into the other
person's account.

> *Confirm which tool surfaced the error in your own run.* The lesson stands
> regardless: never resolve a validation error by adding the value it names until
> the GUID is proven to be the right person's.

`[READ]` — [scripts/Compare-StagedIdentity.ps1](scripts/Compare-StagedIdentity.ps1)

```powershell
.\scripts\Compare-StagedIdentity.ps1 -OutputPath $Evidence
```

It exports both sides, joins them per person, and emits one `Flags` column:

| Flag | Meaning |
|---|---|
| `GUID-MISMATCH` | target `ExchangeGuid` ≠ source for the same person |
| `GUID-FOREIGN` | target GUID matches a *different* source person |
| `X500-MISSING` | any source X500 absent on target — **all** of them, not just `LegacyExchangeDN` |
| `ARCHIVE-UNSTAMPED` | source has `ArchiveGuid`, target does not |
| `SMTP-NOT-TARGET-DOMAIN` | target MEU primary SMTP is in a source domain |
| `NO-SOURCE` | MEU with no source mailbox |
| `NO-TARGET` | source mailbox with no MEU |
| `DUPLICATE-DISPLAYNAME` | the join key is ambiguous — resolve before trusting any other flag |

**Passing result:** every row `OK`, or every flag explained and assigned.

**STOP if** any `GUID-*` flag exists. Correct it from a fresh read of the source
`Get-Mailbox`, in writing, before any X500 is touched.

**STOP if** any `DUPLICATE-DISPLAYNAME` row appears. The join is by display name,
which is the *human-intent* key — you are using it to ask "do these two objects
agree about who they are?", then checking the GUIDs. That is legitimate, and it is
different from identifying an object by its name, which
[K4](know-your-objects.md#k4--signals-that-do-not-settle-it) rightly forbids. But
two people with the same display name produce a false mapping in the one check
designed to catch false mappings. Supply `-MappingCsv` with an agreed
source→target pairing instead.

Also confirm, cross-tenant only:

- [ ] Every source mailbox is in the source org's **MailboxMigration scope group** for the org relationship. A group that covers only part of the wave silently skips the rest.
- [ ] **Every row of the migration CSV resolves to the staged MailUser in the target tenant** — verified per row, not assumed. The target MEU's primary SMTP is the unambiguous form to use; the requirement is resolution, not domain. Proven at [runbook 01 X3.2](../runbooks/01-cross-tenant-mailbox-migration.md#x32--pre-flight-every-row), and see [F41](../reference/failure-catalog.md) for why this is a test rather than an address-form rule.
- [ ] The target is **not dir-synced**, or if it is, the MEUs were created in the **target's on-prem AD** via `New-MailUser` in EMS and synced by the **target's own** Entra Connect. A hybrid tenant will not let you create MEUs cloud-side, and objects created in the *source's* AD never reach the target — the two sync pipelines are unrelated.

*Prevents: swapped-mailbox delivery; the hidden-X500 batch failure; source-domain
CSV batch failure; the scope-group silent exclusion; the "AD objects that will
never sync" week.*

### D1c — Everything that is not a user mailbox

**Applies to: Both** · Cross-tenant: source tenant · Hybrid: on-prem EMS (drop `Src` from each cmdlet), **plus** Exchange Online for groups that exist only in the cloud

The original inventory stops at mailboxes. Half the post-cutover tickets came
from things that are not.

`[READ]` Source side:

```powershell
Get-SrcDistributionGroup -ResultSize Unlimited | Select-Object DisplayName, PrimarySmtpAddress, GroupType, ManagedBy, MemberJoinRestriction | Export-Csv "$Evidence\distribution-groups.csv" -NoTypeInformation
```
```powershell
Get-SrcDistributionGroup -ResultSize Unlimited | ForEach-Object { $g = $_; Get-SrcDistributionGroupMember -Identity $_.Identity -ResultSize Unlimited | Select-Object @{n='Group';e={$g.PrimarySmtpAddress}}, PrimarySmtpAddress, RecipientTypeDetails } | Export-Csv "$Evidence\dg-members.csv" -NoTypeInformation
```
```powershell
Get-SrcDynamicDistributionGroup -ResultSize Unlimited | Select-Object DisplayName, PrimarySmtpAddress, RecipientFilter | Export-Csv "$Evidence\dynamic-dgs.csv" -NoTypeInformation
```
```powershell
Get-SrcMailContact -ResultSize Unlimited | Select-Object DisplayName, PrimarySmtpAddress, ExternalEmailAddress | Export-Csv "$Evidence\mail-contacts.csv" -NoTypeInformation
```

**Passing result:** four CSVs, and an owner for each DG that is not obviously
orphaned. Dynamic DGs do not migrate; their filters are rebuilt by hand.

**Count by type.** On-prem, `MailNonUniversalGroup` (a global or domain-local
group) syncs to the cloud but **can't be managed from Exchange Online** until
it's converted with `Set-Group -Universal` on-prem. List them by name now. See
[F54](../reference/failure-catalog.md). In the cloud, `GroupMailbox` objects are
Microsoft 365 Groups, not public folders. They're scope in their own right.

**STOP if** any DG, contact or non-user recipient in the **target** already
carries an SMTP address that a source mailbox also has. On-prem that is a
`NonUniqueRecipientException` at delivery time and it bounces for *unrelated*
recipients on the same envelope. Cross-tenant it is a collision the batch will not
explain.

*Prevents: "the distribution groups were never exported"; duplicate
proxyAddresses across contacts and users.*

---

## D2 — Directory sync status

**Applies to: Both** · Graph, for each tenant that syncs. The Entra Connect health check at the end of this step runs on the sync server.

> **Session required: Microsoft Graph.** Not Exchange Online — this step reads
> the directory, not the mail system. Modules not installed?
> [module-setup.md](../reference/module-setup.md).

`[READ]` Connect. A browser window opens — **sign in with the account for this
client**:

```powershell
Connect-MgGraph -Scopes 'User.Read.All','Group.Read.All','Directory.Read.All','AuditLog.Read.All','Organization.Read.All','OnPremDirectorySynchronization.Read.All'
```

`[READ]` **Confirm which tenant you actually landed in, before reading anything.**
Graph and Exchange Online authenticate separately, so an interactive sign-in can
land on a different client than your EXO session — and the report that follows
will look entirely correct while describing the wrong organisation:

```powershell
(Get-MgOrganization -Property 'displayName,verifiedDomains') | Select-Object DisplayName, @{n='DefaultDomain';e={($_.VerifiedDomains | Where-Object IsDefault).Name}}
```
```powershell
$gph = (Get-MgContext).TenantId; $exo = @(Get-ConnectionInformation -ErrorAction SilentlyContinue | ForEach-Object { $_.TenantId } | Select-Object -Unique); [pscustomobject]@{ Graph = $gph; ExchangeOnline = ($exo -join ', '); Match = (-not $exo.Count) -or ($exo -contains $gph) }
```

**Passing result:** `DefaultDomain` is the client you intend, and `Match` is
`True`.

**STOP if** the domain is a different client. `Disconnect-MgGraph` and reconnect.
A read-only session against the wrong tenant still produces evidence that gets
filed against the wrong engagement.

**STOP if** `Match` is `False`. Graph and Exchange Online are in different
tenants and the evidence folder would mix two clients.

*Prevents: [F34](../reference/failure-catalog.md) across two authentication
stacks — the variant no single-session check catches.*

`[READ]` — [scripts/Get-DirSyncStatus.ps1](scripts/Get-DirSyncStatus.ps1)

```powershell
.\scripts\Get-DirSyncStatus.ps1 -OutputPath $Evidence
```

The script repeats the tenant cross-check and warns if it fails, so the
confirmation happens whether or not the steps above were run.

**Passing result:** the script reports the tenant's sync enablement, the last sync
time, and a per-user breakdown of cloud-only vs. synced objects.

**STOP if** the last directory sync is more than 3 hours old on a tenant that is
supposed to be syncing. Every read you take after this point may be stale, and
every write you make on-prem will not land where you expect.

**STOP if** objects in scope are a mix of synced and cloud-only and nobody can
tell you why. Mixed authority is the root cause of the UPN cutover failure mode —
see [runbooks/03-identity-upn-cutover.md](../runbooks/03-identity-upn-cutover.md).

This is the step that decides **where the write has to happen** for every identity
change in the rest of the project. Get it right here and runbook 03 is mechanical.
Get it wrong and every UPN change silently reverts at the next sync cycle.

**What the Graph read does not cover:** whether the sync server is healthy,
and whether the objects you care about are in its scope. Graph shows the
cloud's view of the last sync. The check below reads the source of it. **Skip it
only if no tenant in scope syncs from on-prem.**

#### Entra Connect health — on the sync server

`[READ]` On the Entra Connect server:

```powershell
Get-ADSyncScheduler | Format-List SyncCycleEnabled, NextSyncCycleStartTimeInUTC, CurrentlyEffectiveSyncCycleInterval
```
```powershell
Get-ADSyncConnectorRunStatus
```

Then **Synchronization Service Manager → Operations**: last export to the Entra
connector, any errors, and whether the OUs in scope are actually in the
connector's sync scope.

**STOP if** your account is not in **ADSyncAdmins**. The cmdlets fail in a way
that looks like a service problem; it is a permissions problem.

**STOP if** the in-scope OU is not in sync scope, or in-scope objects carry an
`adminDescription` starting with `User_`. That value is how cloud-provisioned
users are excluded from sync, and the default filter rule drops them silently —
objects cloned from such a template inherit it.

**STOP if** a third-party directory or mailbox sync tool is still running against
the source. It will keep re-writing objects after cutover. Name it, name who owns
it, and schedule its shutdown.

*Prevents: the ADSyncAdmins false alarm; the never-syncing OU; a third-party
sync tool overwriting objects after cutover.*

### D2b — Soft-match posture

**Applies to: Hybrid** (and any cross-tenant target that syncs from its own on-prem AD)

> **Session required: Microsoft Graph**, with `OnPremDirectorySynchronization.Read.All`.

`[READ]` Confirm the token carries the scope before calling. Without it the
cmdlet returns `403 Authorization_RequestDenied`, which reads as a tenant
permissions problem rather than a missing scope:

```powershell
if ((Get-MgContext).Scopes -notcontains 'OnPremDirectorySynchronization.Read.All') { "MISSING SCOPE. Run: Disconnect-MgGraph; Connect-MgGraph -Scopes 'User.Read.All','Group.Read.All','Directory.Read.All','AuditLog.Read.All','Organization.Read.All','OnPremDirectorySynchronization.Read.All'" } else { Get-MgDirectoryOnPremiseSynchronization | Select-Object -ExpandProperty Features | Format-List BlockSoftMatchEnabled, BlockCloudObjectTakeoverThroughHardMatchEnabled }
```

> `Connect-MgGraph` reuses a cached token. Adding a scope to the connect command
> has no effect unless you `Disconnect-MgGraph` first.
>
> `OnPremDirectorySynchronization.Read.All` is **not** in the default discovery
> set — see [connecting.md C3](../reference/connecting.md#c3--graph-scopes-the-discovery-scripts-need).
> It requires admin consent, and the signed-in account needs a directory role
> that can read sync configuration (Global Reader or Hybrid Identity
> Administrator).

**Passing result:** both values read and recorded.

This determines whether `New-RemoteMailbox` for an existing cloud mailbox
soft-matches on SMTP or requires an `ImmutableId` hard match.

**STOP if** the value is unknown when a mailbox move is scheduled. With
`BlockSoftMatchEnabled` set, the match silently fails to occur and you get a
duplicate cloud object rather than a linked one. Record the value before cutover.

### D2c — Licensing keyed on synced attributes

**Applies to: Both** · Entra admin centre

`[READ]` In Entra: every **dynamic group** that assigns licenses, with its rule.

**STOP if** a rule keys on an attribute the migration changes
(`msExchRecipientTypeDetails`, `extensionAttribute*`, UPN suffix). Converting a
mailbox to `RemoteMailbox` changes an attribute. The user then falls out of the
licensing group at the next delta sync, Exchange Online drops the licence, and
Outlook stops. Either pin the licence directly for the duration or fix the
rule first. Cross-reference D6.

*Prevents: the post-cutover licence drop; the cutover-night soft-match guess.*

---

## D3 — UPN and proxy address inventory

**Applies to: Both** · Cross-tenant: source tenant · Hybrid: **on-prem EMS**. Exchange Online holds only the synced mirror, which is valid for address checks but nothing else.

`[READ]` — [scripts/Get-UpnInventory.ps1](scripts/Get-UpnInventory.ps1)

```powershell
.\scripts\Get-UpnInventory.ps1 -Prefix Src -Label Src -OutputPath $Evidence
```

Hybrid, in on-prem EMS:

```powershell
.\scripts\Get-UpnInventory.ps1 -Prefix '' -Label Src -OutputPath $Evidence
```

**Passing result:** a CSV with, per user: UPN, primary SMTP, all proxy addresses,
`LegacyExchangeDN`, `PrimarySmtpCount`, and whether UPN and primary SMTP match.

**What is in scope.** Mailboxes **and mail users**. That is not a detail: on a
hybrid, before any move, the cloud holds mail users rather than mailboxes, and a
check restricted to mailboxes examines a handful of system objects and reports a
pass. A mail user carries the synced proxy addresses, so the address checks are
valid against it.

Exchange's own plumbing — Discovery, arbitration, audit, public folder and
scheduling mailboxes — is **excluded** by default. It is never migration scope
and it is otherwise the loudest thing in the output. `-IncludeSystemRecipients`
puts it back, and every row carries an `IsSystemRecipient` column either way.

**STOP if** the mailbox-to-recipient ratio looks wrong — "0 of 2" when D1
counted 150 recipients means you are reading the wrong side of a hybrid, not
passing. The script warns when it sees that shape. See
[reference/module-setup.md](../reference/module-setup.md), *Which steps need
which session*.

What you are looking for:

- **UPN ≠ primary SMTP.** Extremely common, entirely legal, and the single most
  reliable source of confusion during cutover. Two separate values, two separate
  writes. Count them now.
- **Missing target delivery domain.** Every mailbox needs
  `<alias>@<tenant>.mail.onmicrosoft.com` as a proxy address before a move will
  complete. See [runbooks/02](../runbooks/02-hybrid-mailbox-move.md).

  **It is the domain ending in `.mail.onmicrosoft.com`, not the organisation's
  primary domain.** Both hybrid and cross-tenant moves route on the target
  tenant's routing domain. `Get-AcceptedDomain` returns several domains and does
  not say which one this is, so read it explicitly:

  ```powershell
  Get-AcceptedDomain | Where-Object { $_.DomainName -like '*.mail.onmicrosoft.com' } | Format-Table DomainName, DomainType -AutoSize
  ```

  Enter the primary SMTP domain here instead and the check passes on every
  object, because they all already carry it. It reports `PASSED` and proves
  nothing. The script warns when the value does not look like a routing
  domain.
- **`LegacyExchangeDN` and every `X500:` entry** — you will need all of them to
  stamp the target so that replies to old mail and cached Outlook entries keep
  resolving. The hidden ones are the ones that fail the move.
- **`PrimarySmtpCount` greater than 1.** More than one uppercase `SMTP:` entry is
  an invalid object. Exchange refuses to edit it through `Set-Mailbox`; it needs
  `Set-ADUser -Replace` on-prem.

`[READ]` Multi-primary objects:

```powershell
Import-Csv "$Evidence\upn-inventory-Src.csv" | Where-Object { [int]$_.PrimarySmtpCount -ne 1 } | Select-Object DisplayName, PrimarySmtpAddress, PrimarySmtpCount, EmailAddresses | Format-Table -AutoSize
```

**Passing result:** nothing returned.

`[READ]` Count the mailboxes missing the routing address (hybrid pre-flight):

```powershell
$TargetDomain = 'contoso.mail.onmicrosoft.com'; Import-Csv "$Evidence\upn-inventory-Src.csv" | Where-Object { $_.EmailAddresses -notmatch [regex]::Escape($TargetDomain) } | Select-Object DisplayName, UserPrincipalName, PrimarySmtpAddress | Tee-Object -Variable missing | Export-Csv "$Evidence\missing-routing-address.csv" -NoTypeInformation; "Missing routing address: {0}" -f @($missing).Count
```

**Passing result:** `0` for a hybrid move.

**STOP if** non-zero and the move is hybrid. Those mailboxes will move and then
fail to complete, or complete and stop receiving mail. Fix the email address
policy first — runbook 02, step H2.

`[READ]` Proxies on domains the **tenant** doesn't accept. Run it in Exchange
Online. On a hybrid, copy the on-prem CSV to the workstation first:

```powershell
$accepted = @((Get-AcceptedDomain).DomainName); Import-Csv "$Evidence\upn-inventory-Src.csv" | ForEach-Object { $r = $_; $bad = @($r.EmailAddresses -split ';' | Where-Object { $_ -match '^smtp:' -and ($_ -replace '^smtp:[^@]*@','') -notin $accepted }); if ($bad) { [pscustomobject]@{ DisplayName = $r.DisplayName; Unaccepted = $bad -join ';' } } } | Tee-Object -Variable unacc | Export-Csv "$Evidence\unaccepted-proxies.csv" -NoTypeInformation; "Carrying an unaccepted-domain proxy: {0}" -f @($unacc).Count
```

**Passing result:** a count you've recorded. **Not a STOP.** In the field, most
users carrying such a proxy moved normally. The ones that failed had all been
through dual-mailbox remediation before, so cross-reference this list with
remediation history. The cause isn't proven. See
[F59](../reference/failure-catalog.md#f59--a-proxy-on-a-domain-the-tenant-does-not-accept)
and runbook 02 H2.5.

### D3a — RemoteRoutingAddress audit (already-migrated users)

**Applies to: Hybrid** · On-prem EMS. Run it even if nobody thinks anything has moved yet. If it returns nothing, that's the evidence.

The proxy check above is for mailboxes about to move. For users who have
**already** moved — or were migrated by someone else before you arrived — the
on-prem `RemoteMailbox` object's `RemoteRoutingAddress` is what on-prem transport
uses to reach them. If it points at the wrong tenant or a stale alias, on-prem
hands the message to the internet send connector instead of the hybrid one, and
a third-party gateway rejects it because the address is not its customer.

`[READ]` On-prem EMS:

```powershell
$TargetDomain = 'contoso.mail.onmicrosoft.com'; Get-RemoteMailbox -ResultSize Unlimited | Select-Object DisplayName, PrimarySmtpAddress, RemoteRoutingAddress, @{n='RRAOnTargetDomain';e={ if ($_.RemoteRoutingAddress) { "$($_.RemoteRoutingAddress)" -like "*@$TargetDomain" } else { $false } }}, @{n='HasMatchingProxy';e={ if (-not $_.RemoteRoutingAddress) { $false } else { $rra = "$($_.RemoteRoutingAddress)" -replace '^(?i)smtp:',''; ($_.EmailAddresses | ForEach-Object { "$_" -replace '^(?i)smtp:','' }) -contains $rra } }} | Export-Csv "$Evidence\remote-routing-audit.csv" -NoTypeInformation
```
```powershell
Import-Csv "$Evidence\remote-routing-audit.csv" | Where-Object { $_.RRAOnTargetDomain -ne 'True' -or $_.HasMatchingProxy -ne 'True' } | Format-Table DisplayName, PrimarySmtpAddress, RemoteRoutingAddress -AutoSize
```

**Passing result:** empty second output.

**STOP if** any row prints. A stale `RemoteRoutingAddress` points at a previous
tenant or a previous domain's identity, and presents as "some users don't get
mail" days after the migration is declared done. Watch for alias drift too
(`sscanner@` primary, RRA stamped `scanner@`) — that is what the
`HasMatchingProxy` column catches.

### D3b — What else keys on the UPN

**Applies to: Both** · Entra admin centre (portal)

A UPN change is an identity change for every federated application, not just
Exchange. An application that identifies users *by UPN* stops recognising them;
one that identifies them by object ID does not. The job here is to find out
which applications are in which category, **before** any UPN is changed.

This step is portal work. The claim configuration that decides it is not
reliably readable from PowerShell, and clicking through it is how you learn what
the tenant actually looks like.

> **Session required: the Entra admin centre** — <https://entra.microsoft.com>.
> Read-only. **Global Reader** is enough.

#### D3b.1 — Narrow the list to applications anyone actually uses

A tenant can carry hundreds of enterprise applications, most of them dormant.
Start from sign-in evidence so you audit the ones that matter.

`[READ]` **Identity → Monitoring & health → Sign-in logs**

1. Set the date range to the last 30 days.
2. **Add filters → Application**, then group or sort by application.
3. Export to CSV into `$Evidence` as `sso-apps-in-use.csv`.

**Passing result:** a list of applications with real sign-ins behind them.
That list, not the full enterprise-app inventory, is your audit scope.

#### D3b.2 — For each application, find what it uses to identify a user

`[READ]` **Identity → Applications → Enterprise applications →** *(select the
app)* **→ Single sign-on**

What you see first is the **SSO mode**, and it determines the rest:

| Mode shown | What to do |
|---|---|
| **SAML** | Continue to the claim check below — this is the case that matters |
| **OIDC / OAuth** | Usually keyed on object ID and unaffected. Confirm with the app owner rather than assuming |
| **Password-based** | Entra stores a username per user. If that username is the UPN, it breaks. Check a sample user |
| **Linked** | Entra is not doing the authentication. Find out what is, and audit that instead |
| **Disabled** | No SSO configured. Not in scope |

For a **SAML** app, open section 2, **Attributes & Claims**, and read the
**Unique User Identifier (Name ID)** value:

| Name ID value | UPN change impact |
|---|---|
| `user.userprincipalname` | **Breaks.** The application will not recognise the user |
| `user.mail` | **Breaks if the primary SMTP changes**, which is a separate change — see D3 |
| `user.objectid` | Safe. Object ID does not change |
| `user.employeeid`, `user.extensionattribute*` | Safe, provided that attribute is not also being changed |

Also scan the **Additional claims** list in the same blade. An application can
accept a stable Name ID and still break because it matches on a UPN claim
further down.

`[READ]` Record one row per application:

| Application | SSO mode | Name ID source | UPN-sensitive | App owner |
|---|---|---|---|---|
| | | | Y / N | |

Save as `$Evidence\sso-upn-dependencies.csv` and send the UPN-sensitive list to
the person who signs off identity changes (see *Before you start*).

#### D3b.3 — The authentication that is not in Entra

Enterprise applications are not the whole picture:

- **AD FS**, if present. Relying party trust claim rules commonly issue UPN as
  the identifier. Check on the AD FS server: **AD FS Management → Relying Party
  Trusts →** *(each trust)* **→ Edit Claim Issuance Policy**.
- **A third-party identity provider** (any external SSO or MFA broker). Its own
  user directory may be matched on UPN or on email. Ask who administers it.
- **Applications with local accounts keyed on email address.** No federation
  involved, so nothing appears in Entra, and they still break. The app owner is
  the only source for these.
- **Certificate or device authentication** that embeds the UPN in the subject
  or SAN.

#### D3b.4 — The question to ask the client

"Ask the client" is not a step. **This** is the question, and it goes to the
application owner for each item in D3b.1, not to a general contact:

> *If this user's sign-in name changed from `first.last@old.example.com` to
> `first.last@new.example.com`, would they still be able to sign in, and would
> their existing records still be attached to them?*

The second half matters as much as the first. Some applications let the user in
and attach them to a new, empty profile.

**Passing result:** every application from D3b.1 has a row, a Name ID source,
and a named owner.

**STOP if** the answer is "nothing uses the UPN" and nobody has opened the
Single sign-on blade to check. That is an assumption, not a finding.

**STOP if** any UPN-sensitive application is identified and no UPN change plan
has been agreed with its owner. The named identity sign-off covers the change;
the application owner covers the consequence.

*Prevents: users locked out of a core business application by a UPN change that
was treated as Exchange-only cleanup.*

---

## D4 — Sign-in activity (the staleness evidence)

**Applies to: Both** · Graph

> **Session required: Microsoft Graph**, with `AuditLog.Read.All`. See [D2](#d2--directory-sync-status) to connect and confirm the tenant.

`[READ]` — [scripts/Get-SignInActivity.ps1](scripts/Get-SignInActivity.ps1)

```powershell
.\scripts\Get-SignInActivity.ps1 -OutputPath $Evidence
```

**Passing result:** a CSV with `LastInteractiveSignIn` and
`LastNonInteractiveSignIn` per user, and a non-null value for at least the users
you know are active.

**STOP if** **every** user returns null. That is not a tenant full of dormant
users — it is a missing prerequisite. Check all three:

1. `AuditLog.Read.All` in `(Get-MgContext).Scopes`
   (see [connecting.md → C3](../reference/connecting.md#c3--graph-scopes-the-discovery-scripts-need)).
2. Entra ID P1/P2 on the tenant — `signInActivity` is not populated without it.
3. **Graph PowerShell is not disabled in the tenant** (D-1). If it is, pull sign-in
   activity from Entra admin center → Users → export, and note the deviation in
   D11's sign-off table.

**Read both columns.** Interactive sign-in alone will mark service accounts,
shared mailboxes accessed via delegation, and mobile-only users as dormant. A
mailbox that shows no interactive sign-in for a year but a non-interactive
sign-in this morning is **live**.

*Prevents: the split-brain misidentification — deciding which of two mailboxes is
the real one from a single column.*

> `Get-MailboxStatistics`'s `LastLogonTime` is **not** a reliable staleness signal.
> Service processes, retention assistants, and background indexing all update it.
> Use sign-in logs plus item counts, never `LastLogonTime` alone.
>
> `NewestItemReceivedDate` — a property of **`Get-MailboxFolderStatistics`**, not
> `Get-MailboxStatistics` — *is* useful as a **delivery** signal. It shows whether
> a mailbox reported as "not receiving mail" is in fact receiving, which separates
> a client or profile fault from a transport one.

---

## D5 — Mailbox profile: type, GUIDs, size, item count

**Applies to: Both** · Cross-tenant: source tenant · Hybrid: **on-prem EMS**. In the cloud, before the move, this profiles a couple of system objects and looks like a pass.

`[READ]` — [scripts/Get-MailboxProfile.ps1](scripts/Get-MailboxProfile.ps1)

```powershell
.\scripts\Get-MailboxProfile.ps1 -Prefix Src -Label Src -OutputPath $Evidence
```

Hybrid, in on-prem EMS:

```powershell
.\scripts\Get-MailboxProfile.ps1 -Prefix '' -Label Src -OutputPath $Evidence
```

Profile **every** mailbox in scope, not a sample. The cutover-window numbers
below are only as good as the population behind them.

**STOP if** the profile's mailbox count is far below D1's count of user and
shared mailboxes on the source. You're on the wrong side, or the wrong session.

**Passing result:** a CSV with per mailbox: `RecipientTypeDetails`,
`ExchangeGuid`, `ArchiveGuid`, `ArchiveState`, `ItemCount`, `TotalItemSize`,
`TotalDeletedItemSize`, hold flags, and `IsDirSynced`.

This file is the **baseline for every post-migration verification in the
project**. Runbook 01 step X4, runbook 02 step H5, and the post-migration
checklist all compare against it. If you generate nothing else in discovery,
generate this.

What you are looking for:

- **`ExchangeGuid`** — the value that must be stamped on the target MEU for a
  cross-tenant move. Wrong or missing is the most common batch failure. **Swapped
  is the most dangerous** (D1b).
- **`ArchiveGuid` where an archive exists** — must also be stamped, and needs a
  Plan 2 entitlement on the target. Easy to miss; breaks the move at completion.
- **Item count and size** — the authoritative identity signal. A mailbox's own
  counts tell you whether it is real, far more reliably than any plan document.
- **Mailboxes over 100 GB** — these take much longer than the schedule assumes.
  Flag them now, sync them early.
- **Hold flags** — determines the preserve/destroy fork in
  [L4](../reference/licensing.md#l4--preserve-or-destroy-the-fork-that-licensing-decides).
- **Folder structure on anything that is not a plain user mailbox.** Migration
  batches can flatten nested folders into the Inbox when the source is a public
  folder or an unusual mailbox type. If a mailbox's value is *its folder tree*,
  record the tree now so you can prove it survived:

```powershell
Get-SrcMailboxFolderStatistics -Identity <mbx> -FolderScope All | Select-Object Name, FolderPath, ItemsInFolder | Export-Csv "$Evidence\folder-tree-<mbx>.csv" -NoTypeInformation
```

(Hybrid: `Get-MailboxFolderStatistics`, in on-prem EMS. `<mbx>` must be a
mailbox on that side. A mail user returns nothing.)

`[READ]` The numbers that set the cutover window:

```powershell
$p = Import-Csv "$Evidence\mailbox-profile-Src.csv"; [pscustomobject]@{ Mailboxes = @($p).Count; TotalGB = [math]::Round(($p.SizeGB | Measure-Object -Sum).Sum, 1); LargestGB = [math]::Round(($p.SizeGB | Measure-Object -Maximum).Maximum, 1); Over50GB = @($p | Where-Object { [double]$_.SizeGB -gt 50 }).Count; WithArchive = @($p | Where-Object { $_.ArchiveGuid -ne '00000000-0000-0000-0000-000000000000' -and $_.ArchiveGuid }).Count; OnHold = @($p | Where-Object { $_.LitigationHoldEnabled -eq 'True' -or $_.InPlaceHolds }).Count }
```

**Passing result:** numbers you can put in front of the client with a straight
face when they ask how long this takes.

---

## D6 — Licensing readiness

**Applies to: Both** · Graph **and** Exchange Online. The cross-tenant rows are marked.

> **Sessions required: Microsoft Graph AND Exchange Online.** See [D2](#d2--directory-sync-status).

`[READ]` Per [reference/licensing.md → L0 and L1](../reference/licensing.md).

```powershell
Get-MgSubscribedSku | Select-Object SkuPartNumber, SkuId, @{n='Enabled';e={$_.PrepaidUnits.Enabled}}, ConsumedUnits | Sort-Object SkuPartNumber | Export-Csv "$Evidence\skus-target.csv" -NoTypeInformation
```

If Graph is disabled in the tenant (D-1): M365 admin center → Billing → Licenses,
screenshot into `$Evidence`.

**Do the arithmetic. Don't tick a box.** For each SKU the move needs: free seats =
`Enabled − ConsumedUnits`. Compare that with the number of in-scope mailboxes
that will **newly** need the licence. On a hybrid that's usually all of them,
because their cloud objects are unlicensed mail users today.

```powershell
Import-Csv "$Evidence\skus-target.csv" | Select-Object SkuPartNumber, Enabled, ConsumedUnits, @{n='Free';e={[int]$_.Enabled - [int]$_.ConsumedUnits}} | Format-Table -AutoSize
```

**Passing result:** free seats ≥ mailboxes that need one, for every SKU the
move needs, written down as the two numbers side by side.

**STOP if** short. Procurement is measured in days. This is the single most
common cause of a cutover date moving, and the cheapest one to catch early.

**STOP if** in-scope users hold an **apps-only SKU** with no Exchange entitlement.
They look licensed and have no mailbox — see
[L8](../reference/licensing.md#l8--licensed-does-not-mean-has-a-mailbox).

Also confirm now, not on cutover night:

- [ ] *(Cross-tenant)* Migration add-on units ≥ batch size — [L1](../reference/licensing.md#l1--cross-tenant-mailbox-migration-license)
- [ ] *(Cross-tenant)* The migration licence is assigned to the **target MEU**, per user, and the assignment list reconciles against D1b's mapping — split work across techs produces double-licensed and unlicensed users in the same wave
- [ ] No in-scope license is group-assigned where you will later need to remove it — [L3](../reference/licensing.md#l3--group-based-licensing-does-not-release-at-the-user-level)
- [ ] No in-scope license is **dynamic-group-assigned on an attribute the migration changes** — D2c
- [ ] An archive entitlement wherever archives or holds exist (D10c checks the service plans) — [L7](../reference/licensing.md#l7--entitlements-that-are-easy-to-miss)
- [ ] The person doing the rescue is in eDiscovery Manager **and has run a test export** — [L5](../reference/licensing.md#l5--ediscovery-global-admin-does-not-inherit-it)

---

## D7 — Permissions, delegation and client footprint

**Applies to: Both** · Cross-tenant: source tenant · Hybrid: **on-prem EMS**, with the Send-As variant below

`[READ]` Cross-mailbox permissions do **not** migrate cross-tenant. On a hybrid
they mostly survive, but cross-premises delegation has limits, and a delegate
and a mailbox split across batches break. Capture them now or rebuild them from
user complaints later. **Capture all four kinds.** A "permissions export" that
only covers FullAccess is a common gap.

**Hybrid:** run these in on-prem EMS and drop `Src` from every cmdlet
(`Get-Mailbox`, not `Get-SrcMailbox`). **Except Send-As:**
`Get-RecipientPermission` does not exist on-prem. There, Send-As is an AD
permission. Use this in place of the Send-As command (the third one below):

```powershell
$mbx | ForEach-Object { Get-ADPermission -Identity $_.DistinguishedName | Where-Object { $_.ExtendedRights -like '*Send-As*' -and -not $_.IsInherited -and $_.User -notlike 'NT AUTHORITY\*' } } | Select-Object Identity, User, ExtendedRights | Export-Csv "$Evidence\sendas-permissions.csv" -NoTypeInformation
```

```powershell
$mbx = Get-SrcMailbox -ResultSize Unlimited
```
```powershell
$mbx | ForEach-Object { Get-SrcMailboxPermission -Identity $_.Identity | Where-Object { -not $_.IsInherited -and $_.User -notlike 'NT AUTHORITY\*' } } | Select-Object Identity, User, AccessRights | Export-Csv "$Evidence\mailbox-permissions.csv" -NoTypeInformation
```
```powershell
$mbx | ForEach-Object { Get-SrcRecipientPermission -Identity $_.Identity | Where-Object { $_.Trustee -notlike 'NT AUTHORITY\*' } } | Select-Object Identity, Trustee, AccessRights | Export-Csv "$Evidence\sendas-permissions.csv" -NoTypeInformation
```
```powershell
$mbx | Where-Object { $_.GrantSendOnBehalfTo } | Select-Object PrimarySmtpAddress, @{n='SendOnBehalfTo';e={$_.GrantSendOnBehalfTo -join ';'}} | Export-Csv "$Evidence\sendonbehalf.csv" -NoTypeInformation
```
```powershell
$mbx | ForEach-Object { $m = $_; $cal = (Get-SrcMailboxFolderStatistics -Identity $m.Identity -FolderScope Calendar | Where-Object { $_.FolderType -eq 'Calendar' } | Select-Object -First 1).Name; if ($cal) { Get-SrcMailboxFolderPermission -Identity "$($m.PrimarySmtpAddress):\$cal" -ErrorAction SilentlyContinue | Where-Object { $_.User -notlike 'Default' -and $_.User -notlike 'Anonymous' } | Select-Object @{n='Mailbox';e={$m.PrimarySmtpAddress}}, FolderName, User, AccessRights } } | Export-Csv "$Evidence\calendar-permissions.csv" -NoTypeInformation
```

> The calendar command resolves the folder's **localized name** first. Hard-coding
> `:\Calendar` silently returns nothing on any mailbox whose language is not
> English, and a silent nothing reads as "no delegates".

**Passing result:** four CSVs. Non-empty is normal — shared mailboxes are usually
the bulk of it.

**STOP if** all four are empty on an organisation with shared mailboxes. That
isn't "no delegation". It's the wrong side or the wrong session. Re-run
`$mbx.Count` and compare it with D5's count.

**STOP if** the permission set includes cross-mailbox delegation between a mailbox
in scope and one **not** in scope. That is a dependency the migration plan does not
currently handle: after the move, the delegation breaks and the two mailboxes are
in different tenants. Raise it before cutover, not after.

**STOP if** a delegate and the shared mailbox they access are in **different
batches**. Keep delegate + delegated together; splitting them is the single most
reliable way to generate "I can't open the shared mailbox" tickets on cutover
morning.

What to do with orphans: a permission entry that resolves to a **former employee**
is not re-granted to the nearest name match. Confirm with the client and record it
as *not carried forward*. A first-name match can grant an unrelated user access to
a sensitive mailbox. Team calendars that users open as
a *calendar* rather than a mailbox are better rebuilt as shared mailboxes than
carried as folder permissions.

#### Mobile devices and Outlook clients

`[READ]` Same side, same mailbox list. This tells you the size of the
post-cutover reconfiguration effort, and who will call the service desk first.
On a hybrid, drop `Src` from the first command (on-prem EMS). Run the second
in Exchange Online (prefix `Cloud`, or none).

```powershell
Get-SrcMailbox -ResultSize Unlimited | ForEach-Object { Get-SrcMobileDeviceStatistics -Mailbox $_.Identity -ErrorAction SilentlyContinue | Select-Object @{n='Mailbox';e={$_.Identity}}, DeviceModel, DeviceOS, LastSuccessSync, DeviceAccessState } | Export-Csv "$Evidence\mobile-devices.csv" -NoTypeInformation
```
```powershell
Get-TgtActiveSyncOrganizationSettings | Format-List DefaultAccessLevel, AdminMailRecipients
```

**Passing result:** a device list. Devices with `LastSuccessSync` in the last 7
days are the ones that will need re-enrolment attention.

**STOP if** the target's `DefaultAccessLevel` is `Quarantine` and
`AdminMailRecipients` is empty. Every re-enrolled phone after cutover lands in
device quarantine with nobody notified, and each one is a ticket where the tech
checks `ActiveSyncEnabled` on the mailbox and misses the device state. Either
populate the recipients and own the approval queue, or agree the posture with the
client before cutover.

Also record, for the help desk script:

- **Outlook profiles.** Cross-tenant moves need a **new profile**; the old one
  stays bound to the source tenant and shows "inbox count went up but nothing
  new". Hybrid moves usually repair in place via autodiscover.
- **Autodiscover authority after cutover.** On-prem SCP in AD, any GPO that
  pins Outlook to a profile or blocks profile creation, and whether `Online`
  vs `Cached` mode is forced. A restrictive profile GPO can leave moved items
  stranded in a local OST.

> This is a **scale** signal. Mail path and routing are captured at contract
> stage and are out of scope for this checklist.

*Prevents: the half-export; the calendar-sharing failure; access granted to the
wrong person on a name match; the ActiveSync quarantine ticket loop; the
"migrated but Outlook is empty" morning.*

---

## D10 — Special objects

Things that own email addresses, hold mail, or sync users, and that the mailbox
inventory does not show.

### D10a — Public folders

**Applies to: Hybrid** · On-prem EMS

`[READ]` On-prem EMS:

```powershell
Get-OrganizationConfig | Format-List PublicFoldersEnabled, RemotePublicFolderMailboxes, PublicFolderMailboxesMigrationComplete
```
```powershell
Get-PublicFolder -Identity "\" -Recurse -ResultSize Unlimited | Select-Object Name, ParentPath, MailEnabled, FolderClass | Export-Csv "$Evidence\public-folders.csv" -NoTypeInformation
```
```powershell
Get-MailPublicFolder -ResultSize Unlimited | Select-Object Name, PrimarySmtpAddress, @{n='Proxies';e={$_.EmailAddresses -join ';'}} | Export-Csv "$Evidence\mail-public-folders.csv" -NoTypeInformation
```
```powershell
Get-PublicFolderStatistics -ResultSize Unlimited | Select-Object Name, FolderPath, ItemCount, TotalItemSize | Export-Csv "$Evidence\pf-statistics.csv" -NoTypeInformation
```

**Passing result:** either no public folders, or a list with sizes and a named
owner for every **mail-enabled** one.

**Read user folders and system folders separately.** Exchange creates its own
mail-enabled system folders, and they bury the real ones. Count only the user
folders:

```powershell
Import-Csv "$Evidence\mail-public-folders.csv" | Where-Object { $_.Name -notmatch '^(OWAScratchPad|schema-root|StoreEvents|SCHEDULE\+ FREE BUSY|OFFLINE ADDRESS BOOK|Internet Newsgroups|EFORMS REGISTRY|NON_IPM_SUBTREE|Events Root)' } | Format-Table Name, PrimarySmtpAddress -AutoSize
```

Check every folder's proxy domains against `Get-AcceptedDomain`. An address in
a domain that isn't accepted means an email address policy is stamping a
domain the organisation doesn't own. That policy may serve real objects too.

**STOP if** a mail-enabled public folder owns an address that the design assigns
to a new shared mailbox or group in the cloud. The on-prem PF keeps the address in
AD; inbound mail keeps landing in the PF; the cloud mailbox sits empty and nobody
notices until the documents stop arriving. Mail-disable the PF *before* the
address moves, and
migrate PF content as its own track — the public-folder-to-group path targets
M365 Groups, not shared mailboxes, and flattens the folder tree.

### D10b — Service, system and catch-all identities

**Applies to: Both**

`[READ]` From D1/D1c, list every recipient that is not a person and record its
disposition:

- `dmarc@`, `abuse@`, `postmaster@` and other RFC/role mailboxes. A reporting
  address that isn't on the move list starts bouncing at cutover, and nobody
  notices, because nobody reads it
- Scanner / MFP / no-reply senders and the **SMTP relay sources** that use them
  (the on-prem receive connectors that accept them identify the sources)
- Vendor-originated alert senders, and address book entries at vendors that still
  point at old addresses — third parties keep sending to a retired domain long
  after cutover
- Journal and archive mailboxes
- Any identity used by a **third-party sync or backup tool** (D2)

**Passing result:** every row has *move / recreate / retire* and an owner.

### D10c — Archives, retention and holds

**Applies to: Both** · Pairs with D6

`[READ]` Already captured in D5 (`ArchiveGuid`, hold flags). Now check that the
target licence can hold them. **Read the service plans. Don't infer them from
the product name.** Plans that look similar differ on archive entitlement:

```powershell
Get-MgSubscribedSku | ForEach-Object { $s = $_; $_.ServicePlans | Where-Object { $_.ServicePlanName -like 'EXCHANGE*' } | Select-Object @{n='Sku';e={$s.SkuPartNumber}}, ServicePlanName, ProvisioningStatus } | Format-Table -AutoSize
```

**Passing result:** for every SKU in-scope users will hold, you know whether it
includes an archive entitlement. Expect Exchange Online Plan 2 or an Exchange
Online Archiving service plan. *Verify the plan names against Microsoft's
current licensing service-plan reference.*

**STOP if** D5 shows archives, holds or mailboxes near the primary quota, and the
target SKU has no archive entitlement. **STOP if** D5 wasn't run against the
side the mailboxes are on. Then the archive risk is unmeasured, which isn't
the same as absent.

Also confirm:

- [ ] Retention policies on the source that will not exist on the target
- [ ] Any mailbox whose *only* value is historical (ex-employee archives) has a
      preserve/destroy decision per [L4](../reference/licensing.md#l4--preserve-or-destroy-the-fork-that-licensing-decides)

*Prevents: mail stranded in an object nobody is watching; orphaned role mailboxes;
third parties still sending to a retired address after go-live.*

---

## D11 — Discovery sign-off

Discovery is complete when all of the following are true. Attach this table to the
project record.

Mark rows that don't apply to the migration type **N/A**, not ticked.

| # | Applies | Check | Evidence file | Done |
|---|---|---|---|---|
| — | Both | Contract-stage prerequisites confirmed: in-scope list, **named identity sign-off**, domain disposition, gateway and DNS owners | (this doc) | ☐ |
| D-1 | Both | Tenant identity verified in every session; Graph availability known; accepted-domain types recorded | (console, this doc) | ☐ |
| D1 | Both | Recipient inventory, both sides, reconciled **by object class** | `recipients-*.csv` | ☐ |
| D1a | Both | Cross-tenant: collisions explained, one object per person. Hybrid: every unmatched source object explained | `collisions.csv` | ☐ |
| D1b | Cross-tenant | Staged MEU audit clean: GUID per person, **all** X500s, target-domain SMTP, scope group, target-address CSV | `staged-identity-audit.csv` | ☐ |
| D1c | Both | DGs, dynamic DGs, contacts exported; non-universal groups named; no duplicate SMTP across object types | `distribution-groups.csv` et al. | ☐ |
| D2 | Both | Sync status known; write-authority decided per object; Entra Connect healthy and in-scope OUs synced | `dirsync-status.csv` | ☐ |
| D2b | Hybrid | Soft-match posture recorded | (this doc) | ☐ |
| D2c | Both | No licence keyed on an attribute the migration changes | (Entra) | ☐ |
| D3 | Both | UPN vs. primary SMTP mismatches counted; `PrimarySmtpCount` is 1 for every object | `upn-inventory-*.csv` | ☐ |
| D3 | Both | Routing address (`*.mail.onmicrosoft.com`) present on every mailbox and mail user in scope | `missing-routing-address.csv` | ☐ |
| D3a | Hybrid | RemoteRoutingAddress audit empty | `remote-routing-audit.csv` | ☐ |
| D3b | Both | UPN-keyed applications listed, each with Name ID source and a named owner | `sso-upn-dependencies.csv` | ☐ |
| D4 | Both | Sign-in activity captured, **both** columns non-null | `signin-activity.csv` | ☐ |
| D5 | Both | Mailbox profile baseline captured **for every in-scope mailbox, from the side they are on**; folder trees recorded where they matter | `mailbox-profile-*.csv` | ☐ |
| D6 | Both | Free seats ≥ mailboxes needing one, as two numbers; cross-tenant licence reconciled per MEU | `skus-target.csv` | ☐ |
| D7 | Both | Permissions captured from the mailbox side — FullAccess, SendAs, SendOnBehalf, calendar; delegates batched with their mailboxes; mobile footprint and ActiveSync posture recorded | `mailbox-permissions.csv` et al. | ☐ |
| D10 | Both | Public folders (hybrid), role/system identities, journaling dispositioned; archive entitlement confirmed from service plans | `public-folders.csv`, `mail-public-folders.csv` | ☐ |
| — | Both | Every mailbox in scope triaged live / accidental / stale | [know-your-objects.md](know-your-objects.md) | ☐ |

**STOP if** any applicable row is unticked and someone is asking you to start the move. An
unticked row is not an administrative gap — it is a specific failure this playbook
has already watched happen.
