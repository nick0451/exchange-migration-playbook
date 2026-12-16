# Tests

**Runs the discovery scripts against stub cmdlets and asserts that the STOP
conditions actually fire. No tenant, no credentials, no network.**

```powershell
.\Invoke-DiscoveryTests.ps1              # 47 tests, exit 0 = all passed
.\Invoke-DiscoveryTests.ps1 -KeepOutput  # keep the generated CSVs to inspect
```

Run it after any edit to a discovery script, and after any edit to a runbook
that changes what a script is supposed to catch.

---

## Why this exists

A runbook can say "STOP if any mailbox is missing its routing address" and the
script can still fail to tell you. The gate is only real if it fires.

These tests assert the firing, not the wording — against fixtures that contain
the failure modes deliberately:

| Fixture | What it reproduces | Catalog |
|---|---|---|
| `bob.smith` in **both** tenants, same name, same alias, 4 items vs 22,940, different `ExchangeGuid`, created 3 days ago | The accidental mailbox / split-brain | [F3](../reference/failure-catalog.md), F6 |
| `carol@source.example.com` with `EmailAddressPolicyEnabled: $false` and no routing address | Hybrid move that completes and then stops receiving mail | F13 |
| `shared-sales` — no interactive sign-in ever, non-interactive today | A live shared mailbox misjudged as dormant | F31 |
| `eve@source.example.com` — no sign-in data at all | Absence of data read as evidence of dormancy | F32 |
| `broken@source.example.com` — empty `ExchangeGuid` | A mailbox that cannot be staged cross-tenant | F7 |
| `carol` licensed **by group** | User-level licence removal that silently does nothing | F22 |
| `dave` on litigation hold | The preserve/destroy fork | F23 |
| `frank` at 137 GB, and `eve` with no `LegacyExchangeDN` | Sizing surprises; X500 that will NDR replies | F8 |
| `bob.smith` cloud UPN ≠ on-prem UPN | Pre-existing divergence | F21 |

`LastLogonTime` is deliberately recent on **both** Bob Smith mailboxes, so the
suite proves the weak signal cannot separate them and the item count can.

---

## What it covers

| Section | Asserts |
|---|---|
| 1. `Get-RecipientInventory` | Inventory runs both tenants; types resolve; collisions visible |
| 2. `Get-UpnInventory` | UPN≠SMTP found; **routing address gate fires**; X500 source captured |
| 3. `Get-MailboxProfile` | Byte-string parser; folder totals; empty-GUID STOP; archive detection; hold capture |
| 4. `Get-SignInActivity` | Both sign-in columns read; no-data ≠ stale; STOP on zero coverage; missing-scope warning |
| 5. `Get-DirSyncStatus` | Write authority per object; mixed-authority warning; stale-sync STOP; UPN divergence |
| 6. Know-your-objects | The K5 decision table separates live from accidental on real signals |
| 7. Licensing reads | Group vs direct assignment; dynamic group; SKU found without a hardcoded GUID |
| 8. Single-result regression | See below |

Three scenario switches exercise the failure paths directly: sign-in data
suppressed, `AuditLog.Read.All` missing, and directory sync 9 hours stale.

---

## The bug this suite already caught

In Windows PowerShell 5.1, `.Count` on a **single** `PSCustomObject` returns
empty — not 1:

```powershell
$one = [pscustomobject]@{ A = 1 }
$one.Count        # →  (empty)
@($one).Count     # →  1
```

Four scripts built their row collection with a bare `foreach`, which yields a
scalar when it produces one item. So with exactly one mailbox missing its
routing address, the script printed:

```
STOP (hybrid):  mailbox(es) are missing the routing address.
```

The count was blank and the warning read like a formatting glitch rather than a
gate. The CSV was correct throughout — only the number an engineer reads
was missing.

**Fixed** by wrapping the collections: `$rows = @(foreach (...) { ... })`, plus
`@($rows | Group-Object ...)` in `Get-DirSyncStatus.ps1` and one instance in
[00-discovery-checklist.md](../discovery/00-discovery-checklist.md).

Section 8 keeps it fixed. The target-tenant fixture holds exactly **one**
mailbox, which is the case that triggers it — the bug is invisible on any larger
data set, which is why a hand-run against a populated tenant would not have found
it.

---

## Files

| File | Purpose |
|---|---|
| `Invoke-DiscoveryTests.ps1` | The suite. Exit 0 = pass, 1 = fail. Writes `test-results.csv`. |
| `MockM365/MockM365.psm1` | Stub cmdlets + fixtures. Nothing here touches a network. |
| `tenant-setup.md` | What to provision for a real read-only pass against a live tenant. |

## Adding a fixture

Add the object to `$script:SrcMailboxes` / `$script:TgtMailboxes` in the module,
then add a `Test-Case` naming what it proves and the catalog entry it maps to:

```powershell
Test-Case 'Short name for the check' -Proves 'What this demonstrates' -Maps 'F13' {
    @($rows | Where-Object { ... }).Count -eq 1
}
```

**Always `@(...)` around a collection before `.Count`.** That is the bug above,
and it is easy to reintroduce.

## Limits

These are stubs, not Exchange. The suite proves the scripts' **logic** — property
names, output shape, whether gates fire. It cannot prove that the real cmdlets
return what the stubs return.

That is what [tenant-setup.md](tenant-setup.md) is for, and it is why the
objectives still list a live read-only pass as outstanding.
