# Template — Change authorization

**Written risk acceptance for tenant-level and destructive changes.**

Copy this file, fill it in, get it signed, and attach it to the change record
**before** the work starts. Not after. Not verbally.

---

## When this is required

Complete this form for any of:

- [ ] Any `[DESTRUCTIVE]` step in any runbook
- [ ] Removing a licence from a production user
- [ ] Deleting or purging any mailbox or user object
- [ ] Removing a user from a licensing group
- [ ] Creating or modifying an organization relationship, migration endpoint, or Entra app registration
- [ ] `Update-EmailAddressPolicy` — re-stamps every matching recipient, not just your wave
- [ ] Setting `EmailAddressPolicyEnabled $false` on a production mailbox
- [ ] Clearing or modifying a litigation hold, retention policy, or compliance hold
- [ ] Raising `-BadItemLimit` above zero on a move
- [ ] Any UPN or primary SMTP change affecting how a user signs in or is addressed
- [ ] Purging a soft-deleted mailbox that is a rescue merge source

**If you are unsure whether a change qualifies, it qualifies.** The form takes ten
minutes. Remediating the failure it prevents takes days.

---

## 1. Identification

| Field | Value |
|---|---|
| Change reference | |
| Date raised | |
| Raised by | |
| Client / tenant | |
| Project | |
| Runbook and phase | e.g. `04-mailbox-deactivation-and-clear.md` Phase C4 |

---

## 2. What is being changed

**In one sentence, in plain language:**

> _e.g. "Permanently delete the duplicate mailbox created for J. Smith in the
> target tenant on 14 September, so the correct mailbox can be migrated."_

**Exact objects affected.** List them. "All users in scope" is not a list.

| Object (UPN / SMTP) | `ExchangeGuid` | Current type | Item count | Triage verdict |
|---|---|---|---|---|
| | | | | |
| | | | | |

> `ExchangeGuid` and item count are taken from a **read run today**, not from the
> project plan. A form whose counts are copied from a week-old spreadsheet is not
> evidence of anything.

**Exact commands to be run.** Paste them, with parameters filled in.

```powershell

```

---

## 3. Blast radius

| Question | Answer |
|---|---|
| How many objects are directly affected? | |
| Could this affect objects **not** listed above? How? | |
| Which other services are touched? (OneDrive, Teams, groups, app assignments) | |
| Who notices if this goes wrong, and how soon? | |
| Does this change how any user signs in or is addressed? | |

> `Update-EmailAddressPolicy`, licensing-group changes and user deletion all have
> a blast radius considerably wider than the mailbox in front of you. If the
> answer to row 2 is "no", say **why** — not just "no".

---

## 4. Reversibility

| Question | Answer |
|---|---|
| Is this reversible? | Yes / Within a window / **No** |
| If within a window — how long, and from when? | |
| **What exactly makes it irreversible?** | |
| What is the recovery procedure if it goes wrong? | |
| Has that recovery procedure been tested, or is it theoretical? | |

> "We can restore from the PST" is a recovery procedure only if the PST has been
> **opened and counted**. Section 5 is where that is proved.

---

## 5. Backup verification — evidence, not assertion

**Required for every destructive change. A backup that has not been opened and
counted is not a backup.**

| Field | Value |
|---|---|
| Backup method | eDiscovery export / soft-deleted mailbox retained / restore request / other |
| Location (durable, not a laptop) | |
| Taken at (UTC) | |
| **Source mailbox item count** (from `Get-MailboxFolderStatistics -FolderScope All`) | |
| **Backup item count** (from opening the backup and counting) | |
| Coverage % | |
| Gap, and the explanation for it | |
| SHA-256 hash of the archived copy | |
| **Opened and read by** (name) | |
| Row present in `backup-verification.csv` | Yes / No |

**Sign-off — the person who opened the backup:**

> I confirm I opened this backup, counted its contents, and can explain the
> difference between the source and backup item counts.

| Name | Role | Date | Signature |
|---|---|---|---|
| | | | |

**STOP if** this section is incomplete and a destructive step is about to run.

---

## 6. Retention and legal

| Question | Answer |
|---|---|
| Is any affected mailbox on litigation hold, retention policy, or compliance hold? | |
| Command output confirming the above (paste it) | |
| If a hold is present, who has authorized it being cleared? | |
| Has the client's legal or compliance contact been consulted? | Yes / No / N/A — why |

```powershell
# Paste the output of:
# Get-Mailbox -Identity <target> | Format-List LitigationHoldEnabled, InPlaceHolds,
#     ComplianceTagHoldApplied, RetentionPolicy, DelayHoldApplied
```

**STOP if** a hold is present and nobody named below has accepted the risk of
clearing it. A hold is somebody else's legal obligation.

---

## 7. Preserve or destroy (where applicable)

Per [licensing L4](../reference/licensing.md#l4--preserve-or-destroy-the-fork-that-licensing-decides).
**These two outcomes require opposite handling and the choice is not reversible.**

- [ ] **PRESERVE** — hold applied first, licence retained, then the account deleted; mailbox becomes an inactive mailbox
- [ ] **DESTROY** — no hold, licence removed and removal confirmed registered, then deleted

| Field | Value |
|---|---|
| Fork chosen | |
| Who decided | |
| On what basis | |

---

## 8. Timing

| Field | Value |
|---|---|
| Proposed window (start / end, with timezone) | |
| Why this window | |
| Expected duration | |
| Point of no return within the window | |
| Who is available during it | |
| Communication sent to the service desk? | Yes / No — when |

---

## 9. Verification plan

**How you will prove it worked.** Name the runbook phase and the specific reads.

| Check | Command / runbook phase | Expected result |
|---|---|---|
| | | |
| | | |

**The change is not complete until these pass.** Provisioning is not done until
verified.

---

## 10. Authorization

**The client-side signatory must have authority over the tenant, not just over
the project.** A project manager cannot authorize a tenant-level change unless
they hold that authority.

### Prepared by

| Name | Role | Date | Signature |
|---|---|---|---|
| | | | |

### Technical review

> I have read the commands in section 2, checked the blast radius in section 3,
> and confirmed the backup verification in section 5 is complete.

| Name | Role | Date | Signature |
|---|---|---|---|
| | | | |

### Risk accepted by (client)

> I understand this change affects the objects listed in section 2, that it is
> reversible only as described in section 4, and I accept the risk of proceeding.

| Name | Role | Date | Signature |
|---|---|---|---|
| | | | |

---

## 11. Execution record

Completed **during and after** the change, by the person who ran it.

| Field | Value |
|---|---|
| Started (UTC) | |
| Completed (UTC) | |
| Performed by | |
| Transcript path | |
| Did it go to plan? | |
| Deviations from section 2 — what and why | |
| Verification results (section 9) | Pass / Fail — detail |
| Evidence files produced | |

**If anything deviated from section 2, say so here.** An execution record that
matches the plan exactly, on a change that did not, is worse than no record —
it is a record that will be believed.

### Two-person checks

One row per step marked `[TWO-PERSON]` in the runbook. The checker fills in
their own row **before** the command runs, after reading the target and the
command on screen. A row filled in afterwards doesn't count.

| Runbook step | Target (GUID) | Checked by | Time (UTC) | Initials |
|---|---|---|---|---|
| | | | | |
| | | | | |
| | | | | |

### Post-change sign-off

| Name | Role | Date | Signature |
|---|---|---|---|
| | | | |
