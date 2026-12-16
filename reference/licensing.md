# Reference — Licensing prerequisites

Licensing blocks migrations in non-obvious ways, and it usually fails *silently*:
the cmdlet succeeds, the object looks right, and the failure surfaces hours later
as a stalled batch or a mailbox that refuses to die.

**Rule for every runbook: never assume a license state. Read it.**

---

## L0 — How to read license state authoritatively

`[READ]`

```powershell
# What the tenant actually owns, with the GUIDs to match against.
Get-MgSubscribedSku |
    Select-Object SkuPartNumber, SkuId,
        @{n='Enabled';e={$_.PrepaidUnits.Enabled}},
        ConsumedUnits |
    Sort-Object SkuPartNumber | Format-Table -AutoSize
```

```powershell
# What one user actually has, AND where it came from.
Get-MgUser -UserId user@contoso.com -Property "displayName,userPrincipalName,assignedLicenses,licenseAssignmentStates" |
    Select-Object -ExpandProperty LicenseAssignmentStates |
    Select-Object SkuId, AssignedByGroup, State, Error
```

**Passing result:** every SKU you expect appears, and for each one you can see
whether `AssignedByGroup` is empty (direct assignment) or populated (group-based).

**STOP if** `State` is anything other than `Active`. An error state means the
license did not actually apply, and the mailbox behind it is not in the state you
think it is.

> **Do not hardcode SKU GUIDs from this document.** SKU IDs and part numbers vary
> by tenant, region, and purchase channel. Always match against the tenant's own
> `Get-MgSubscribedSku` output.
> *Prevents: applying a plan name from a previous project to a tenant that does
> not own it.*

---

## L1 — Cross-tenant mailbox migration license

Used by: [01-cross-tenant-mailbox-migration.md](../runbooks/01-cross-tenant-mailbox-migration.md)

Native cross-tenant mailbox migration requires, **in the target tenant, on the
target identity, before the batch completes**:

1. An Exchange Online mailbox entitlement (EXO Plan 1/2, or a Microsoft 365 suite
   that contains one), **and**
2. The cross-tenant user data migration add-on — one per user moved. It is a
   consumable, per-user entitlement, not a subscription seat you can recycle
   between users.

`[READ]` Confirm the tenant owns the add-on and has units left:

```powershell
Get-MgSubscribedSku |
    Where-Object { $_.SkuPartNumber -match 'MIGRATION|CROSSTENANT' } |
    Select-Object SkuPartNumber, SkuId,
        @{n='Enabled';e={$_.PrepaidUnits.Enabled}}, ConsumedUnits
```

**Passing result:** a matching SKU exists and `Enabled - ConsumedUnits` is at
least the number of mailboxes in the batch.

**STOP if** no SKU matches, or remaining units are fewer than the batch size.
Procurement lead time is days, not hours. Do not start staging.

> The SKU part number for this add-on has changed across releases of the feature.
> If the filter above returns nothing, list **all** SKUs and read them rather than
> concluding the add-on is absent — and **verify against current Microsoft
> documentation** for the current part number.

### The non-obvious part — order of operations

The mailbox entitlement must be assigned, but the target object must **not** have
been allowed to provision a mailbox from it before the target mail-enabled user
(MEU) is staged. Licensing a target user before staging its MEU is exactly what
creates the accidental-mailbox / split-brain condition.
See [05-accidental-mailbox-remediation.md](../runbooks/05-accidental-mailbox-remediation.md).

**Correct order, always:**

1. Create the target object as a **MailUser** with the source mailbox's
   `ExchangeGuid` stamped on it.
2. Assign the license.
3. Confirm it is **still** a MailUser.
4. Run the batch.

`[READ]` The confirming read after licensing a target identity:

```powershell
Get-Recipient -Identity user@target.example.com |
    Select-Object Name, RecipientType, RecipientTypeDetails
```

**Passing result:** `RecipientTypeDetails` is `MailUser`.

**STOP if** it is `UserMailbox`. A mailbox has been provisioned in the target and
the cross-tenant move **will** fail. Go to runbook 05 — do not delete anything yet.

---

## L2 — A mailbox stays alive while it is licensed

Used by: [04-mailbox-deactivation-and-clear.md](../runbooks/04-mailbox-deactivation-and-clear.md)

Removing a mailbox requires the license be removed **and the removal registered**
first. "Registered" is not the same as "the cmdlet returned." Directory
replication and the Exchange Online recipient cache are separate systems; a delete
issued while EXO still believes the mailbox is licensed silently no-ops or
half-applies, and you are left with an object that looks deleted in one place and
alive in the other.

`[READ]` The confirming read *between* license removal and delete:

```powershell
# 1. Entra says the license is gone.
(Get-MgUser -UserId user@contoso.com -Property assignedLicenses).AssignedLicenses

# 2. Exchange agrees.
Get-Mailbox -Identity user@contoso.com | Select-Object Name, SkuAssigned, IsDirSynced
```

**Passing result:** command 1 returns nothing, and command 2 returns
`SkuAssigned: False` (or the mailbox no longer resolves at all).

**STOP if** Entra shows no licenses but Exchange still reports `SkuAssigned: True`.
Wait and re-read. Do not proceed to the delete.
*Prevents: the license-before-clear ordering failure.*

---

## L3 — Group-based licensing does not release at the user level

Used by: 04, 05

If a license arrived via a group, removing it from the user does nothing. The
assignment is re-evaluated and restored. **There is no error.** You will read
`assignedLicenses` a minute later and find the SKU back.

`[READ]` Determine the assignment source *before* attempting removal:

```powershell
(Get-MgUser -UserId user@contoso.com -Property licenseAssignmentStates).LicenseAssignmentStates |
    Select-Object SkuId, AssignedByGroup, State
```

**Passing result:** `AssignedByGroup` is empty for every SKU you intend to remove.

**STOP if** `AssignedByGroup` contains a group object ID. The removal has to happen
by removing the user from that group in Entra, and you must then re-read until
`assignedLicenses` is empty before continuing.

`[READ]` Identify the group so the change can be authorized:

```powershell
Get-MgGroup -GroupId <guid-from-AssignedByGroup> |
    Select-Object DisplayName, Id, GroupTypes, MembershipRule
```

> If `MembershipRule` is populated the group is dynamic — you cannot remove the
> user directly; you must change the attribute the rule evaluates. That is a
> different, larger change.
>
> Removing a user from a licensing group may strip entitlements well beyond
> Exchange. That is a tenant-level change and needs written
> [change authorization](../templates/change-authorization.md).

---

## L4 — Preserve-or-destroy: the fork that licensing decides

Used by: 04

These two outcomes need **opposite** license handling, and choosing wrong is not
recoverable once the retention window closes:

| Outcome | License handling | Result |
|---|---|---|
| **Preserve** for legal/compliance | Apply the hold **first**, leave the license in place, then delete the user account | Mailbox becomes an **inactive mailbox**, preserved under the hold |
| **Destroy** — decommission, no retention need | Confirm no hold, remove the license, confirm the removal registered, then delete | Mailbox soft-deletes; recoverable for a limited window, then gone |

**The trap:** removing the license *before* deleting an account you intended to
preserve can leave you with neither an inactive mailbox nor the content. Decide
the fork in writing, on the change-authorization form, before touching either.

`[READ]` Determine which fork applies:

```powershell
Get-Mailbox -Identity user@contoso.com |
    Select-Object Name, LitigationHoldEnabled, InPlaceHolds, RetentionPolicy,
                  ComplianceTagHoldApplied, DelayHoldApplied, DelayReleaseHoldApplied
```

**Passing result for the destroy fork:** `LitigationHoldEnabled` is `False`,
`InPlaceHolds` is empty, and no compliance tag hold is applied.

**STOP if** any hold is present and the plan is to destroy. A hold is somebody's
legal obligation. It is not yours to clear without written authorization naming
the person who accepted the risk.

> `LitigationHoldEnabled` requires an Exchange Online Plan 2 entitlement. If a
> hold must be placed before decommissioning and the user is on Plan 1, the
> license must be **upgraded, not removed**, first. This inverts the usual
> instinct and is easy to get backwards under time pressure.

---

## L5 — eDiscovery: Global Admin does not inherit it

Used by: [06-mailbox-content-rescue-and-merge.md](../runbooks/06-mailbox-content-rescue-and-merge.md)

Global Administrator does **not** confer eDiscovery search and export rights.
Membership in the **eDiscovery Manager** role group in Microsoft Purview is a
separate, explicit grant — one that a Global Admin has to give themselves.

`[READ]` Confirm membership before promising a rescue:

```powershell
# Requires Connect-IPPSSession (Security & Compliance PowerShell),
# NOT Connect-ExchangeOnline. See reference/connecting.md.
Get-RoleGroupMember -Identity "eDiscovery Manager"
Get-RoleGroupMember -Identity "eDiscovery Administrator"
```

**Passing result:** the account that will perform the rescue is listed.

**STOP if** it is not. Add it, then **wait** — role group membership changes can
take up to 24 hours to take effect across the compliance services.

**The role group is not the confirming read.** Membership showing correct does not
mean export works yet. The real confirming read is: open the Purview portal,
create a throwaway search scoped to one mailbox, and confirm the **Export** action
is available and produces a result.

Do that before you commit to a rescue timeline.

> **Export is portal-based.** The PowerShell `-Export` content search action was
> retired. Plan for a human in the Purview portal, and for the download step to
> need the eDiscovery export tool on a machine permitted to install it.
> *Prevents: promising a scripted rescue that cannot be scripted.*

---

## L6 — Provisioning latency is not failure

Used by: 01, 02, 05

After a mailbox-bearing license is assigned, provisioning is asynchronous.
`Get-Mailbox` returning "not found" in the minutes after licensing is **expected**,
not an error.

**Do not respond by re-assigning, re-licensing, or creating the object again.**
That is how duplicate and accidental mailboxes get made.

`[READ]` Wait and re-read, with evidence:

```powershell
$upn = 'user@target.example.com'
1..20 | ForEach-Object {
    $r = Get-Recipient -Identity $upn -ErrorAction SilentlyContinue
    '{0:HH:mm:ss}  {1}' -f (Get-Date), $(if ($r) { $r.RecipientTypeDetails } else { 'not found' })
    Start-Sleep -Seconds 60
}
```

**Passing result:** the object resolves to the `RecipientTypeDetails` the runbook
expects.

**STOP if** it resolves to a type the runbook did **not** expect. That is a
different failure from latency, and waiting longer will not fix it.

---

## L7 — Entitlements that are easy to miss

| Thing | Entitlement it needs | How it fails if missing |
|---|---|---|
| **An apps-only SKU** — `Microsoft 365 Apps for business` / `for enterprise` | **No Exchange entitlement at all** | The user looks licensed in the admin centre and has **no mailbox**. `Get-Mailbox` finds nothing and it is not latency. See L8. |
| Shared mailbox over 50 GB | An EXO mailbox license | Quota errors; move fails to complete |
| Archive on a shared mailbox | Exchange Online Plan 2 / archiving add-on | Archive silently absent; `ArchiveGuid` stays empty and the cross-tenant `ArchiveGuid` match fails |
| Auto-expanding archive | Plan 2 | Archive fills and stops accepting mail |
| Litigation hold | Plan 2 | `Set-Mailbox -LitigationHoldEnabled $true` errors |
| Sign-in activity in discovery | Entra ID P1 or P2 | `signInActivity` returns null for every user — see [discovery/00-discovery-checklist.md](../discovery/00-discovery-checklist.md) |
| eDiscovery export | eDiscovery Manager role group | Search works, export button absent |

---

## L8 — "Licensed" does not mean "has a mailbox"

Used by: [D1](../discovery/00-discovery-checklist.md#d1--recipient-inventory-both-sides), [D6](../discovery/00-discovery-checklist.md#d6--licensing-readiness), 01, 02

A user can hold a paid, active licence and have no Exchange entitlement
whatsoever. The admin centre shows them as licensed; `Get-Mailbox` finds nothing.

The usual cause is an **apps-only SKU** — `Microsoft 365 Apps for business` or
`Microsoft 365 Apps for enterprise`. These carry the Office desktop applications
and OneDrive, and **no Exchange Online**. Microsoft 365 Business Basic, Standard
and Premium all include mail; Apps-for-business does not, and the two sit
adjacent on the same price list.

**This is not [L6](#l6--provisioning-latency-is-not-failure) latency.** Waiting
will not produce a mailbox, and re-assigning the licence is how accidental
objects get made.

`[READ]` Distinguish the two before you wait on anything:

```powershell
# What the tenant owns. An apps-only SKU shows up here looking perfectly healthy.
Get-MgSubscribedSku |
    Select-Object SkuPartNumber, SkuId,
        @{n='Enabled';e={$_.PrepaidUnits.Enabled}}, ConsumedUnits |
    Sort-Object SkuPartNumber | Format-Table -AutoSize
```

```powershell
# Does the tenant have an Exchange Online organisation at all?
Get-AcceptedDomain | Select-Object DomainName, DomainType, Default
```

**Passing result:** a `*.mail.onmicrosoft.com` domain exists. That domain is also
the `-TargetDeliveryDomain` value every move needs.

**STOP if** `Get-AcceptedDomain` returns nothing, or `Connect-ExchangeOnline`
refuses the tenant. There is no Exchange Online organisation here. No mailbox
will ever appear, whatever the licence count says.

`[READ]` Per user, separate "no mailbox" from "not provisioned yet":

```powershell
$u = Get-MgUser -UserId 'user@contoso.com' -Property 'displayName,assignedLicenses'
$r = Get-Recipient -Identity 'user@contoso.com' -ErrorAction SilentlyContinue

[pscustomobject]@{
    User          = $u.DisplayName
    LicenceCount  = @($u.AssignedLicenses).Count
    RecipientType = $r.RecipientTypeDetails
    Verdict       = if (-not $r -and @($u.AssignedLicenses).Count) {
                        'Licensed but no recipient - check the SKU carries Exchange (L8), do not just wait'
                    } elseif ($r) { 'Has a recipient object' } else { 'Unlicensed' }
}
```

**STOP if** the verdict is the middle one and you were about to treat it as
provisioning latency. Read the SKU first.

> In discovery this surfaces as a mailbox count materially below the user count —
> which [D1](../discovery/00-discovery-checklist.md#d1--recipient-inventory-both-sides)
> already tells you to reconcile. Apps-only users are a legitimate explanation for
> the gap, and they are **out of scope for a mailbox migration** because there is
> nothing to move. Confirm that is the reason rather than assuming it.

---

## Licensing quick index

| # | Prerequisite | Runbooks |
|---|---|---|
| L0 | Read license state authoritatively | all |
| L1 | Cross-tenant migration add-on, target tenant, per user; MEU before license | 01 |
| L2 | License off **and registered** before any delete | 04, 05 |
| L3 | Group-based licensing does not release at user level | 04, 05 |
| L4 | Preserve vs. destroy fork | 04 |
| L5 | eDiscovery Manager ≠ Global Admin; export is portal-based | 06 |
| L6 | Provisioning latency is not failure | 01, 02, 05 |
| L7 | Easy-to-miss entitlements | all |
| L8 | "Licensed" ≠ has a mailbox — apps-only SKUs carry no Exchange | D1, D6, 01, 02 |
