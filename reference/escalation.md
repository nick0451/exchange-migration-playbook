# When to stop, and who to call

**Read this before you run any runbook on your own.** It's for the admin doing
the work when nobody senior is available to check it.

Most migration damage isn't done by the first error. It's done by the third
thing someone tried to make the first error go away. This page tells you when
to stop trying, what to capture, and who to hand it to.

---

## The rule

**When a STOP condition fires, you are done for now.** A STOP means the
runbook's assumptions about this tenant are false, so the steps after it are
no longer safe. Don't look for a different command that gets past it. Escalate.

The same applies when:

- An error message doesn't match anything in the runbook's failure quick reference
- A read-back doesn't match the expected value and you can't say why
- You're not sure which tenant, session or object you're looking at
- You're about to run a step marked `[DESTRUCTIVE]` and you haven't got a second person (see below)

Stopping is never the wrong call. A paused migration costs a day; a wrong
destructive step can cost a mailbox.

---

## The first ten minutes after something goes wrong

1. **Stop running write commands.** Reads are fine; writes are not.
2. **Don't undo anything** unless the runbook gives you the exact undo step.
   An improvised undo is a second unverified change on top of the first.
3. **Capture the evidence now**, before sessions time out. Save it into the
   engagement's evidence folder:

   ```powershell
   # [READ] Which session and tenant you were in
   Get-ConnectionInformation | Format-List UserPrincipalName, TenantId, ConnectionUri, State
   ```
   ```powershell
   # [READ] The full text of the last error, not the red one-liner
   $Error[0] | Format-List * -Force
   ```

   Also record: the exact command you ran, the runbook and step ID, the
   object it ran against, and the time.
4. **Read the object back** and save what it looks like now. Use the read-back
   command from the step you were on.
5. **Tell the change owner** named on the
   [change authorization](../templates/change-authorization.md) that the change
   is paused, and why.

---

## What to do, by situation

| Situation | What you do | Who you call |
|---|---|---|
| A STOP fired in **discovery** | Nothing has changed, so nothing is urgent. Record it, mark the step **Needs attention** | Your escalation contact, next business day |
| A STOP fired **before** a runbook's first write | Don't start the change. Reschedule the window | Escalation contact and change owner |
| A STOP fired **after** writes but **before** the point of no return | Freeze. Capture evidence. Don't continue and don't improvise an undo | Escalation contact, same day |
| A move **completed** and mail isn't arriving for some users | Don't re-run the move or edit addresses by hand. Capture `Get-MoveRequestStatistics` and the user's proxy addresses | Escalation contact **now**. If no one answers within the hour, open a Microsoft case |
| Mail isn't flowing for **everyone** | Not a mailbox problem, and outside this playbook | Your mail-routing owner and Microsoft, **severity A**, immediately |
| You ran a destructive step against the **wrong object** | Stop. Don't try to recreate it. Soft-deleted mailboxes and users are often recoverable, **but only within the retention window** | Escalation contact **now**. The clock is running |
| You aren't sure which tenant you ran something in | Run `Get-ConnectionInformation` and `Get-AcceptedDomain`. Then treat it as the row above if anything was written | Escalation contact |

---

## Steps that need a second person

These steps can't be dry-run, or can't be undone. Don't run them alone. In
runbooks 04 and 05, each one is marked **`[TWO-PERSON]`** with the exact
checks the second person makes. The second person reads the target and the
command **before** you press Enter, and initials the
[change authorization](../templates/change-authorization.md#two-person-checks).

| Runbook step | Why it needs two people |
|---|---|
| [01 X3.5 — Complete](../runbooks/01-cross-tenant-mailbox-migration.md#x35--complete) | **Irreversible.** The source mailbox becomes a mail user; mail routes to the target from then on |
| [02 H4.4 — Complete](../runbooks/02-hybrid-mailbox-move.md#h44--complete) | **Irreversible.** The on-prem mailbox becomes a remote mailbox |
| [03 I1.2 — Change the UPN](../runbooks/03-identity-upn-cutover.md#i12--change-the-upn) | No dry-run. A wrong UPN locks the user out of every app that signs in with it |
| [04 C3.2 — Remove the licence](../runbooks/04-mailbox-deactivation-and-clear.md#c32--remove) | No dry-run. Starts the mailbox's path to deletion |
| [04 Phase C4 — Soft-delete](../runbooks/04-mailbox-deactivation-and-clear.md#phase-c4--soft-delete) | **Recoverable only within the retention window** |
| [04 Phase C5 — Purge](../runbooks/04-mailbox-deactivation-and-clear.md#phase-c5--purge-only-when-the-identity-must-be-reusable) | **No recovery, by anyone, including Microsoft** |
| [05 R5.1 — Remove the licence](../runbooks/05-accidental-mailbox-remediation.md#r51--remove-the-license) | No dry-run. Do it on the wrong one of two look-alike mailboxes, and you've cleared the real one |
| [05 R6.2 — Stamp the migration attributes](../runbooks/05-accidental-mailbox-remediation.md#r62--stamp-the-migration-attributes) | No dry-run. A GUID from the wrong person sends one mailbox into another person's account |
| [05 R6.3 — Re-license](../runbooks/05-accidental-mailbox-remediation.md#r63--re-license-and-watch-the-gate-again) | No dry-run. A group assignment can re-provision the mailbox you just cleared |
| [05 "proxy address already in use"](../runbooks/05-accidental-mailbox-remediation.md#if-this-fails-with-proxy-address-already-in-use) | Option A is **irreversible**. It needs written authorization, not just a second person |

Runbooks 04 and 05 as a whole should not be run alone by anyone new to them.

---

## Never do these to make an error go away

Each one looks like a fix and has caused real damage:

- **Add whatever value an error message names** (an X500, a proxy address, a
  GUID) without first proving it belongs to *this* person. Two staged users
  can hold each other's values. "Fixing" the error then delivers one person's
  mailbox into the other's account. See
  [D1b](../discovery/00-discovery-checklist.md#d1b--staged-meu-audit-the-step-no-validator-does-for-you).
- **Delete the user and recreate them.** It takes their OneDrive, Teams
  history and group memberships with it. Fix the mailbox; keep the user. See
  [runbook 05](../runbooks/05-accidental-mailbox-remediation.md).
- **Change a synced user's UPN or address in the cloud.** The next sync puts
  it back. The write belongs on-prem. See
  [runbook 03](../runbooks/03-identity-upn-cutover.md).
- **Purge a soft-deleted mailbox "to clean up".** A soft-deleted mailbox is a
  restore source; a purged one is gone.
- **Remove or reassign a licence to see if it helps.** Licence changes trigger
  mailbox state changes that take time to register and can't be dry-run.
- **Turn off directory sync, or the sync scheduler**, to stop something being
  overwritten. It stops everything else too.
- **Re-run a move or batch that failed** before you know why it failed.
- **Re-issue a complete, or re-approve**, because a user still shows `Synced`
  a few minutes later. Read `Get-MoveRequestStatistics` first. The batch view
  lags the move ([F57](failure-catalog.md#f57--the-migration-user-view-lags-the-move-at-completion)).
- **Commit with `--no-verify`** to get past the anonymity gate.

---

## Opening a Microsoft support case

**Exchange Online and Microsoft 365:** open the case from the Microsoft 365
admin centre, under **Help & support**. You'll need an account with an admin
role that can raise support requests. If your organisation buys support
through a Microsoft partner, raise it with the partner instead.

Choose severity honestly:

| Severity | Use it when |
|---|---|
| **A** | Mail is down, or there's data loss, for the business as a whole. You must be reachable 24×7 until it's resolved, or Microsoft downgrades it |
| **B** | A group of users is affected, or a migration window is blocked |
| **C** | One user, or a question |

**Put this in the case**, so the first reply isn't a request for it:

- Tenant ID and default domain (from `Get-ConnectionInformation` / `Get-AcceptedDomain`)
- The exact cmdlet, its parameters, and the full error text (`$Error[0] | Format-List * -Force`)
- For a move: `Get-MoveRequestStatistics -Identity <user> -IncludeReport | Format-List` output
- When it started, how many users are affected, and what has already been tried

**On-prem Exchange Server:** Exchange Server 2016 and 2019 reached end of
support in October 2025. If your on-prem servers are on those versions,
Microsoft may not take an on-prem case. Find out your support position
*before* you need it. *Verify against current Microsoft documentation*.
For hybrid problems, a case raised from the Exchange Online side is usually
the supported route.

---

## Your contacts

**Fill this in for your organisation, and keep the filled-in copy in your
internal documentation, not in this repository.** This repository is public.

| Role | Name | How to reach them | When |
|---|---|---|---|
| Escalation contact (Exchange) | | | |
| Backup escalation contact | | | |
| Change owner / approver | | | |
| Mail-routing owner (MX, gateway, connectors) | | | |
| Microsoft partner or support contract | | Contract / agreement number: | |
| Who can open a Microsoft case | | | |

**If nobody on this list is reachable and something is broken:** stop, keep
the evidence, open a Microsoft case at the right severity, and write down
what you did and when. That's the correct response, not a failure.
