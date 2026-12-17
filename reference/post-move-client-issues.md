# Post-move client and device issues

**What users run into after their mailbox moves, and what fixed it in the field.**

This page sits next to the playbook rather than in it. The mailbox mechanics are
in the runbooks. These are the client- and device-side problems that become the
service desk's first day after each wave. Every entry says what was **observed**
and what wasn't tested.

Recorded from production waves of a hybrid engagement: domain-joined PCs (not
Entra-joined), a third-party MDM with a containerised mail client, and a
third-party signature service.

---

## Desktop Office keeps asking the user to sign in

**Symptom:** after the move, Office apps prompt for sign-in again and again.
Signing in through a browser works. Licence, password and UPN are all correct.

**What fixed it (observed),** in this order. The problem was resolved after
part 2. Part 2 on its own wasn't tested, so do both, in order.

**Part 1 — the stale work-account registration**

1. Settings → Accounts → **Access work or school**. Disconnect the work
   account, reboot, and sign in again.
2. `[READ]` From the user's prompt:

   ```powershell
   dsregcmd /status
   ```

   **Passing result:** the registration shows today's date.

**Part 2 — Office's cached identity.** Run it in the **user's own, non-elevated**
PowerShell window, signed in as the user. An elevated window reads the
**admin's** registry, not the user's, so you'd clear the wrong profile.

```powershell
# [READ] Office must be fully closed. This must return nothing:
Get-Process WINWORD, EXCEL, OUTLOOK, POWERPNT, ONENOTE, MSACCESS, MSPUB -ErrorAction SilentlyContinue
```

```powershell
# [WRITE — local, reversible] Sign out of Office first. Renames, doesn't delete:
$stamp = Get-Date -Format 'yyyyMMddHHmm'
foreach ($rel in 'OneAuth', 'IdentityCache', 'Office\16.0\Licensing') { $p = Join-Path $env:LOCALAPPDATA "Microsoft\$rel"; if (Test-Path $p) { Rename-Item -Path $p -NewName ((Split-Path $p -Leaf) + ".bak-$stamp") -WhatIf } }
```

Re-run without `-WhatIf`. Then back up the identity registry key, and **confirm
the backup exists** before removing anything:

```powershell
# [WRITE — local] Export first
$reg = Join-Path $env:USERPROFILE "Documents\office-identity-$stamp.reg"
reg export 'HKCU\Software\Microsoft\Office\16.0\Common\Identity' $reg /y
```
```powershell
# [READ] The backup is real: the file exists and isn't empty
Get-Item $reg | Select-Object FullName, Length
```

**STOP if** the file is missing or has length 0. Don't remove the key.

```powershell
# [WRITE — local] Undo: double-click the .reg export
Remove-Item -Path 'HKCU:\Software\Microsoft\Office\16.0\Common\Identity' -Recurse -WhatIf
```

Re-run without `-WhatIf`, then have the user open one Office app and sign in
once.

**Passing result:** the user signs in once and isn't prompted again.

**Noise, not the cause (observed):** `AADSTS65002` errors in the AAD operational
event log that name a Bing resource come from Windows Search. Ignore them.

---

## MDM policy changes that don't reach the device

**Observed, third-party MDM with a containerised mail client:**

- **A policy set at the wrong level.** A change made at user level was recorded
  and never applied, because the devices had a direct policy assignment, which
  outranks the user-level one. Make the change at the level that actually wins.
- **A draft that was never published.** An edited policy sat as an unpublished
  draft. The view screen showed the draft values as if they were live, and the
  devices kept the old version.
- **Default and maximum sync period swapped** when a policy was copied. The
  *default* applies only when mail is first configured on the device. The
  *maximum* caps what the user can choose afterwards.

**Prevent it:** after any policy change, read the **applied policy and its
version number on a device**, not in the console. Compare the old and new
policies side by side before publishing.

This is verification row V6.8 in
[post-migration-verification.md](../templates/post-migration-verification.md#v6--client-experience).

---

## Per-mailbox client controls must be re-applied after every wave

*Not yet field-run.* A per-mailbox setting, for example one that blocks a mail
client, only reaches mailboxes that exist in Exchange Online when it runs. Run
it once at the start of the project and every later wave misses it.

```powershell
# [WRITE] Exchange Online, per completed user. Verify the parameter against current Microsoft documentation.
Set-CASMailbox -Identity 'user@contoso.com' -OneWinNativeOutlookEnabled $false -WhatIf
```

```powershell
# [READ] Confirm it applied
Get-CASMailbox -Identity 'user@contoso.com' | Select-Object Name, OneWinNativeOutlookEnabled
```

This is part of runbook 02's
[post-completion steps](../runbooks/02-hybrid-mailbox-move.md#after-every-wave-per-mailbox-client-controls).
