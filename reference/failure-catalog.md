# Reference — Failure catalog

**Every known failure mode, and the runbook step that makes it structurally
impossible.**

Seeded from real cross-tenant and hybrid migrations delivered during 2026, where
the mailbox moves succeeded and the work around them repeatedly did not.
Engagements are identified by shape, never by name.

**How to use this file:**

- **Before a project** — read it. Confirm every preventing step is actually in the
  plan, with a named owner.
- **During an incident** — find the symptom, go to the step.
- **After a project** — add what you found. A failure that happens twice was not
  catalogued the first time.

---

## The core five

These cost days when they occur. Each has a dedicated gate.

### F1 — Unverified provisioning

| | |
|---|---|
| **What happens** | Objects are created and assumed correct. Nobody reads them back. The defect surfaces at batch time, after the window has opened. |
| **Why it is easy** | The create command returns success. Success means the command ran, not that the object is right. |
| **Prevented by** | [01 X2.3](../runbooks/01-cross-tenant-mailbox-migration.md#x23--stamp-the-migration-attributes) — mechanical four-way verification of `ExchangeGuid`, `ArchiveGuid`, X500 and type |
| | [01 X3.2](../runbooks/01-cross-tenant-mailbox-migration.md#x32--pre-flight-every-row) — pre-flight every row before the batch |
| | [Post-migration verification](../templates/post-migration-verification.md) — per mailbox, not per wave |
| **Principle** | Every create/convert/move ends with a read-back against expected values. |
| **Tell** | Anyone saying "it should be fine, we created it yesterday." |

### F2 — License-before-clear ordering

| | |
|---|---|
| **What happens** | A mailbox is deleted while Exchange still believes it is licensed. The delete half-applies, leaving the object gone in one system and alive in the other. |
| **Why it is easy** | The delete returns success. Entra and Exchange Online reconcile on their own schedule, and nothing tells you they have not. |
| **Prevented by** | [04 C3.3](../runbooks/04-mailbox-deactivation-and-clear.md#c33--the-gate--confirm-both-systems-agree) — the gate: both systems must agree, across consecutive reads |
| | [L2](licensing.md#l2--a-mailbox-stays-alive-while-it-is-licensed) |
| **Principle** | Where step B no-ops if step A has not registered, say so at both steps. |
| **Tell** | "I removed the licence, so let's delete it" — in the same breath. |

### F3 — Split-brain misidentification

| | |
|---|---|
| **What happens** | Two mailboxes exist for one person and the wrong one is identified as real, from the plan rather than from the objects' own counts. |
| **Why it is easy** | The accidental mailbox carries the *correct* name and address. That is precisely what makes it confusing. |
| **Prevented by** | [know-your-objects.md](../discovery/know-your-objects.md) — triage from item count, creation time and both sign-in columns |
| | [K6](../discovery/know-your-objects.md#k6--record-the-verdict-before-acting) — a recorded verdict before any destructive step |
| | [04 C1](../runbooks/04-mailbox-deactivation-and-clear.md#phase-c1--confirm-the-target-is-the-target) — confirm by `ExchangeGuid` against the triage record |
| **Principle** | Identify objects by their own authoritative counts, never by plan assumption. |
| **Tell** | A destructive command whose target was chosen by display name. |

### F4 — Global Admin ≠ eDiscovery Manager

| | |
|---|---|
| **What happens** | A rescue is planned assuming Global Admin can export. It cannot, and role propagation adds up to a day in the middle of an incident. |
| **Why it is easy** | Global Admin covers nearly everything else, so the exception is not where anyone looks. |
| **Prevented by** | [L5](licensing.md#l5--ediscovery-global-admin-does-not-inherit-it) — membership check **and** a test export before any timeline is promised |
| | [06 E0](../runbooks/06-mailbox-content-rescue-and-merge.md#phase-e0--prerequisites-for-the-export-path) |
| **Principle** | The confirming read is a test export, not a role group listing. |
| **Tell** | "I'm Global Admin, I can do it." |

### F5 — Destroying before verifying the PST

| | |
|---|---|
| **What happens** | An export reports completion, the source is cleared on that basis, and the export was incomplete. |
| **Why it is easy** | The job's own status is the most visible signal and the least meaningful one. |
| **Prevented by** | [04 C2.2](../runbooks/04-mailbox-deactivation-and-clear.md#c22--open-it-and-count-the-items) — open the PST, count recursively, compare, hash |
| | [05 R4](../runbooks/05-accidental-mailbox-remediation.md#phase-r4--verify-the-rescue) — verify before clear, always in that order |
| **Principle** | Destructive steps carry: what makes them irreversible, what backup must exist, and the confirming read that proves the backup is real. |
| **Tell** | "The export said completed." |

---

## Cross-tenant migration

### F6 — Licence assigned before the MEU was staged

**Symptom:** target identity becomes a `UserMailbox`; the batch fails; the identity
the move needs is occupied.

**Prevented by:** [01 X2](../runbooks/01-cross-tenant-mailbox-migration.md#phase-x2--stage-target-objects-the-gate-that-prevents-split-brain)
— the fixed order MEU → licence → confirm still MailUser → batch; the gate at
[X2.5](../runbooks/01-cross-tenant-mailbox-migration.md#x25--the-gate).

**Recovery:** [runbook 05](../runbooks/05-accidental-mailbox-remediation.md).
**Do not delete the accidental mailbox first** — rescue, then clear.

### F7 — `ExchangeGuid` mismatch

**Symptom:** batch fails with a GUID or target-object mismatch.

**Prevented by:** [01 X2.3](../runbooks/01-cross-tenant-mailbox-migration.md#x23--stamp-the-migration-attributes)
— compare mechanically, never by eye. Two 36-character GUIDs look identical
when they are not.

### F8 — X500 not stamped

**Symptom:** after cutover, replies to pre-migration mail NDR; Outlook autocomplete
entries fail. **Invisible until a user tries it.**

**Prevented by:** [01 X2.3](../runbooks/01-cross-tenant-mailbox-migration.md#x23--stamp-the-migration-attributes),
verified at [V3.5](../templates/post-migration-verification.md#v3--addressing-and-mail-flow-to-the-mailbox)
— reply to a **pre-migration** message as an explicit check.

**Recovery:** [03 I3.2](../runbooks/03-identity-upn-cutover.md#i32--the-x500-check-stated-plainly).
Users may also need their autocomplete cache cleared.

### F9 — Archive left behind

**Symptom:** target mailbox has no archive; batch failed at completion, or
completed without it.

**Cause:** `ArchiveGuid` not stamped, or no Plan 2 entitlement on the target.

**Prevented by:** [01 X2.1](../runbooks/01-cross-tenant-mailbox-migration.md#x21--read-the-source-values-you-must-reproduce)
(consistency check), [L7](licensing.md#l7--entitlements-that-are-easy-to-miss),
verified at [V4](../templates/post-migration-verification.md#v4--archive).

### F10 — Mailbox silently skipped by the batch

**Symptom:** a user is in the CSV but never appears in the batch.

**Cause:** not a member of the source `MailboxMovePublishedScopes` group.

**Prevented by:** [01 X1.3](../runbooks/01-cross-tenant-mailbox-migration.md#x13--source-tenant-scope-group)
— `Compare-Object` the group against the scope list; it must return nothing.

### F11 — Cross-tenant migration licence not procured

**Symptom:** batch cannot complete; discovered inside the cutover window.

**Prevented by:** [D6](../discovery/00-discovery-checklist.md#d6--licensing-readiness),
[L1](licensing.md#l1--cross-tenant-mailbox-migration-license). Procurement is days.
**This is the most common cause of a cutover date moving, and the cheapest to catch.**

### F12 — Permissions and delegation not rebuilt

**Symptom:** after cutover, delegates cannot open mailboxes; shared mailboxes
inaccessible.

**Cause:** cross-mailbox permissions do not migrate cross-tenant. Ever.

**Prevented by:** [D7](../discovery/00-discovery-checklist.md#d7--permissions-delegation-and-client-footprint)
— capture before; [V5](../templates/post-migration-verification.md#v5--permissions-and-delegation)
— rebuild and **test**, after.

---

## Hybrid

### F13 — Routing address missing

**Symptom:** move will not complete, or completes and the mailbox stops receiving
mail. **Users find this before you do.**

**Prevented by:** [02 H2](../runbooks/02-hybrid-mailbox-move.md#phase-h2--the-routing-address-gate)
— check the policy *and* every mailbox; `Missing routing` must be 0.
Also caught in discovery at [D3](../discovery/00-discovery-checklist.md#d3--upn-and-proxy-address-inventory).

> Checking the address policy is not enough. Mailboxes with
> `EmailAddressPolicyEnabled: $false` are excluded from stamping — and those are
> exactly the mailboxes somebody customised.

### F14 — `Update-EmailAddressPolicy` rewrote unrelated addresses

**Symptom:** users outside the project have new primary SMTP addresses.

**Cause:** the policy re-stamps **every** matching recipient, not your wave.

**Prevented by:** [02 H2.3](../runbooks/02-hybrid-mailbox-move.md#h23--stamp-the-missing-ones)
— Route A (per mailbox) by default; Route B only with written authorization.

### F15 — On-prem object not converted after the move

**Symptom:** on-prem still shows `UserMailbox`; mail is delivered on-premises to a
mailbox that no longer holds the user's data. **Urgent.**

**Prevented by:** [02 H5.2](../runbooks/02-hybrid-mailbox-move.md#h52--on-prem-is-now-a-remote-mailbox),
[V7.1](../templates/post-migration-verification.md#v7--source-side).

### F16 — On-prem objects deleted after migration

**Symptom:** cloud identity and mailbox disappear.

**Cause:** the on-prem object is still the sync source. Deleting it deletes the
cloud object.

**Prevented by:** [02 H6](../runbooks/02-hybrid-mailbox-move.md#phase-h6--what-stays-behind)
— the on-prem `RemoteUserMailbox` stays, permanently, while sync is in place.

### F17 — Bad item limit raised instead of investigated

**Symptom:** items missing after a move that reported success.

**Cause:** `-BadItemLimit` raised to get a move through.

**Prevented by:** [02 H4.3](../runbooks/02-hybrid-mailbox-move.md#h43--monitor) —
read the bad items; raising the limit agrees to lose them. It requires
[authorization](../templates/change-authorization.md) and client disclosure
**before** completion.

---

## Identity

### F18 — UPN change reverted at the next sync

**Symptom:** a cloud UPN change silently reverts.

**Cause:** the object is synced; the write went to the wrong side.

**Prevented by:** [03 I0](../runbooks/03-identity-upn-cutover.md#phase-i0--establish-write-authority-do-this-first-every-time)
— read `onPremisesSyncEnabled` and route the write accordingly.

### F19 — UPN changed, primary SMTP not

**Symptom:** the user signs in as one identity and sends as another. Works —
confusingly — until something breaks and nobody can explain why.

**Cause:** two attributes, two cmdlets, treated as one change.

**Prevented by:** [03 I1.3](../runbooks/03-identity-upn-cutover.md#i13--change-the-primary-smtp-address--separately)
— both values verified in one read;
[V3.3](../templates/post-migration-verification.md#v3--addressing-and-mail-flow-to-the-mailbox).

### F20 — Old SMTP address removed

**Symptom:** NDRs from every correspondent using the previous address.

**Prevented by:** [03 I1.3](../runbooks/03-identity-upn-cutover.md#i13--change-the-primary-smtp-address--separately)
— the old address is retained as a secondary. Removing it is an authorized
decision, never a tidy-up.

### F21 — Cloud and on-prem UPNs already diverged

**Symptom:** discovery finds users whose cloud UPN does not match on-prem.

**Prevented by:** [D2](../discovery/00-discovery-checklist.md#d2--directory-sync-status),
[03 I4](../runbooks/03-identity-upn-cutover.md#phase-i4--when-the-two-sides-have-already-diverged)
— enumerate all, fix none in bulk, write to the authoritative side.

> Widespread divergence means a sync problem underneath. Migrating on top of it
> moves the problem into the new tenant rather than leaving it behind.

---

## Decommissioning and rescue

### F22 — Group-based licence would not release

**Symptom:** licence reappears after removal; mailbox will not release.

**Prevented by:** [L3](licensing.md#l3--group-based-licensing-does-not-release-at-the-user-level),
[04 C3.1](../runbooks/04-mailbox-deactivation-and-clear.md#c31--determine-the-assignment-source)
— read `AssignedByGroup` **before** attempting removal.

### F23 — Preservation lost by removing the licence first

**Symptom:** a mailbox that should have become an inactive mailbox did not; the
content is on a normal soft-delete clock.

**Prevented by:** [L4](licensing.md#l4--preserve-or-destroy-the-fork-that-licensing-decides),
[04 C0](../runbooks/04-mailbox-deactivation-and-clear.md#phase-c0--decide-the-fork-in-writing)
— decide the fork in writing before touching either.

> The preserve path inverts the usual instinct: apply the hold, **keep** the
> licence, then delete. Easy to get backwards under time pressure.

### F24 — User account deleted to fix a mailbox problem

**Symptom:** OneDrive, Teams chat history, group memberships and app assignments
gone.

**Prevented by:** [05 R5](../runbooks/05-accidental-mailbox-remediation.md#phase-r5--clear-the-accidental-mailbox-keep-the-user)
— remove the licence and mail-enable the **same** user object;
[R9](../runbooks/05-accidental-mailbox-remediation.md#phase-r9--verify-the-whole-remediation)
checks the object ID is unchanged.

**Fix the mailbox. Keep the user.**

### F25 — Merge source purged before the merge

**Symptom:** rescued mail cannot be restored server-side; only the PST remains.

**Cause:** the soft-deleted mailbox was purged to free an address.

**Prevented by:** [05 R6](../runbooks/05-accidental-mailbox-remediation.md#phase-r6--re-stage-the-target-as-a-mail-enabled-user)
— the A/B fork, authorized explicitly. Prefer B (temporary address) when the
accidental mailbox holds real mail.

### F26 — Expecting a bulk "empty mailbox" command

**Symptom:** a plan built on a cmdlet that does not exist.

**Cause:** `Search-Mailbox -DeleteContent` is retired; `New-ComplianceSearchAction
-Purge` is limited to a small number of items per folder.

**Prevented by:** [runbook 04, opening section](../runbooks/04-mailbox-deactivation-and-clear.md#read-this-before-anything-else)
— clearing a mailbox in EXO means deleting it. Say so before it is in a schedule.

### F27 — `New-MailboxImportRequest` against Exchange Online

**Symptom:** cmdlet not recognised.

**Cause:** it is on-premises only.

**Prevented by:** [06 E3](../runbooks/06-mailbox-content-rescue-and-merge.md#phase-e3--pst-import-into-exchange-online)
— EXO import is the import service: AzCopy plus a mapping CSV in the portal.

### F28 — Restore request rejected

**Symptom:** `New-MailboxRestoreRequest` refuses to run.

**Cause:** source and target have different `LegacyExchangeDN` values.

**Prevented by:** [06 E2.2](../runbooks/06-mailbox-content-rescue-and-merge.md#e22--restore)
— `-AllowLegacyDNMismatch` is required whenever the identities differ.

### F29 — Wrong soft-deleted mailbox restored

**Symptom:** somebody else's mail appears in a live mailbox. **A data-protection
incident, not a mistake.**

**Cause:** multiple soft-deleted mailboxes share an address; selection was by
address.

**Prevented by:** [06 E2.1](../runbooks/06-mailbox-content-rescue-and-merge.md#e21--locate-the-source-by-guid)
— select by `ExchangeGuid` and `WhenSoftDeleted`, never by address alone.

### F30 — Rescue PST deleted too early

**Symptom:** a content gap surfaces weeks later; the export is gone.

**Prevented by:** [06 E5](../runbooks/06-mailbox-content-rescue-and-merge.md#phase-e5--close-the-rescue)
— retain until project close and client confirmation. The storage costs pounds.

---

## Discovery and process

### F31 — Staleness judged on interactive sign-in alone

**Symptom:** live shared mailboxes, service accounts and mobile-only users
classified as dormant.

**Prevented by:** [D4](../discovery/00-discovery-checklist.md#d4--sign-in-activity-the-staleness-evidence),
[K3 Signal 3](../discovery/know-your-objects.md#signal-3--sign-in-activity-both-columns)
— read **both** columns.

### F32 — `signInActivity` null for everyone, read as dormancy

**Symptom:** every user appears never to have signed in.

**Cause:** missing `AuditLog.Read.All`, or no Entra ID P1/P2.

**Prevented by:** [D4](../discovery/00-discovery-checklist.md#d4--sign-in-activity-the-staleness-evidence)
— the script stops and says so rather than returning a plausible, wrong answer.

> This is worse than having no data, because it looks like data.

### F33 — Acting on a stale directory read

**Symptom:** changes appear not to apply, or apply twice.

**Prevented by:** [D2](../discovery/00-discovery-checklist.md#d2--directory-sync-status)
(sync age threshold), [03 I2.4](../runbooks/03-identity-upn-cutover.md#i24--force-a-sync-and-wait)
(wait for `SyncCycleInProgress: False`).

### F34 — Command run against the wrong tenant

**Symptom:** a correct command, correct output, wrong directory.

**Prevented by:** [C2](connecting.md#c2--the-two-tenant-problem) — `-Prefix Src` /
`-Prefix Tgt` on every EXO session; `(Get-MgContext).TenantId` before every Graph
write.

### F35 — Source decommissioned on cutover day

**Symptom:** a verification gap surfaces on day three with no route back to
evidence.

**Prevented by:** [01 X5](../runbooks/01-cross-tenant-mailbox-migration.md#phase-x5--source-decommission),
[V7.2](../templates/post-migration-verification.md#v7--source-side) — source stays
until verification passes and the client has had working days to report problems.

**The saving is days of licensing. The risk is unrecoverable data.**

### F36 — Verification sampled rather than completed

**Symptom:** a mailbox with missing content is discovered by its user.

**Prevented by:** [post-migration verification](../templates/post-migration-verification.md)
— one sheet per mailbox; the wave roll-up fails if sheets < mailboxes.

**It is always the unsampled one.**

### F37 — No transcript, no reconstruction

**Symptom:** after an incident, nobody can say what was run or when.

**Prevented by:** [C7](connecting.md#c7--transcript-every-session-that-writes) —
transcript every session that writes; attach it to the change record.

---

### F38 — A STOP condition that silently did not fire

| | |
|---|---|
| **What happens** | A collection built with a bare `foreach` yields a **scalar** when it produces one item, and in Windows PowerShell 5.1 `.Count` on a single `PSCustomObject` returns empty, not 1. The count in a warning then prints blank. |
| **Symptom** | With exactly **one** mailbox missing its routing address, the gate printed `STOP (hybrid):  mailbox(es) are missing the routing address.` — blank count, reading like a formatting glitch rather than a gate. The CSV was correct throughout. |
| **Why it is easy** | Invisible on any data set with two or more results, so it survives every hand-run against a populated tenant. The failing case is the small one — and "one mailbox is wrong" is the most common finding there is. |
| **Prevented by** | `@()` around any collection before `.Count`; `$rows = @(foreach (...) { ... })` at the point of assignment. Section 8 of [Invoke-DiscoveryTests.ps1](../tests/Invoke-DiscoveryTests.ps1) asserts it against a single-mailbox fixture. |
| **Principle** | A gate is only real if it fires. Test the gates, not just the happy path — and test them with **one** result, not ten. |
| **Tell** | A warning whose number is missing, and nobody stops to ask why. |

### F39 — A licensed user with no mailbox, mistaken for provisioning latency

| | |
|---|---|
| **Symptom** | A user holds a paid, active licence. The admin centre shows them as licensed. `Get-Mailbox` finds nothing, and keeps finding nothing. |
| **Cause** | An **apps-only SKU** — `Microsoft 365 Apps for business` / `for enterprise` — carries the Office desktop applications and OneDrive and **no Exchange Online**. Business Basic, Standard and Premium all include mail; Apps-for-business does not, and they sit adjacent on the same price list. |
| **Why it is easy** | It looks exactly like [L6](licensing.md#l6--provisioning-latency-is-not-failure) provisioning latency, and the documented response to latency is to wait. So people wait, then re-assign the licence, which is how accidental objects get made. At tenant level it can mean no Exchange Online organisation exists at all — and therefore no `*.mail.onmicrosoft.com` routing domain for `-TargetDeliveryDomain`. |
| **Prevented by** | [L8](licensing.md#l8--licensed-does-not-mean-has-a-mailbox) — read the SKU and `Get-AcceptedDomain` before treating an absent mailbox as latency. Surfaces in discovery at [D1](../discovery/00-discovery-checklist.md#d1--recipient-inventory-both-sides) as a mailbox count materially below the user count. |
| **Principle** | Evidence over recall, applied to licensing: a licence count is not an entitlement. Read which SKU, not how many. |
| **Tell** | "They're licensed, it just hasn't provisioned yet" — said more than once about the same user. |

## From later engagements (2026)

### F40 — Swapped `ExchangeGuid`: the right mailbox into the wrong person's account

| | |
|---|---|
| **Symptom** | Batch validation complains about a **missing X500**. Nothing mentions the GUID. |
| **Cause** | Two staged MEUs hold each other's `ExchangeGuid`. |
| **Why it is dangerous** | The house habit — *add whatever X500 the error names* — makes validation pass, and the batch then delivers each mailbox into the other person's account. **The failure mode is a successful migration.** Nothing alerts; the users find it. |
| **Prevented by** | [D1b](../discovery/00-discovery-checklist.md#d1b--staged-meu-audit-the-step-no-validator-does-for-you) and [Compare-StagedIdentity.ps1](../discovery/scripts/Compare-StagedIdentity.ps1) — join per person, compare GUIDs, flag `GUID-FOREIGN` against the source who actually owns it |
| **Principle** | Never resolve a validation error by adding the value it names until the GUID is proven to be the right person's. |
| **Tell** | "Validation just wants one more X500." |

### F41 — A batch row that does not resolve in the target

**Symptom:** rows fail at batch creation. The error may name something unrelated
to the real cause — one reported instance complained about `RecipientTypeDetails`
when the target objects were in fact MailUsers.

**Cause:** the batch is created in the target tenant and must resolve every row
there. A row fails if the address does not match a staged MailUser — which can
come from a wrong address form, a mis-staged MEU, or **malformed batch input**
(a hand-edited file, or a generator emitting bad CSV/XML).

**Prevented by:** [01 X3.2](../runbooks/01-cross-tenant-mailbox-migration.md#x32--pre-flight-every-row)
— resolve every row in the target **before** creating the batch. That test holds
regardless of which of the three causes applies.

> **Deliberately not stated as an address-form rule.** Source-domain addresses may
> resolve in the target too, because [X2.3](../runbooks/01-cross-tenant-mailbox-migration.md#x23--stamp-the-migration-attributes)
> stamps source proxies onto the target MEU — so behaviour depends on staging. The
> entry describes the verifiable failure (a row that will not resolve) rather than
> a remembered cause. See [F51](#f51--a-remembered-error-attributed-to-the-wrong-cause).
>
> **Open:** if you hit this, capture the verbatim error, the staging state, and
> which cmdlet produced it. `Get-MigrationUser -BatchId <x> | Get-MigrationUserStatistics | Format-List ErrorSummary`.

### F42 — Hidden X500 addresses beyond `LegacyExchangeDN`

**Symptom:** move fails for a subset of users; the rest are fine.

**Cause:** mailboxes carrying historic `X500:` entries from a long-retired
organisation. Stamping only `LegacyExchangeDN` misses them.

**Prevented by:** [D1b](../discovery/00-discovery-checklist.md#d1b--staged-meu-audit-the-step-no-validator-does-for-you) — `X500-MISSING` compares the **whole set**, not just the legacy DN. Extends [F8](#f8--x500-not-stamped).

### F43 — Stale `RemoteRoutingAddress` after a prior migration

**Symptom:** "some users don't get mail", days or weeks after everyone declared
the migration done.

**Cause:** the on-prem `RemoteMailbox` still points at a previous tenant or a
stale alias. On-prem transport hands the message to the internet send connector
instead of the hybrid one, and a third-party gateway rejects it as a non-customer.

**Prevented by:** [D3a](../discovery/00-discovery-checklist.md#d3a--remoteroutingaddress-audit-already-migrated-users) — audit `RemoteRoutingAddress` against the target domain **and** against the object's own proxies, to catch alias drift.

### F44 — Mail-enabled public folder owning an address the design gave to the cloud

**Symptom:** a new shared mailbox sits empty; mail nobody is watching keeps
arriving somewhere else.

**Cause:** the on-prem mail-enabled PF retains the address in AD, so inbound mail
keeps landing there while the new cloud mailbox sits empty.

**Prevented by:** [D10a](../discovery/00-discovery-checklist.md#d10a--public-folders) — mail-disable the PF **before** the address moves.

### F45 — Licence dropped by a dynamic group keyed on a migration-changed attribute

**Symptom:** a migrated user loses their mailbox licence days later; Outlook stops.

**Cause:** converting to `RemoteMailbox` changed `msExchRecipientTypeDetails`; the
user fell out of a dynamic licensing group at the next delta.

**Prevented by:** [D2c](../discovery/00-discovery-checklist.md#d2c--licensing-keyed-on-synced-attributes) and [D6](../discovery/00-discovery-checklist.md#d6--licensing-readiness). Extends [F22](#f22--group-based-licence-would-not-release) — same mechanism, opposite direction.

### F46 — Multi-primary SMTP objects

**Symptom:** `Set-Mailbox` refuses to edit the object; the error is unhelpful.

**Cause:** more than one uppercase `SMTP:` entry — an invalid object. Needs
`Set-ADUser -Replace` on-prem.

**Prevented by:** [D3](../discovery/00-discovery-checklist.md#d3--upn-and-proxy-address-inventory) — `PrimarySmtpCount` in the UPN inventory.

### F47 — EMS window silently shadowed by Exchange Online

**Symptom:** on-prem commands return cloud results, or vice versa. Everything
looks plausible.

**Cause:** `Connect-ExchangeOnline` without a prefix in an EMS window. EXO cmdlets
shadow the on-prem ones of the same name.

**Prevented by:** [D-1](../discovery/00-discovery-checklist.md#d-1--session-identity-do-this-in-every-window-every-time) — connect with `-Prefix Cloud` so shadowing cannot occur. Extends [F34](#f34--command-run-against-the-wrong-tenant).

### F48 — ActiveSync quarantine with nobody notified

**Symptom:** a ticket per phone after cutover; techs check `ActiveSyncEnabled` on
the mailbox and miss the device state entirely.

**Cause:** target `DefaultAccessLevel` is `Quarantine` and `AdminMailRecipients`
is empty, so no approval request reaches anyone.

**Prevented by:** [D7](../discovery/00-discovery-checklist.md#d7--permissions-delegation-and-client-footprint), *Mobile devices and Outlook clients*.

### F49 — Scope group silently excluding part of the wave

**Symptom:** users in the CSV never appear in the batch, with no error.

**Cause:** the source org relationship's `MailboxMovePublishedScopes` group held
one domain's mailboxes and none of another's.

**Prevented by:** [01 X1.3](../runbooks/01-cross-tenant-mailbox-migration.md#x13--source-tenant-scope-group) and the D1b checklist. Same mechanism as [F10](#f10--mailbox-silently-skipped-by-the-batch), found independently — which is why it is listed rather than merged.

### F50 — Graph PowerShell disabled as tenant hardening

**Symptom:** `Connect-MgGraph` fails with an app-disabled error; discovery scripts
cannot run at all.

**Cause:** the *Microsoft Graph Command Line Tools* application is deliberately
disabled in the tenant.

**Prevented by:** [D-1](../discovery/00-discovery-checklist.md#d-1--session-identity-do-this-in-every-window-every-time) — establish it on day one. D4 and D6 then run from the admin centre, and the deviation is recorded in the D11 sign-off rather than discovered on cutover night.

### F51 — A remembered error attributed to the wrong cause

| | |
|---|---|
| **What happens** | An error is recalled from a past engagement, a cause is attached to it from memory, and the pair gets written into a runbook as a gate. The error was real. The attribution was never verified. |
| **Why it is easy** | The recollection is vivid *because* the incident was painful, and the confidence that comes with it is about the pain, not the diagnosis. A plausible cause attached after the fact is indistinguishable from an observed one once it is written down. |
| **Why it is dangerous here** | This playbook is largely built from field memory. A misattributed cause does not just fail to help — it becomes a **STOP condition pointing the wrong way**, which is worse than no gate at all, because it stops the right action and permits the wrong one. One such gate was written into [01 X3.1](../runbooks/01-cross-tenant-mailbox-migration.md#x31--build-the-batch-csv-from-evidence) and inverted twice before the attribution was questioned. |
| **Prevented by** | Writing the **test**, not the cause. Where the mechanism is not proven, the runbook states the condition that must hold and the read that proves it — see F41 for how that reads in practice. A failure mode with no verbatim evidence is recorded as **open**, not as a gate. |
| **Principle** | Evidence over recall applies to the playbook's own authors. "I remember this error" is recall. The error text, the command that produced it, and the state it ran against are evidence. |
| **Tell** | "I remember what that error was" — followed by a cause, with no transcript. |

> When this happens, the fix is not to flip the gate. It is to replace the
> assertion with a verification and mark the cause open until someone captures it.

---

### F52 — Reading the side of a hybrid the mailboxes are not on

| | |
|---|---|
| **What happens** | Per-mailbox discovery steps are run against Exchange Online on a hybrid engagement before any mailbox has moved. Size, item count, folder counts, permissions, delegation and mobile devices all come back near-empty. Nothing errors. The steps are recorded as done. |
| **Evidence** | A hybrid run of several dozen on-prem mailboxes: `Get-Mailbox` in the cloud returned **2** objects, one of them Exchange's own Discovery mailbox. The UPN step printed *"Mailboxes where UPN and primary SMTP differ: 0 of 2"* in green. `sendas-permissions.csv`, `sendonbehalf.csv`, `calendar-permissions.csv` and `mobile-devices.csv` were written **0 bytes**. Five steps were signed off from that output. |
| **Why it is easy** | The cloud session is the one already open, it is where the migration is going, and every cmdlet runs without complaint. The result is not an error — it is a small number, and a small number of problems looks like success. The same commands are correct for cross-tenant, so a session table written for cross-tenant reads as if it applies. |
| **Why it is dangerous here** | It defeats principle 1 directly: the step cites a command, the command runs, and the output drives the decision — but the output describes two system objects. Delegation is the most common post-move complaint, and an empty permissions CSV from the wrong side reads identically to a clean one. |
| **Prevented by** | [reference/module-setup.md](module-setup.md), *Which steps need which session* — now split by migration type, with the per-mailbox reads assigned to on-prem EMS for hybrid. `Get-UpnInventory.ps1` warns when a session holds many mail users and almost no mailboxes. |
| **Tell** | A denominator far smaller than D1's recipient count. "0 of 2" when the inventory counted well over a hundred recipients. |

> Before a hybrid move the mailboxes are on-prem; in the cloud the same people
> are `MailUser` objects. Address checks are valid against a mail user, because
> it carries the synced proxy addresses. Per-mailbox *statistics* are not.

---

### F53 — An object class read as a count

| | |
|---|---|
| **What happens** | A recipient inventory is summarised as totals per side — "N user mailboxes on-prem, M in the cloud" — without recording what kind of object each total counts. The two numbers get compared as if they were the same thing. |
| **Evidence** | From one hybrid inventory: the cloud "user mailboxes" were **all `MailUser` objects** bar one real mailbox — the normal pre-migration state, read as if the migration had already happened. The cloud "public folders" were **`GroupMailbox`** objects, M365 Groups, which were then absent from scope entirely. "1 shared mailbox in the cloud" was the single cloud `UserMailbox`; there were no shared mailboxes. Three misreads from one hand-typed summary. |
| **Why it is easy** | `RecipientTypeDetails` is in the CSV, so the data is right there; the summary is written by eye at the end of a long session, and "user mailbox" is how an engineer thinks about a person regardless of the object representing them. The totals are also roughly plausible, which removes the prompt to look again. |
| **Why it is dangerous here** | A count without a class cannot show a gap. A dozen-odd M365 Groups were real migration scope that no later step picked up, because they had been filed as public folders. And a hybrid that looks already-migrated invites planning for a state that does not exist. |
| **Prevented by** | D1 reporting a reconciliation **by object class** — on-prem type against cloud type, with the unmatched objects named — instead of per-side totals. Queued as REV-1 in [ROADMAP.md](../ROADMAP.md). |
| **Tell** | A summary that says "mailboxes" on both sides of a hybrid. Before the move, only one side has any. |

---

### F54 — Non-universal distribution groups on-prem

| | |
|---|---|
| **What happens** | On-prem distribution groups of type `MailNonUniversalGroup` — global or domain-local groups from a pre-2007 Exchange estate — sync to the cloud but cannot be managed from Exchange Online. They surface late, as "why can't I edit this group's members". |
| **Evidence** | A hybrid inventory's hand-typed summary counted only the `MailUniversalDistributionGroup` objects. The CSV also held **a handful of `MailNonUniversalGroup`** — roughly one group in seven — dropped because they were not the type being counted. The cloud side held a different total again, so the discrepancy did not stand out. |
| **Why it is easy** | They are mail-enabled, they appear in the GAL, they deliver mail, and they look like any other distribution group in the EAC. Only the type tells you, and only if something is grouping by it. |
| **Prevented by** | D1c grouping by `RecipientTypeDetails` and naming the non-universal ones explicitly. They need `Set-Group -Universal` on-prem, before the move, and that is a write with its own sequencing. |
| **Tell** | A group count that does not match between the inventory summary and the CSV. |

---

### F55 — The routing domain confused with the primary domain

| | |
|---|---|
| **What happens** | A "target delivery domain" field is filled in with the organisation's primary SMTP domain instead of its `<tenant>.mail.onmicrosoft.com` routing domain. Every check keyed on that value then passes, because every recipient already carries the primary domain. The gate reports `PASSED` and proves nothing. |
| **Evidence** | A hybrid run entered the primary domain in the target-delivery-domain field. The routing-address gate — the check that exists to stop a move that will complete and then stop receiving mail (F13) — reported **1** object missing, and that object was the Discovery mailbox. Re-run against the routing domain, **more than one in five** synced mail users had no routing proxy at all. |
| **Why it is easy** | The field help said to read it from `Get-AcceptedDomain` and not to guess. That was followed. `Get-AcceptedDomain` returns three domains and does not say which one is the routing domain — the primary domain is the one an engineer recognises, and it is `Authoritative`, which reads like the right answer. |
| **Why it is dangerous here** | It is a vacuous pass: output shaped exactly like a real one. Combined with F52 it produced a green line over a population of blocked mailboxes. Both defects had to be fixed before the gate meant anything. |
| **Prevented by** | `Get-UpnInventory.ps1` warns when `-TargetDeliveryDomain` does not end in `.mail.onmicrosoft.com`, and gives the filter that reads the right one. D3 and the S0 field now say "the one ending in `.mail.onmicrosoft.com`, not your primary domain". Regression-tested in `tests/Invoke-DiscoveryTests.ps1` section 2b, including the vacuous pass itself. |
| **Tell** | A routing-address check that passes on 100% of objects first time. Email address policies are rarely that tidy. |

> Both hybrid and cross-tenant moves route on the **target tenant's** routing
> domain. Read it, do not recognise it:
> `Get-AcceptedDomain | Where-Object { $_.DomainName -like '*.mail.onmicrosoft.com' }`

---

## From hybrid production waves (2026)

Recorded from the first production waves of a hybrid engagement: a hybrid org
of around a hundred mailboxes across several mail domains, behind an encryption
gateway. Each entry says whether its cause was **observed** or is **open**.

### F56 — Skipped items park the completion

| | |
|---|---|
| **What happens** | `Complete-MigrationBatch` returns normally. Some users finish; others stay `Synced`, and the batch reads `NeedsApproval`. |
| **Cause (observed)** | Users with `SkippedItemCount` above 0 need per-user approval, and a batch-level complete doesn't release them. A final sync can surface new skipped items and park a user again. |
| **Evidence** | The skipped kinds were all permissions for principals that no longer resolve: `CorruptFolderACL`, `CorruptMailboxSecurityDescriptor`, `CorruptUserSecurityDescriptor`. On every mailbox checked, the `CorruptMailboxSecurityDescriptor` count equalled the count of raw-SID Full Access entries on-prem. |
| **Why it is easy** | The monitoring gate passed on "all `Synced`, `FailedCount: 0`". Skipped items are neither failures nor bad items, so nothing stopped the complete. |
| **Prevented by** | [02 H4.3](../runbooks/02-hybrid-mailbox-move.md#h43--monitor): read the skipped kinds and prove the orphans. [02 H4.4](../runbooks/02-hybrid-mailbox-move.md#h44--complete): approve per user, **then** complete. |
| **Principle** | Read what was skipped before agreeing to skip it. |
| **Tell** | A batch at `NeedsApproval` after someone said "complete". |

### F57 — The migration-user view lags the move at completion

| | |
|---|---|
| **What happens** | Minutes after the complete, users show `Synced` and the batch `Completing`. Someone re-issues the complete, or re-approves, or starts troubleshooting a user who's about to finish. |
| **Cause (observed)** | `Get-MigrationUser` and the move request update on different schedules. In the same minute, users shown `Synced` had move statuses of `Completed`, `Cleanup` (99%) and `IncrementalSync` (95%). On a later wave the batch stayed `Completing` for a quarter of an hour; the last user, the largest mailbox, sat at `ContentVerificationFinalSync`. |
| **Why it is easy** | The batch view is the one on screen, and "still `Synced`" looks like "didn't work". |
| **Prevented by** | [02 H4.4](../runbooks/02-hybrid-mailbox-move.md#h44--complete): read `Get-MoveRequestStatistics` before intervening. Act only on a suspended or failed state, or no progress for 15–20 minutes. |
| **Tell** | A second complete issued two minutes after the first. |

### F58 — A completed move request blocks the next move

| | |
|---|---|
| **What happens** | A new move for a user fails before it starts. |
| **Evidence (verbatim)** | `Mailbox '<guid>' has a completed move request associated with it. Before you create a new move request for the mailbox, run the Remove-MoveRequest cmdlet to clear the completed move request.` |
| **Cause (observed)** | The user had moved before (a pilot, or an offboarding back on-prem) and still carried the finished request. Observed on `New-MoveRequest`; not yet seen on `New-MigrationBatch`. |
| **Why it is easy** | The earlier move is history to the people involved, but not to the mailbox. |
| **Prevented by** | [02 H4.1](../runbooks/02-hybrid-mailbox-move.md#h41--batch-csv): list existing requests for wave members, and clear completed ones with `Remove-MoveRequest`, which removes the record only. |
| **Tell** | A pilot or rollback earlier in the project. |

### F59 — A proxy on a domain the tenant does not accept

| | |
|---|---|
| **What happens** | A user fails during initial sync. |
| **Evidence (verbatim)** | `You can't use the domain <internal domain> because it's not an accepted domain for your organization.` |
| **What was observed** | Nearly every mailbox carried a proxy on an internal, non-routable domain stamped by address policy. Only a few failed, and **every one that failed had previously been through dual-mailbox remediation**. Users without that history completed in every wave. Removing the address while `EmailAddressPolicyEnabled` was `True` appeared to work, and then the policy stamped it back within minutes. Taking the mailbox off policy, removing the address, confirming it stayed gone, delta-syncing and restarting the user worked, and held through completion. |
| **Cause** | **Open.** Inferred, not verified: a remediated user's cloud object is handled differently from a normally synced one. Closes when someone compares a failing remediated user's cloud object with a passing one, attribute by attribute. Until then this is a test, not a rule ([F51](#f51--a-remembered-error-attributed-to-the-wrong-cause)). |
| **Why it is easy** | Most users with the proxy are fine, so it looks harmless. And the first fix, removing the address, looks like it worked. |
| **Prevented by** | [02 H2.5](../runbooks/02-hybrid-mailbox-move.md#h25--proxies-on-domains-the-tenant-doesnt-accept): list carriers and cross-reference remediation history. [02 H4.3](../runbooks/02-hybrid-mailbox-move.md#a-user-fails-with-not-an-accepted-domain): the per-mailbox fix, policy first. Discovery [D3](../discovery/00-discovery-checklist.md#d3--upn-and-proxy-address-inventory) flags it early. Related: [F13](#f13--routing-address-missing). |
| **Tell** | A failing user who appears in [runbook 05](../runbooks/05-accidental-mailbox-remediation.md)'s history. |

### F60 — A wave list that arrives as display names

| | |
|---|---|
| **What happens** | A list of names becomes a CSV by hand. Some names don't match, and are either dropped or guessed. |
| **Cause (observed)** | Roughly one name in twelve didn't match the directory exactly: professional suffixes, nicknames, middle initials. Different divisions used different primary domains, so typed addresses were often wrong. |
| **Why it is easy** | Most names resolve, so the ones that don't look like typos to be fixed by eye. |
| **Prevented by** | [02 H2.0](../runbooks/02-hybrid-mailbox-move.md#h20--build-the-wave-file-from-the-directory-not-from-a-list-of-names): resolve every name against the directory, print `NOT FOUND` and `AMBIGUOUS` rows instead of dropping them, and require exactly one `MailUser` per row. |
| **Tell** | A wave CSV with fewer rows than the list it came from. |

### F61 — A rollback verified by plan, not by object

| | |
|---|---|
| **What happens** | A pilot is rolled back on-prem. One user is handled by a condition ("if the move completed, offboard; otherwise remove the request") that nobody reads. The user stays a cloud mailbox. |
| **Cause (observed)** | That user's move was the one lagging during the pilot, so everyone carried "probably still on-prem" forward. |
| **Why it is dangerous here** | Weeks later the user has client and phone problems nobody can explain, and the project can't answer "has this user been migrated?". |
| **Prevented by** | [02 H5.5](../runbooks/02-hybrid-mailbox-move.md#h55--where-every-user-actually-is): after any rollback or partial wave, read each user's real location on both sides. Same principle as [F3](#f3--split-brain-misidentification). |
| **Tell** | A rollback list with "if" beside a name. |

---

## Adding to this catalog

When a project hits a failure that is not here, add it before the project closes —
not at the next one. An entry needs all six:

| Field | Requirement |
|---|---|
| **Symptom** | What the engineer actually sees, in their words |
| **Cause** | The mechanism, not the blame |
| **Evidence** | What makes the cause more than a recollection — verbatim error text, the command that produced it, the state it ran against. See [F51](#f51--a-remembered-error-attributed-to-the-wrong-cause). |
| **Why it is easy** | What makes the wrong path look right — this is the most useful field |
| **Prevented by** | A link to a **specific** runbook step. If none exists, write it. |
| **Tell** | The phrase said out loud just before it happens |

**A failure with no preventing step is not catalogued — it is only recorded.** If
the preventing step does not exist yet, the catalog entry is incomplete until you
have added it to a runbook.

### When the cause is not proven

Write the **test**, not the cause.

A failure you have seen but cannot explain is still worth recording. Describe the
condition that must hold, give the read that proves it, and mark the cause
**Open** with what evidence would close it. That is an honest entry and it still
protects the next engineer.

What it must **not** become is a STOP condition asserting an unverified mechanism.
A gate pointing the wrong way is worse than no gate: it stops the right action and
permits the wrong one. [F41](#f41--a-batch-row-that-does-not-resolve-in-the-target)
is the worked example — the failure is real, the address-form explanation was
never verified, so the entry describes the resolution test and leaves the cause
open.
