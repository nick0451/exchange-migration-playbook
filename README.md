# Exchange Migration Playbook

A field checklist and runbook set for Exchange mailbox migrations:

- **Cross-tenant**: one Microsoft 365 tenant to another
- **Hybrid**: on-prem Exchange to Exchange Online

It covers the mailbox mechanics that are true on every engagement: discovery,
identity and UPN handling, licensing, the moves, verification and clean-up.
Mail routing (MX, SPF, DKIM, DMARC, connectors, transport rules) is
**out of scope by design**. It is decided at contract stage and documented per client.

**Who it's for:** anyone from a junior sysadmin to a systems engineer. If you
know PowerShell basics, you can follow any page here top to bottom without
having been in the design meeting.

**Status:** published checklist-first. Discovery has been run on a live hybrid
engagement, and runbook 02's move and verify phases have been run across live
production waves. The other runbooks are written but not yet field-verified.
[ROADMAP.md](ROADMAP.md) shows the maturity of each piece and what's next.

---

## Start here

### 1. Set up your workstation (once)

- [reference/module-setup.md](reference/module-setup.md): install the Exchange Online and Graph modules, and check which session runs which step
- [reference/connecting.md](reference/connecting.md): connect, prefix sessions and confirm you're in the tenant you think you're in

### 2. Run discovery, every engagement, before anything else

Use the **[interactive checklist](discovery/00-discovery-checklist.html)**. It's
one HTML file: open it in a browser, fill in the setup fields, and it builds
every command for you. Notes stay in your browser and export to Markdown.
The [Markdown version](discovery/00-discovery-checklist.md) has the same steps
and the reasoning behind each one.

Each step is tagged with the migration type it applies to. Skip the ones that
don't match yours.

> Every failure this playbook exists to prevent was visible in discovery output
> that nobody ran, or that ran against the wrong side.

### 3. Follow the path for your migration type

| | Cross-tenant | Hybrid |
|---|---|---|
| Triage odd objects | [know-your-objects](discovery/know-your-objects.md) | [know-your-objects](discovery/know-your-objects.md) |
| Move mailboxes | [01 Cross-tenant move](runbooks/01-cross-tenant-mailbox-migration.md) | [02 Hybrid move](runbooks/02-hybrid-mailbox-move.md) |
| Change sign-in names | [03 Identity / UPN cutover](runbooks/03-identity-upn-cutover.md) | [03 Identity / UPN cutover](runbooks/03-identity-upn-cutover.md) |
| Verify each mailbox | [Post-migration verification](templates/post-migration-verification.md) | [Post-migration verification](templates/post-migration-verification.md) |
| Decommission source | [04 Deactivation & clear](runbooks/04-mailbox-deactivation-and-clear.md) | [04 Deactivation & clear](runbooks/04-mailbox-deactivation-and-clear.md) |

**When something goes wrong,** start with **[reference/escalation.md](reference/escalation.md)**:
when to stop, what to capture, who to call, and which steps never run without
a second person.

| Situation | Runbook |
|---|---|
| A user has two mailboxes, or mail went to the wrong one | [05 Accidental-mailbox remediation](runbooks/05-accidental-mailbox-remediation.md) |
| Content needs rescuing from a mailbox before it's removed | [06 Content rescue & merge](runbooks/06-mailbox-content-rescue-and-merge.md) |

Before any tenant-level or destructive change, complete
[templates/change-authorization.md](templates/change-authorization.md).

---

## Rules that apply on every page

1. **Read before you act.** Every decision cites the command whose output drives it.
2. **Stop-points are not suggestions.** If a STOP condition fires, the runbook's
   assumptions are false. Escalate per [escalation.md](reference/escalation.md); don't improvise.
3. **Nothing is done until it's read back.** Every create, convert or move ends
   with a read of the result.
4. **Nothing destructive without a backup you've opened.** "The job said done"
   is not verification.

### Markers

| Marker | Meaning |
|---|---|
| `[READ]` | Read-only. Safe to run any time |
| `[WRITE]` | Changes state. Dry-run with `-WhatIf` first where the cmdlet supports it |
| `[WRITE — NO -WhatIf]` | Changes state, and the cmdlet has no dry-run. Re-read the target before running |
| `[DESTRUCTIVE]` | Irreversible, or recoverable only within a fixed window. Needs a verified backup and change authorization |
| `[TWO-PERSON]` | Don't run alone. A second person checks the target and command before Enter, and initials the change authorization. See [escalation.md](reference/escalation.md#steps-that-need-a-second-person) |
| **STOP** | Gate. If the condition isn't met, don't continue |
| *Prevents:* | The real failure this step exists to prevent |
| `Cross-tenant` / `Hybrid` / `Both` | Which migration type a discovery step applies to |

Every command block gives: what it does → the command → what a pass looks like → when to stop.

---

## Reference

- [reference/escalation.md](reference/escalation.md): when to stop, who to call, opening a Microsoft case
- [reference/licensing.md](reference/licensing.md): every licensing prerequisite in one place. Licensing blocks migrations in non-obvious ways
- [reference/failure-catalog.md](reference/failure-catalog.md): known failure modes, each mapped to the step that prevents it

## Testing

- [tests/](tests/): runs the discovery scripts against stub cmdlets and checks
  that the STOP conditions fire. No tenant or credentials needed:
  `.\tests\Invoke-DiscoveryTests.ps1`
- [tests/tenant-setup.md](tests/tenant-setup.md): what to provision for a live read-only pass
- [lab/](lab/): build an on-prem Exchange + Exchange Online hybrid lab on
  Proxmox, and connect to all of it with one command

**Written against:** ExchangeOnlineManagement v3.x, Microsoft.Graph v2.x,
Exchange Server 2016/2019 hybrid. Cross-tenant migration parameters have
changed between preview and GA. Where a step says *verify against current
Microsoft documentation*, do that rather than trusting this file.

---

## Contributing

Field reports are the most valuable contribution: a step that was unclear,
ran on the wrong side, or passed when it should have stopped.

**Anonymity is non-negotiable.** Describe environments by shape ("a hybrid org
of several dozen mailboxes behind an encryption gateway"), never by name. No
client, employer, person, tenant or domain. Sample data uses `contoso.com` /
`example.com` only. No exact counts that someone could recognise.

Before your first commit:

```powershell
# [WRITE - local git config only] Enables the pre-commit anonymity gate
.\tools\Install-Hooks.ps1
```

The hook runs [tools/Test-Anonymity.ps1](tools/Test-Anonymity.ps1) and blocks
the commit unless it passes. The gate reads your **own** private denylist of
client terms from `$HOME\.exchange-playbook\anonymity-denylist.txt`. Create it
with the names and domains of every client whose data has touched your machine.
It never enters the repo.

---

## Licence and disclaimer

[MIT](LICENSE). This playbook is provided as is. Every command here runs
against production mail systems. Read each step's STOP conditions, run the
dry-run first where one exists, and check anything marked *verify against
current Microsoft documentation* before you rely on it. You are responsible for
what you run in your environment.
