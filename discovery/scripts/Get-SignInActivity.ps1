<#
.SYNOPSIS
    READ-ONLY. Captures interactive AND non-interactive sign-in activity per user.

.DESCRIPTION
    Discovery step D4. This is the staleness evidence used to tell live mailboxes
    from stale ones in discovery/know-your-objects.md.

    BOTH columns matter. Interactive sign-in alone will mark service accounts,
    delegated shared mailboxes and mobile-only users as dormant. A user with no
    interactive sign-in for a year but a non-interactive sign-in this morning is
    LIVE. Deciding otherwise is the split-brain misidentification failure.

    This script makes no changes.

.PARAMETER OutputPath
    Folder to write the CSV into. Created if absent.

.PARAMETER StaleDays
    Days without ANY sign-in before a user is flagged as a stale candidate.
    Default 90. A flag is a prompt to investigate, never a verdict.

.EXAMPLE
    Connect-MgGraph -Scopes 'User.Read.All','AuditLog.Read.All'
    .\Get-SignInActivity.ps1 -OutputPath $Evidence -StaleDays 90

.NOTES
    Requires : AuditLog.Read.All AND User.Read.All Graph scopes,
               plus an Entra ID P1 or P2 licence on the tenant.
    Passing result : non-null sign-in values for at least the users known to be active.
    STOP condition : EVERY user returns null. That is a missing prerequisite,
                     not a tenant full of dormant users.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string] $OutputPath,

    [Parameter()]
    [int] $StaleDays = 90
)

$ErrorActionPreference = 'Stop'

$ctx = Get-MgContext
if (-not $ctx) {
    throw ("No Microsoft Graph session in this window.`n" +
           "  Connect first:`n" +
           "    Connect-MgGraph -Scopes 'User.Read.All','Group.Read.All','Directory.Read.All','AuditLog.Read.All','Organization.Read.All','OnPremDirectorySynchronization.Read.All'`n" +
           "  A browser window opens - sign in with the account for THIS client.`n" +
           "  Module not installed? See reference/module-setup.md.")
}

# Confirm which client this is, by name - a tenant GUID means nothing to a reader.
try {
    $o = Get-MgOrganization -Property 'displayName,verifiedDomains' -ErrorAction Stop
    Write-Host ("Tenant        : {0}" -f $o.DisplayName) -ForegroundColor Cyan
    Write-Host ("Default domain: {0}" -f ($o.VerifiedDomains | Where-Object { $_.IsDefault }).Name) -ForegroundColor Yellow
    Write-Host 'Is that the client you intend? If not, stop here.' -ForegroundColor Yellow
} catch {
    Write-Warning "Could not read the organisation to confirm which tenant this is: $($_.Exception.Message)"
}

if ($ctx.Scopes -notcontains 'AuditLog.Read.All') {
    Write-Warning ('AuditLog.Read.All is NOT in the current Graph scopes. signInActivity ' +
                   'will return null for every user. Reconnect with the scope before trusting this output.')
}

Write-Host ("Graph tenant : {0}" -f $ctx.TenantId) -ForegroundColor Cyan

if (-not (Test-Path $OutputPath)) {
    New-Item -ItemType Directory -Path $OutputPath -Force | Out-Null
}

Write-Host 'Reading users with sign-in activity (this can take several minutes)...' -ForegroundColor Cyan

$users = Get-MgUser -All -Property @(
    'id','displayName','userPrincipalName','mail','accountEnabled',
    'userType','createdDateTime','signInActivity','onPremisesSyncEnabled'
)

$now = (Get-Date).ToUniversalTime()

$rows = @(foreach ($u in $users) {
    $sia = $u.SignInActivity

    $interactive    = $sia.LastSignInDateTime
    $nonInteractive = $sia.LastNonInteractiveSignInDateTime

    # The most recent of EITHER column is the real activity signal.
    $lastAny = @($interactive, $nonInteractive) |
               Where-Object { $_ } |
               Sort-Object -Descending |
               Select-Object -First 1

    [pscustomobject]@{
        DisplayName                 = $u.DisplayName
        UserPrincipalName           = $u.UserPrincipalName
        Mail                        = $u.Mail
        AccountEnabled              = $u.AccountEnabled
        UserType                    = $u.UserType
        SyncedFromOnPrem            = [bool]$u.OnPremisesSyncEnabled
        CreatedUTC                  = $u.CreatedDateTime
        LastInteractiveSignIn       = $interactive
        LastNonInteractiveSignIn    = $nonInteractive
        LastAnySignIn               = $lastAny
        DaysSinceAnySignIn          = if ($lastAny) { [math]::Round(($now - $lastAny.ToUniversalTime()).TotalDays, 1) } else { $null }
        HasAnySignInData            = [bool]$lastAny
        StaleCandidate              = if ($lastAny) {
                                          ($now - $lastAny.ToUniversalTime()).TotalDays -gt $StaleDays
                                      } else { $null }   # null = unknown, NOT stale
    }
})

$csv = Join-Path $OutputPath 'signin-activity.csv'
$rows | Sort-Object DaysSinceAnySignIn -Descending |
    Export-Csv -Path $csv -NoTypeInformation -Encoding UTF8

Write-Host "`nWritten: $csv" -ForegroundColor Green

# --- The prerequisite check that matters most. -----------------------------
$withData = @($rows | Where-Object { $_.HasAnySignInData })

Write-Host "`n--- Sign-in data coverage ---" -ForegroundColor Cyan
Write-Host ("Users total            : {0}" -f $rows.Count)
Write-Host ("Users with sign-in data: {0}" -f $withData.Count)

if ($withData.Count -eq 0) {
    Write-Warning ('STOP: NO user returned sign-in data. This is a missing prerequisite, not evidence ' +
                   'of dormancy. Check (1) AuditLog.Read.All in (Get-MgContext).Scopes, ' +
                   '(2) Entra ID P1/P2 on the tenant. Do not triage objects from this output.')
    return
}

if ($withData.Count -lt $rows.Count) {
    Write-Warning ("{0} user(s) returned NO sign-in data at all. Treat them as UNKNOWN, not stale." -f ($rows.Count - $withData.Count))
}

# --- Where the two columns disagree: the ones that get misjudged. ----------
$nonInteractiveOnly = @($rows | Where-Object {
    -not $_.LastInteractiveSignIn -and $_.LastNonInteractiveSignIn
})

if ($nonInteractiveOnly.Count) {
    Write-Host "`n--- Non-interactive ONLY (would be misjudged as dormant) ---" -ForegroundColor Yellow
    Write-Host ("{0} user(s). These are live: devices, delegates, or services." -f $nonInteractiveOnly.Count) -ForegroundColor Yellow
    $nonInteractiveOnly |
        Select-Object DisplayName, UserPrincipalName, LastNonInteractiveSignIn |
        Sort-Object LastNonInteractiveSignIn -Descending |
        Select-Object -First 20 | Format-Table -AutoSize
    $nonInteractiveOnly | Export-Csv (Join-Path $OutputPath 'signin-noninteractive-only.csv') -NoTypeInformation -Encoding UTF8
}

$stale = @($rows | Where-Object { $_.StaleCandidate -eq $true })
Write-Host ("`nStale candidates (> {0} days, either column): {1}" -f $StaleDays, $stale.Count) -ForegroundColor Cyan
Write-Host 'A flag is a prompt to investigate. Confirm with item count and the business before acting.' -ForegroundColor Cyan
$stale | Export-Csv (Join-Path $OutputPath 'signin-stale-candidates.csv') -NoTypeInformation -Encoding UTF8
