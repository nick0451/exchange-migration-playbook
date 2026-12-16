# CLAUDE.md — Exchange Migration Playbook

## What this repo is
A field playbook for Exchange mailbox migrations: cross-tenant (tenant-to-tenant)
and hybrid (on-prem Exchange → Exchange Online). Scope is deliberately limited to
the **Exchange/mailbox mechanics** that hold true regardless of client — the moves,
the identity/UPN handling, the licensing, the verification.

### Mail path — out of scope
Mail routing is **not** covered here: MX, SPF, DMARC, DKIM, connectors,
transport rules and gateway posture are captured at contract stage, before a
migration is designed, and live in per-client documentation.

That applies to both the configuration and its capture. If a runbook step starts
reaching into routing, it is in the wrong document.

## Audience
Projects engineers, entry-level sysadmin through systems engineer. Every
runbook must be executable by a junior admin who was not present at design time,
while still being correct enough that a senior engineer trusts it. Assume the
reader knows PowerShell basics but not this specific migration's context.

## Origin
Built from real cross-tenant and hybrid migrations delivered during 2026, in which
the mailbox moves themselves succeeded while the surrounding work (verification,
provisioning, identity, communications) repeatedly failed, and remediation took
days it shouldn't have. This playbook exists to make those specific failures
structurally impossible next time.

## Anonymity — non-negotiable
**No client, employer, individual, tenant or domain is named anywhere in this
repository.** Lessons are recorded by the *shape* of the engagement — "a
three-domain consolidation", "a hybrid org behind an encryption gateway" — never
by who it was. Sample data uses `contoso.com` / `example.com`. Paths use
`$HOME` or `$env:LOCALAPPDATA`, never a real user profile.

This applies to every edit, including ones pasted in from field notes. Strip
first, then merge.

**The gate:** `tools/Test-Anonymity.ps1` must exit 0 before any commit or push.
It reads a private denylist of client terms from
`$HOME\.exchange-playbook\anonymity-denylist.txt`. That file never enters the
repo, because a denylist in a public repo names the client. Add terms to it
whenever evidence from a new engagement reaches this machine. The gate cannot
see engagement-specific *numbers* (exact mailbox or seat counts): write those
as proportions or shapes ("several dozen mailboxes", "one in five").

Engagement evidence lives **outside** this folder, never inside it.

## Non-negotiable operating principles (apply to every runbook generated)
1. **Evidence over recall.** Every decision-making step cites the command whose
   output drives it. Never "should be" — read it, then act.
2. **Read-only vs. writes, always labeled.** Every command marked. Write commands
   get a `-WhatIf` dry-run first where the cmdlet supports it; note explicitly
   when a cmdlet does NOT support `-WhatIf` (e.g. Set-User, most licensing).
3. **Stop-points, not just steps.** Each phase ends with a verification gate and
   an explicit "if this doesn't match, STOP" condition.
4. **Destructive steps carry three things:** what makes them irreversible, what
   backup must be verified to exist first, and the confirming read that proves
   the backup is real (opened/counted, not just "the job said done").
5. **Provisioning is not done until verified.** Every create/convert/move ends
   with a read-back of the resulting object against expected values.
6. **Confirm the target before any destructive action.** Identify live vs.
   accidental vs. stale objects by their own authoritative counts (item count,
   size, GUID), never by plan assumption.
7. **Sequence-sensitive operations state their order dependency.** Where step B
   silently no-ops if step A hasn't registered (license removal before mailbox
   clear; alias present before move completion), say so at both steps.

## Licensing (call out wherever a step depends on it)
Licensing blocks migrations in non-obvious ways. Every runbook flags the license
prerequisite for its operation. Known ones to encode:
- Cross-tenant mailbox migration requires specific SKUs / the cross-tenant
  migration license on target identities.
- A mailbox stays active while licensed — deactivation/soft-delete requires the
  license be removed AND registered first.
- eDiscovery export requires eDiscovery Manager role membership; Global Admin
  does NOT inherit it. Content/case export is portal-based (PowerShell -Export
  retired).
- Group-based licensing does not release at the user level — note the check.

## Tone & format for generated docs
- Sequential, imperative, plain. No prose walls. A junior admin follows it top
  to bottom without interpreting.
- Windows/Exchange work stays in PowerShell.
- Every command block: what it does → the command → what a passing result looks
  like → the stop condition if it doesn't.
- Annotate steps with the real failure they prevent, described as a mechanism —
  never as a named incident, engagement or colleague's mistake.

## What NOT to do
- Never generate a step that assumes a prior step succeeded without a check.
- Never present a destructive command without its verified-backup predecessor.
- Never soften a genuinely irreversible action's warning.
- Never encode client-specific routing/DNS/DMARC — that's out of scope by design.
