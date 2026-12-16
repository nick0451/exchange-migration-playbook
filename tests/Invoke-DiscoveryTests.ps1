<#
.SYNOPSIS
    Runs every discovery script against the MockM365 fixtures and asserts the
    outcomes, including that the STOP conditions actually fire.

.DESCRIPTION
    No tenant, no credentials, no network. This is the test that catches the
    class of bug a real tenant would only reveal under pressure: wrong property names,
    wrong output shape, and STOP conditions that are written in the runbook but
    do not fire in the script.

    Each test states what it proves. A failing test names the playbook failure
    mode it maps to.

.PARAMETER OutputPath
    Where the scripts write their CSVs. Defaults to a temp folder, removed after.

.PARAMETER KeepOutput
    Keep the generated CSVs for inspection.

.EXAMPLE
    .\Invoke-DiscoveryTests.ps1

.EXAMPLE
    .\Invoke-DiscoveryTests.ps1 -KeepOutput

.NOTES
    Exit code 0 = all passed, 1 = at least one failed.
#>
[CmdletBinding()]
param(
    [string] $OutputPath,
    [switch] $KeepOutput
)

$ErrorActionPreference = 'Stop'

$TestRoot    = Split-Path -Parent $MyInvocation.MyCommand.Path
$RepoRoot    = Split-Path -Parent $TestRoot
$ScriptDir   = Join-Path $RepoRoot 'discovery\scripts'

if (-not $OutputPath) {
    $OutputPath = Join-Path $env:TEMP ("discovery-tests-{0}" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
}
New-Item -ItemType Directory -Path $OutputPath -Force | Out-Null

Remove-Module MockM365 -ErrorAction SilentlyContinue
Import-Module (Join-Path $TestRoot 'MockM365\MockM365.psm1') -Force

Write-Host "Repo    : $RepoRoot"
Write-Host "Output  : $OutputPath`n"

# ---------------------------------------------------------------------------
# Tiny assertion framework
# ---------------------------------------------------------------------------
$script:Results = New-Object System.Collections.ArrayList

function Test-Case {
    param(
        [Parameter(Mandatory)][string] $Name,
        [Parameter(Mandatory)][scriptblock] $Test,
        [string] $Proves = '',
        [string] $Maps = ''
    )
    try {
        $ok = & $Test
        $status = if ($ok) { 'PASS' } else { 'FAIL' }
        $detail = ''
    }
    catch {
        $status = 'ERROR'
        $detail = $_.Exception.Message
    }
    [void]$script:Results.Add([pscustomobject]@{
        Status = $status; Name = $Name; Proves = $Proves; Maps = $Maps; Detail = $detail
    })
    $colour = switch ($status) { 'PASS' { 'Green' } 'FAIL' { 'Red' } default { 'Yellow' } }
    Write-Host ("  [{0}] {1}" -f $status, $Name) -ForegroundColor $colour
    if ($detail) { Write-Host ("        {0}" -f $detail) -ForegroundColor DarkYellow }
}

function Import-Csv-Safe {
    param([string] $Path)
    if (Test-Path $Path) { @(Import-Csv $Path) } else { @() }
}

# ===========================================================================
Write-Host '=== 1. Get-RecipientInventory ===' -ForegroundColor Cyan
# ===========================================================================
$warn = $null
& (Join-Path $ScriptDir 'Get-RecipientInventory.ps1') -Prefix Src -OutputPath $OutputPath `
    -WarningVariable warn -WarningAction SilentlyContinue | Out-Null
& (Join-Path $ScriptDir 'Get-RecipientInventory.ps1') -Prefix Tgt -OutputPath $OutputPath `
    -WarningAction SilentlyContinue | Out-Null

$srcRcp = Import-Csv-Safe (Join-Path $OutputPath 'recipients-Src.csv')
$tgtRcp = Import-Csv-Safe (Join-Path $OutputPath 'recipients-Tgt.csv')

Test-Case 'Source recipient CSV written with all recipients' -Proves 'D1 inventory runs end to end' {
    $srcRcp.Count -eq 9      # 8 mailboxes + 1 mail user
}
Test-Case 'Target recipient CSV written' -Proves 'D1 runs against the second tenant' {
    $tgtRcp.Count -eq 4      # accidental mailbox + 3 staged MailUsers
}
Test-Case 'RecipientTypeDetails populated, not blank' -Proves 'Property name is correct' {
    @($srcRcp | Where-Object { $_.RecipientTypeDetails }).Count -eq 9
}
Test-Case 'Shared mailbox distinguished from user mailbox' -Proves 'Type-based handling is possible' -Maps 'L7' {
    @($srcRcp | Where-Object { $_.RecipientTypeDetails -eq 'SharedMailbox' }).Count -eq 1
}
Test-Case 'Collision detection finds the duplicated identity' -Proves 'D1 collision check works' -Maps 'F3' {
    # Same person, both tenants, under their own tenant addresses.
    $srcAlias = @($srcRcp | Where-Object { $_.Alias -eq 'bob.smith' }).Count
    $tgtAlias = @($tgtRcp | Where-Object { $_.Alias -eq 'bob.smith' }).Count
    $srcAlias -ge 1 -and $tgtAlias -eq 1
}

# ===========================================================================
Write-Host "`n=== 2. Get-UpnInventory ===" -ForegroundColor Cyan
# ===========================================================================
$upnWarn = $null
& (Join-Path $ScriptDir 'Get-UpnInventory.ps1') -Prefix Src -OutputPath $OutputPath `
    -TargetDeliveryDomain 'sourcetenant.mail.onmicrosoft.com' `
    -WarningVariable upnWarn -WarningAction SilentlyContinue | Out-Null

$upn      = Import-Csv-Safe (Join-Path $OutputPath 'upn-inventory-Src.csv')
$mismatch = Import-Csv-Safe (Join-Path $OutputPath 'upn-smtp-mismatch-Src.csv')
$missing  = Import-Csv-Safe (Join-Path $OutputPath 'missing-routing-address.csv')

Test-Case 'UPN inventory written' -Proves 'D3 runs' {
    $upn.Count -eq 9
}
Test-Case 'UPN vs primary SMTP mismatch detected' -Proves 'D3 finds the two-values-two-writes case' -Maps 'F19' {
    @($mismatch | Where-Object { $_.UserPrincipalName -eq 'bob.smith@source.example.com' }).Count -eq 1
}
Test-Case 'UpnMatchesSmtp is True for the matching user' -Proves 'The flag is not inverted' {
    ($upn | Where-Object { $_.UserPrincipalName -eq 'alice@source.example.com' }).UpnMatchesSmtp -eq 'True'
}
Test-Case 'ROUTING ADDRESS GATE fires for the mailbox missing it' -Proves 'The hybrid gate actually stops the move' -Maps 'F13' {
    @($missing | Where-Object { $_.PrimarySmtpAddress -eq 'carol@source.example.com' }).Count -eq 1
}
Test-Case 'Routing address gate does NOT flag compliant mailboxes' -Proves 'No false positives' -Maps 'F13' {
    @($missing | Where-Object { $_.PrimarySmtpAddress -eq 'alice@source.example.com' }).Count -eq 0
}
Test-Case 'Routing address gate emits a STOP warning' -Proves 'The operator is told, not just the CSV' -Maps 'F13' {
    [bool]($upnWarn -match 'missing the routing address')
}
Test-Case 'Missing LegacyExchangeDN warned about' -Proves 'X500 source is checked' -Maps 'F8' {
    [bool]($upnWarn -match 'no LegacyExchangeDN')
}
Test-Case 'LegacyExchangeDN captured where present' -Proves 'X500 can be stamped on the target' -Maps 'F8' {
    ($upn | Where-Object { $_.UserPrincipalName -eq 'alice@source.example.com' }).LegacyExchangeDN -match 'cn=alice'
}

# ===========================================================================
Write-Host "`n=== 2b. Hybrid shape - reading the side the mailboxes are not on ===" -ForegroundColor Cyan
# ===========================================================================
# Reproduces the first live hybrid run. The cloud tenant holds one real
# mailbox, one Discovery mailbox, and eight mail users mirroring on-prem
# mailboxes - two of which are missing the routing proxy.
#
# Under the previous code every check filtered to Kind -eq 'Mailbox'. That
# examined 2 objects out of 10, found the Discovery mailbox had no routing
# address, and reported "1 mailbox missing" while the two that mattered went
# unreported. These cases keep that from coming back.
#
# missing-routing-address.csv is written WITHOUT a label, so this run
# overwrites section 2's copy. Section 2 imports before this point; do not
# reorder these blocks.
$hybWarn = $null
& (Join-Path $ScriptDir 'Get-UpnInventory.ps1') -Prefix Hyb -Label Hyb -OutputPath $OutputPath `
    -TargetDeliveryDomain 'contoso.mail.onmicrosoft.com' `
    -WarningVariable hybWarn -WarningAction SilentlyContinue | Out-Null

$hybUpn      = Import-Csv-Safe (Join-Path $OutputPath 'upn-inventory-Hyb.csv')
$hybMissing  = Import-Csv-Safe (Join-Path $OutputPath 'missing-routing-address.csv')
$hybMismatch = Import-Csv-Safe (Join-Path $OutputPath 'upn-smtp-mismatch-Hyb.csv')

Test-Case 'Mail users are CHECKED, not just collected' -Proves 'The gate covers the objects a hybrid cloud tenant actually holds' -Maps 'F13' {
    @($hybMissing | Where-Object { $_.PrimarySmtpAddress -eq 'grace@contoso.com' }).Count -eq 1
}
Test-Case 'Both mail users missing the routing proxy are found' -Proves 'Not one, not the wrong one - both' -Maps 'F13' {
    @($hybMissing | Where-Object { $_.Kind -eq 'MailUser' }).Count -eq 2
}
Test-Case 'Compliant mail users are NOT flagged' -Proves 'Widening the scope did not widen the false positives' -Maps 'F13' {
    @($hybMissing | Where-Object { $_.PrimarySmtpAddress -eq 'adam@contoso.com' }).Count -eq 0
}
Test-Case 'Discovery mailbox is NOT reported as missing its routing address' -Proves 'System plumbing is excluded by default' {
    @($hybMissing | Where-Object { $_.RecipientTypeDetails -eq 'DiscoveryMailbox' }).Count -eq 0
}
Test-Case 'System recipients are flagged in the CSV, not silently dropped' -Proves 'Exclusion is visible and reversible' {
    ($hybUpn | Where-Object { $_.RecipientTypeDetails -eq 'DiscoveryMailbox' }).IsSystemRecipient -eq 'True'
}
Test-Case 'UPN vs primary SMTP mismatch found on a MAIL USER' -Proves 'The mismatch check covers mail users too' -Maps 'F19' {
    @($hybMismatch | Where-Object { $_.UserPrincipalName -eq 'fiona.castellanos@contoso.com' }).Count -eq 1
}
Test-Case 'HasTargetDeliveryDomain computed per row' -Proves 'The CSV answers the gate without re-deriving it' -Maps 'F13' {
    ($hybUpn | Where-Object { $_.PrimarySmtpAddress -eq 'adam@contoso.com'  }).HasTargetDeliveryDomain -eq 'True' -and
    ($hybUpn | Where-Object { $_.PrimarySmtpAddress -eq 'grace@contoso.com' }).HasTargetDeliveryDomain -eq 'False'
}
Test-Case 'WRONG-SIDE WARNING fires on a hybrid cloud session' -Proves 'A pass-shaped result from the empty side is called out' {
    [bool]($hybWarn -match 'mailboxes are on-prem')
}
Test-Case 'Wrong-side warning names the on-prem reads it affects' -Proves 'The engineer is told what to re-run and where' {
    [bool]($hybWarn -match 'on-prem EMS')
}

# --- -IncludeSystemRecipients puts the plumbing back. ----------------------
$hybSysWarn = $null
& (Join-Path $ScriptDir 'Get-UpnInventory.ps1') -Prefix Hyb -Label HybSys -OutputPath $OutputPath `
    -TargetDeliveryDomain 'contoso.mail.onmicrosoft.com' -IncludeSystemRecipients `
    -WarningVariable hybSysWarn -WarningAction SilentlyContinue | Out-Null
$hybSysMissing = Import-Csv-Safe (Join-Path $OutputPath 'missing-routing-address.csv')

Test-Case '-IncludeSystemRecipients puts system mailboxes back in the gate' -Proves 'The default is a choice, not a limit' {
    @($hybSysMissing | Where-Object { $_.RecipientTypeDetails -eq 'DiscoveryMailbox' }).Count -eq 1
}

# --- The target delivery domain that is not a routing domain. --------------
# S0 was filled in with the organisation's primary SMTP domain. Every
# recipient already carries that, so the gate passed on all of them - a
# vacuous pass that reads identically to a real one.
#
# Clear the CSV first: the gate only WRITES it when it finds something, so a
# stale copy from the run above would be read as this run's result.
Remove-Item (Join-Path $OutputPath 'missing-routing-address.csv') -ErrorAction SilentlyContinue
$hybTddWarn = $null
& (Join-Path $ScriptDir 'Get-UpnInventory.ps1') -Prefix Hyb -Label HybBadTdd -OutputPath $OutputPath `
    -TargetDeliveryDomain 'contoso.com' `
    -WarningVariable hybTddWarn -WarningAction SilentlyContinue | Out-Null

Test-Case 'A primary SMTP domain as -TargetDeliveryDomain is WARNED about' -Proves 'The variable that made the gate vacuous is checked' -Maps 'F13' {
    [bool]($hybTddWarn -match 'not a \*\.mail\.onmicrosoft\.com routing domain')
}
Test-Case 'The warning says how to read the right domain' -Proves 'A junior admin can act on it without asking' {
    [bool]($hybTddWarn -match 'Get-AcceptedDomain')
}
Test-Case 'And it passes everything - which is why the warning is needed' -Proves 'The vacuous pass is reproduced, not assumed' -Maps 'F13' {
    # Every recipient carries @contoso.com, so nothing is flagged. The gate
    # reports PASSED while proving nothing at all.
    @(Import-Csv-Safe (Join-Path $OutputPath 'missing-routing-address.csv')).Count -eq 0
}

# ===========================================================================
Write-Host "`n=== 3. Get-MailboxProfile ===" -ForegroundColor Cyan
# ===========================================================================
$profWarn = $null
& (Join-Path $ScriptDir 'Get-MailboxProfile.ps1') -Prefix Src -OutputPath $OutputPath -IncludeFolderCounts `
    -WarningVariable profWarn -WarningAction SilentlyContinue | Out-Null

$prof = Import-Csv-Safe (Join-Path $OutputPath 'mailbox-profile-Src.csv')

Test-Case 'Mailbox profile baseline written' -Proves 'D5 produces the baseline every later phase compares against' {
    $prof.Count -eq 8
}
Test-Case 'TotalItemSize parsed into SizeGB correctly' -Proves 'The byte parser handles the real string format' {
    $alice = $prof | Where-Object { $_.PrimarySmtpAddress -eq 'alice@source.example.com' }
    [math]::Abs([double]$alice.SizeGB - 32) -lt 0.01
}
Test-Case 'Folder item total captured' -Proves 'The strongest identity signal is recorded' -Maps 'F3' {
    $alice = $prof | Where-Object { $_.PrimarySmtpAddress -eq 'alice@source.example.com' }
    [int]$alice.FolderItemTotal -eq 48213
}
Test-Case 'Empty ExchangeGuid raises a STOP warning' -Proves 'Unstageable mailboxes are caught in discovery' -Maps 'F7' {
    [bool]($profWarn -match 'no ExchangeGuid')
}
Test-Case 'Mailbox over 100 GB warned about' -Proves 'Sizing surprises surface before the schedule is set' {
    [bool]($profWarn -match 'exceed 100 GB')
}
Test-Case 'Archive detected where present' -Proves 'ArchiveGuid will be stamped cross-tenant' -Maps 'F9' {
    @($prof | Where-Object { $_.HasArchive -eq 'True' }).Count -eq 2
}
Test-Case 'Archive NOT falsely reported on mailboxes without one' -Proves 'Empty-GUID comparison is correct' -Maps 'F9' {
    ($prof | Where-Object { $_.PrimarySmtpAddress -eq 'carol@source.example.com' }).HasArchive -eq 'False'
}
Test-Case 'Litigation hold captured for the preserve/destroy fork' -Proves 'L4 fork can be decided from evidence' -Maps 'F23' {
    @($prof | Where-Object { $_.LitigationHoldEnabled -eq 'True' }).Count -eq 1
}

# ===========================================================================
Write-Host "`n=== 4. Get-SignInActivity ===" -ForegroundColor Cyan
# ===========================================================================
Reset-MockScenario
$siWarn = $null
& (Join-Path $ScriptDir 'Get-SignInActivity.ps1') -OutputPath $OutputPath -StaleDays 90 `
    -WarningVariable siWarn -WarningAction SilentlyContinue | Out-Null

$si     = Import-Csv-Safe (Join-Path $OutputPath 'signin-activity.csv')
$niOnly = Import-Csv-Safe (Join-Path $OutputPath 'signin-noninteractive-only.csv')

Test-Case 'Sign-in activity written' -Proves 'D4 runs' {
    $si.Count -eq 6
}
Test-Case 'Non-interactive-only user identified separately' -Proves 'The shared mailbox is not called dormant' -Maps 'F31' {
    @($niOnly | Where-Object { $_.UserPrincipalName -eq 'shared-sales@source.example.com' }).Count -eq 1
}
Test-Case 'Non-interactive-only user is NOT flagged stale' -Proves 'Both columns are read, not just interactive' -Maps 'F31' {
    $u = $si | Where-Object { $_.UserPrincipalName -eq 'shared-sales@source.example.com' }
    $u.StaleCandidate -ne 'True'
}
Test-Case 'User with no sign-in data is UNKNOWN, not stale' -Proves 'Absence of data is not treated as evidence' -Maps 'F32' {
    $u = $si | Where-Object { $_.UserPrincipalName -eq 'eve@source.example.com' }
    $u.HasAnySignInData -eq 'False' -and [string]::IsNullOrEmpty($u.StaleCandidate)
}
Test-Case 'Genuinely dormant user IS flagged stale' -Proves 'The check is not simply always-negative' {
    $u = $si | Where-Object { $_.UserPrincipalName -eq 'frank@source.example.com' }
    $u.StaleCandidate -eq 'True'
}
Test-Case 'Partial-coverage warning emitted' -Proves 'Unknown users are called out' -Maps 'F32' {
    [bool]($siWarn -match 'returned NO sign-in data at all')
}

Write-Host '  -- scenario: signInActivity suppressed (no AuditLog scope / no P1) --' -ForegroundColor DarkGray
Set-MockScenario -SuppressSignIn $true
$siWarn2 = $null
& (Join-Path $ScriptDir 'Get-SignInActivity.ps1') -OutputPath $OutputPath -StaleDays 90 `
    -WarningVariable siWarn2 -WarningAction SilentlyContinue | Out-Null

Test-Case 'STOP fires when NO user has sign-in data' -Proves 'A missing prerequisite is not read as dormancy' -Maps 'F32' {
    [bool]($siWarn2 -match 'STOP: NO user returned sign-in data')
}
Reset-MockScenario

Write-Host '  -- scenario: AuditLog.Read.All missing from scopes --' -ForegroundColor DarkGray
Set-MockScenario -GraphScopes @('User.Read.All','Directory.Read.All')
$siWarn3 = $null
& (Join-Path $ScriptDir 'Get-SignInActivity.ps1') -OutputPath $OutputPath `
    -WarningVariable siWarn3 -WarningAction SilentlyContinue | Out-Null

Test-Case 'Missing AuditLog scope warned about up front' -Proves 'The cause is named before the output is trusted' -Maps 'F32' {
    [bool]($siWarn3 -match 'AuditLog.Read.All is NOT in the current Graph scopes')
}
Reset-MockScenario

# ===========================================================================
Write-Host "`n=== 5. Get-DirSyncStatus ===" -ForegroundColor Cyan
# ===========================================================================
$dsWarn = $null
& (Join-Path $ScriptDir 'Get-DirSyncStatus.ps1') -OutputPath $OutputPath `
    -WarningVariable dsWarn -WarningAction SilentlyContinue | Out-Null

$ds       = Import-Csv-Safe (Join-Path $OutputPath 'dirsync-status.csv')
$domains  = Import-Csv-Safe (Join-Path $OutputPath 'verified-domains.csv')
$upnMisOP = Import-Csv-Safe (Join-Path $OutputPath 'upn-mismatch-onprem.csv')

Test-Case 'Dirsync status written' -Proves 'D2 runs' {
    $ds.Count -eq 6
}
Test-Case 'Write authority resolved per object' -Proves 'Runbook 03 can route each write correctly' -Maps 'F18' {
    $alice = $ds | Where-Object { $_.UserPrincipalName -eq 'alice@source.example.com' }
    $eve   = $ds | Where-Object { $_.UserPrincipalName -eq 'eve@source.example.com' }
    $alice.WriteAuthority -eq 'On-premises AD' -and $eve.WriteAuthority -eq 'Cloud'
}
Test-Case 'Mixed write authority warned about' -Proves 'The UPN cutover failure mode is flagged in discovery' -Maps 'F18' {
    [bool]($dsWarn -match 'Mixed write authority')
}
Test-Case 'Cloud/on-prem UPN divergence detected' -Proves 'Pre-existing divergence found before adding to it' -Maps 'F21' {
    @($upnMisOP | Where-Object { $_.UserPrincipalName -eq 'bob.smith@source.example.com' }).Count -eq 1
}
Test-Case 'Verified domains captured' -Proves 'UPN suffix availability can be checked' {
    @($domains | Where-Object { $_.Name -eq 'source.example.com' }).Count -eq 1
}

Write-Host '  -- scenario: directory sync 9 hours stale --' -ForegroundColor DarkGray
Set-MockScenario -LastSyncHoursAgo 9
$dsWarn2 = $null
& (Join-Path $ScriptDir 'Get-DirSyncStatus.ps1') -OutputPath $OutputPath `
    -WarningVariable dsWarn2 -WarningAction SilentlyContinue | Out-Null

Test-Case 'STOP fires on a stale directory sync' -Proves 'Reads are not trusted against a stale directory' -Maps 'F33' {
    [bool]($dsWarn2 -match 'STOP: last directory sync was')
}
Reset-MockScenario

# ===========================================================================
Write-Host "`n=== 6. Know-your-objects triage (runbook logic) ===" -ForegroundColor Cyan
# ===========================================================================
# Exercises the K5 decision table against the fixtures: the target "Bob Smith"
# must come out Accidental, and the source one must come out Live.
$srcBob = Get-SrcMailbox -Identity 'bob@source.example.com'
$tgtBob = Get-TgtMailbox -Identity 'bob@target.example.com'
$srcBobItems = (Get-SrcMailboxFolderStatistics -Identity 'bob@source.example.com' -FolderScope All | Measure-Object ItemsInFolder -Sum).Sum
$tgtBobItems = (Get-TgtMailboxFolderStatistics -Identity 'bob@target.example.com' -FolderScope All | Measure-Object ItemsInFolder -Sum).Sum

Test-Case 'Accidental mailbox has near-zero items vs the live one' -Proves 'Signal 1 separates them' -Maps 'F3' {
    $tgtBobItems -lt 100 -and $srcBobItems -gt 1000
}
Test-Case 'Accidental mailbox created during the migration window' -Proves 'Signal 2 separates them' -Maps 'F3' {
    $tgtBob.WhenMailboxCreated -gt (Get-Date).AddDays(-30) -and
    $srcBob.WhenMailboxCreated -lt (Get-Date).AddDays(-365)
}
Test-Case 'ExchangeGuid differs between live and accidental' -Proves 'Signal 4: they are not the same mailbox' -Maps 'F3' {
    $tgtBob.ExchangeGuid -ne $srcBob.ExchangeGuid
}
Test-Case 'Name and alias are IDENTICAL - why it is confusing' -Proves 'Name is not a usable signal' -Maps 'F3' {
    $tgtBob.DisplayName -eq $srcBob.DisplayName -and $tgtBob.Alias -eq $srcBob.Alias
}
Test-Case 'LastLogonTime is recent on BOTH - the weak signal' -Proves 'K4: LastLogonTime must not drive the decision' -Maps 'F3' {
    $a = (Get-SrcMailboxStatistics -Identity 'bob@source.example.com').LastLogonTime
    $b = (Get-TgtMailboxStatistics -Identity 'bob@target.example.com').LastLogonTime
    $a -gt (Get-Date).AddDays(-1) -and $b -gt (Get-Date).AddDays(-1)
}

# ===========================================================================
Write-Host "`n=== 7. Licensing reads (reference/licensing.md) ===" -ForegroundColor Cyan
# ===========================================================================
Test-Case 'Group-assigned licence is distinguishable from direct' -Proves 'L3 check works before an attempted removal' -Maps 'F22' {
    $carol = (Get-MgUser -UserId 'carol@source.example.com').LicenseAssignmentStates
    $alice = (Get-MgUser -UserId 'alice@source.example.com').LicenseAssignmentStates
    $carol.AssignedByGroup -and -not $alice.AssignedByGroup
}
Test-Case 'Dynamic licensing group identified by MembershipRule' -Proves 'L3 escalation path is reachable' -Maps 'F22' {
    [bool](Get-MgGroup -GroupId 'bbbbbbbb-2222-3333-4444-555555555555').MembershipRule
}
Test-Case 'Cross-tenant migration SKU discoverable without a hardcoded GUID' -Proves 'L1 filter finds it by part number' -Maps 'F11' {
    $sku = Get-MgSubscribedSku | Where-Object { $_.SkuPartNumber -match 'MIGRATION|CROSSTENANT' }
    $sku -and ($sku.PrepaidUnits.Enabled - $sku.ConsumedUnits) -ge 1
}

# ===========================================================================
Write-Host "`n=== 7b. Staged identity audit (D1b / F40) ===" -ForegroundColor Cyan
# ===========================================================================
$siaWarn = $null
& (Join-Path $ScriptDir 'Compare-StagedIdentity.ps1') -OutputPath $OutputPath `
    -TargetDomain 'target.example.com' -WarningVariable siaWarn -WarningAction SilentlyContinue | Out-Null

$audit = Import-Csv-Safe (Join-Path $OutputPath 'staged-identity-audit.csv')

Test-Case 'Staged identity audit produced' -Proves 'D1b is runnable, not hand-work' -Maps 'F40' {
    $audit.Count -gt 0
}
Test-Case 'SWAPPED GUIDs detected as GUID-FOREIGN' -Proves 'The most dangerous defect is caught' -Maps 'F40' {
    $dave = $audit | Where-Object { $_.Person -eq 'Dave Okafor' }
    $eve  = $audit | Where-Object { $_.Person -eq 'Eve Lindqvist' }
    $dave.Flags -match 'GUID-FOREIGN' -and $eve.Flags -match 'GUID-FOREIGN'
}
Test-Case 'GUID-FOREIGN names the person the GUID really belongs to' -Proves 'The flag is actionable' -Maps 'F40' {
    ($audit | Where-Object { $_.Person -eq 'Dave Okafor' }).Flags -match 'Eve Lindqvist'
}
Test-Case 'Correctly staged MEU is NOT flagged' -Proves 'No false positives' -Maps 'F40' {
    ($audit | Where-Object { $_.Person -eq 'Alice Brennan' }).Flags -eq 'OK'
}
Test-Case 'Source mailbox with no MEU flagged NO-TARGET' -Proves 'Staging gaps surface' {
    ($audit | Where-Object { $_.Person -eq 'Carol Davies' }).Flags -match 'NO-TARGET'
}
Test-Case 'GUID defect raises a STOP warning' -Proves 'The operator is told, not just the CSV' -Maps 'F40' {
    [bool]($siaWarn -match 'STOP:.*GUID defect')
}
Test-Case 'Missing X500 counted against the whole set' -Proves 'Not just LegacyExchangeDN' -Maps 'F42' {
    # Eve's target MEU has no X500 at all; her source has a routing-address set.
    $eve = $audit | Where-Object { $_.Person -eq 'Eve Lindqvist' }
    [int]$eve.TargetX500Count -eq 0
}

# ===========================================================================
Write-Host "`n=== 7c. Multi-primary SMTP (D3 / F46) ===" -ForegroundColor Cyan
# ===========================================================================
Test-Case 'PrimarySmtpCount column present in UPN inventory' -Proves 'D11 sign-off row is verifiable' -Maps 'F46' {
    @($upn | Where-Object { $null -ne $_.PrimarySmtpCount }).Count -eq $upn.Count
}
Test-Case 'Multi-primary object detected' -Proves 'Invalid objects found before they block a move' -Maps 'F46' {
    @($upn | Where-Object { [int]$_.PrimarySmtpCount -gt 1 }).Count -eq 1
}
Test-Case 'Valid objects report exactly one primary' -Proves 'No false positives' -Maps 'F46' {
    ($upn | Where-Object { $_.UserPrincipalName -eq 'alice@source.example.com' }).PrimarySmtpCount -eq '1'
}
Test-Case 'Multi-primary raises a STOP warning' -Proves 'The operator is told' -Maps 'F46' {
    [bool]($upnWarn -match 'do not have exactly one primary')
}

# ===========================================================================
Write-Host "`n=== 8. Single-result regression ===" -ForegroundColor Cyan
# ===========================================================================
# In Windows PowerShell 5.1, .Count on a SINGLE PSCustomObject returns empty,
# not 1. A collection built by a bare `foreach` is a scalar when it yields one
# item, so "1 mailbox is missing its routing address" printed as a blank count
# and the STOP condition read as though nothing was wrong.
#
# The target tenant fixture holds exactly ONE mailbox, which is the case that
# triggered it. Keep these tests: the bug is invisible on any larger data set.

$singleOut = Join-Path $OutputPath 'single'
New-Item -ItemType Directory -Path $singleOut -Force | Out-Null

$profOne = & (Join-Path $ScriptDir 'Get-MailboxProfile.ps1') -Prefix Tgt -OutputPath $singleOut `
    -IncludeFolderCounts -WarningAction SilentlyContinue 6>&1 | Out-String

Test-Case 'Single-mailbox summary reports a count, not a blank' -Proves 'foreach-built collections are arrays' {
    $profOne -match 'Mailboxes\s*:\s*1'
}
Test-Case 'Single-mailbox profile CSV still written correctly' -Proves 'No regression from the @() wrapping' {
    @(Import-Csv-Safe (Join-Path $singleOut 'mailbox-profile-Tgt.csv')).Count -eq 1
}

$rcpOne = & (Join-Path $ScriptDir 'Get-RecipientInventory.ps1') -Prefix Tgt -OutputPath $singleOut `
    -WarningAction SilentlyContinue 6>&1 | Out-String

Test-Case 'Recipient inventory total is not blank on a small tenant' -Proves 'Total is reported' {
    # Asserts a NUMBER is printed, not a specific count - the bug being guarded
    # against prints a blank. Tying this to a fixture count makes it fail every
    # time a fixture is added, which is noise, not signal.
    $rcpOne -match 'Total:\s*\d+'
}

# The same shape, proven directly: this is the language behaviour behind the bug.
Test-Case 'PS 5.1 scalar .Count is empty - the trap this guards against' -Proves 'Why @() is required, not stylistic' {
    $scalar = [pscustomobject]@{ A = 1 }
    ($null -eq $scalar.Count) -and (@($scalar).Count -eq 1)
}

# ===========================================================================
# Summary
# ===========================================================================
Write-Host "`n================ SUMMARY ================" -ForegroundColor Cyan
$pass  = @($script:Results | Where-Object Status -eq 'PASS').Count
$fail  = @($script:Results | Where-Object Status -eq 'FAIL').Count
$errored = @($script:Results | Where-Object Status -eq 'ERROR').Count

$script:Results | Where-Object { $_.Status -ne 'PASS' } |
    Select-Object Status, Name, Maps, Detail | Format-Table -AutoSize -Wrap

Write-Host ("Total : {0}" -f $script:Results.Count)
Write-Host ("Passed: {0}" -f $pass)   -ForegroundColor Green
Write-Host ("Failed: {0}" -f $fail)   -ForegroundColor $(if ($fail)  { 'Red' } else { 'Green' })
Write-Host ("Errors: {0}" -f $errored)  -ForegroundColor $(if ($errored) { 'Yellow' } else { 'Green' })

$script:Results | Export-Csv (Join-Path $OutputPath 'test-results.csv') -NoTypeInformation

if ($KeepOutput) {
    Write-Host "`nOutput kept: $OutputPath" -ForegroundColor Cyan
} else {
    Remove-Item $OutputPath -Recurse -Force -ErrorAction SilentlyContinue
}

if ($fail -or $errored) { exit 1 } else { exit 0 }
