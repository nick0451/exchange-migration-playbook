# Roadmap

This playbook is published **checklist-first**. Every step is written to the
standard in [CLAUDE.md](claude.md): evidence before action, labelled reads and
writes, stop-points. Not every step has been run against a live tenant yet.
Field testing adds detail and corrections as it happens. It does not hold back
release.

If you run any of this in the field, the most useful feedback is a step that
was **unclear**, **ran on the wrong side** or **passed when it should have
stopped**. Describe the shape of the environment, never the client. See
[Contributing](README.md#contributing).

---

## Maturity

| Area | Status | What that means |
|---|---|---|
| [Discovery checklist](discovery/00-discovery-checklist.md) + scripts | **Field-run once (hybrid)** | Run end to end on one live hybrid engagement. Defects from that run are fixed and covered by the mock harness. Cross-tenant discovery not yet run live |
| [Mock test harness](tests/) | **Passing** | 71 assertions across the discovery scripts. No tenant needed |
| [Know your objects](discovery/know-your-objects.md) | Written, not field-verified | |
| [01 Cross-tenant move](runbooks/01-cross-tenant-mailbox-migration.md) | Written, not field-verified | Needs the cross-tenant migration add-on and two tenants |
| [02 Hybrid move](runbooks/02-hybrid-mailbox-move.md) | **Field-run (hybrid, first production waves)** | H4.1–H4.4 and H5.1–H5.2 run across three production waves; field findings merged as F56–F61. H0–H3 and H6 not yet run from this document |
| [03 Identity / UPN cutover](runbooks/03-identity-upn-cutover.md) | Written, not field-verified | |
| [04 Deactivation & clear](runbooks/04-mailbox-deactivation-and-clear.md) | Written, not field-verified | |
| [05 Accidental-mailbox remediation](runbooks/05-accidental-mailbox-remediation.md) | Written, not field-verified | |
| [06 Content rescue & merge](runbooks/06-mailbox-content-rescue-and-merge.md) | Written, not field-verified | |
| [Hybrid lab](lab/00-build-hybrid-lab.md) | Written, not built | The route to testing 02, 03, 04 and 06 without a client |

"Not field-verified" does not mean untrustworthy. It means the steps follow
documented cmdlet behaviour and the playbook's rules, but nobody has yet run
them on a real tenant. Watch especially for parameters marked *verify against
current Microsoft documentation*.

---

## Now — usability for the first public release

- [x] Anonymity gate ([tools/Test-Anonymity.ps1](tools/Test-Anonymity.ps1)) and pre-commit hook
- [x] README rewritten as a start-here page: pick your migration type, follow the path
- [x] **Discovery step list cut from 22 to 19.** D0 removed (scope is fixed at
      contract stage), D2a merged into D2, D8 merged into D7
- [x] **Every discovery step tagged cross-tenant / hybrid / both** (MD-1), so a
      hybrid engineer is never walked into a cross-tenant-only step
- [x] Interactive checklist: dim the steps that don't apply to the selected
      migration type, and run per-mailbox reads on-prem for hybrid (HTML-3)
- [x] Interactive checklist: an unprefixed session is a valid setting, not an
      error (HTML-4); evidence filenames no longer depend on the prefix (part of HTML-8)
- [x] A step marked Done with nothing pasted exports as "Done — no evidence recorded" (REV-3)
- [x] Hybrid Send-As read via `Get-ADPermission`. `Get-RecipientPermission` doesn't exist on-prem
- [x] First public push
- [x] Escalation page: when to stop, what to capture, who to call, steps that need a second person

## Next — discovery output that can't be misread

From the first live run. Each item is a place where correct data was collected
and then misread or silently dropped.

| # | Change |
|---|---|
| REV-1 | `Get-RecipientInventory.ps1` prints the reconciliation **by object class** itself. The checklist now has a manual per-class command; the script should do it. See [F53](reference/failure-catalog.md) |
| REV-4 | D2's mixed-authority warning names the cloud-authored objects and shows whether each is licensed or has a mailbox |
| REV-5 | D4 gains a has-mailbox / licensed column, so missing sign-in data narrows to a short list |
| REV-6 | A script prints D6's seat arithmetic against the D5 mailbox count. The checklist computes free seats; the comparison is still by hand |
| REV-7 | Public-folder proxy domains validated against accepted domains automatically. System-folder filtering is in the checklist now |
| REV-8 | `missing-routing-address.csv` carries a label, so a second run in the same folder doesn't overwrite the first |
| REV-9 | Any "both sides" step detects when both sides were read from one session |
| HTML-1 | `{{SCRIPTS}}` defaults to `.`, with a check that the scripts are where you think |
| HTML-2 | S0 gets a folder-wide parse check, to catch a bad copy before a client session is involved |
| HTML-5 | Hybrid mode uses one cloud prefix rather than a source/target tenant pair. Prefix labels and defaults already follow the migration type |
| HTML-7 | Execution badges name the session (EXO vs Graph), not just the machine |
| HTML-8 | Evidence filenames are fixed `Src` / `Tgt` labels now. A `{{LBL}}` variable would let two runs share a folder |

## Later

- **`Get-UpnInventory.ps1` flags unaccepted-domain proxies itself**, with an
  `UnacceptedProxy` column. The checklist does it by hand today (F59).
- **A wave-tracking sheet** fed by H5.5's location read, so "has this user moved?"
  has one authoritative answer (F61).

- **HTML-6 — attach the CSV each step produced.** The page records a digest
  (name, size, hash, row count, headers) and evaluates the step's STOP rule
  against it, which turns a claimed pass into a computed one. Unparseable must
  read as UNKNOWN, never as pass. Advisory only; never blocks by default.
- **New check:** an email address policy stamping addresses in a domain that is
  not an accepted domain. It showed up on system folders in the field and would
  affect real objects the same way.
- **Possible change (OPEN-8):** classify mail users in the routing-address gate
  by whether their external address is inside an accepted domain. Deliberately
  deferred: a smarter exclusion carries the same risk as the defect that put
  them back in.

## Testing — runs alongside, not ahead

- [ ] Live hybrid pass of the **compacted** checklist
- [ ] Live cross-tenant discovery pass (needs the add-on and a second tenant)
- [ ] Build the [hybrid lab](lab/00-build-hybrid-lab.md) and walk 02 → 03 → 04 → 06 in it
- [ ] First live run of 01 on a test pair of tenants

## Open questions — need evidence, not recall

| # | Question | How it closes |
|---|---|---|
| OPEN-1 | Does the cross-tenant migration add-on consume a unit on licence assignment or on batch completion? | Ask at purchase. It decides whether a failed batch costs a unit |
| OPEN-2 | The exact error and originating cmdlet behind [F41](reference/failure-catalog.md) | `Get-MigrationUser -BatchId <x> \| Get-MigrationUserStatistics \| Format-List ErrorSummary`. Until it's captured, F41 stays a test, not a rule |
| OPEN-3 | Does one Entra ID P1 seat enable `signInActivity` tenant-wide, or only for licensed users? | Decides the licensing floor in [tests/tenant-setup.md](tests/tenant-setup.md) |
| OPEN-4 | Current SKU part number for the cross-tenant add-on | Deliberately not hardcoded. See [L1](reference/licensing.md) |
| OPEN-9 | Why do only users with a prior dual-mailbox remediation fail on an unaccepted-domain proxy ([F59](reference/failure-catalog.md#f59--a-proxy-on-a-domain-the-tenant-does-not-accept))? | Compare a failing remediated user's cloud object with a passing user's, attribute by attribute. Until then, F59 is a test, not a STOP |
| OPEN-5 | Does `Get-InboundConnector` support `-IncludeTestModeConnectors`, and in which module version? | `Get-Help Get-InboundConnector -Parameter *` on a live tenant |
| — | `New-MigrationEndpoint` / `New-MigrationBatch` parameter sets in runbook 01 (X1.5, X3.3) | Confirm against a current tenant |
