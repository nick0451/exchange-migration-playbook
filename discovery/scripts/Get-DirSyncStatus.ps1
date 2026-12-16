<#
.SYNOPSIS
    READ-ONLY. Reports directory synchronisation state for the tenant and its users.

.DESCRIPTION
    Discovery step D2. Answers the question every identity change in the project
    depends on: for each object, WHERE does the authoritative write have to happen -
    on-premises AD, or the cloud?

    This script makes no changes.

.PARAMETER OutputPath
    Folder to write the CSVs into. Created if absent.

.PARAMETER StaleSyncHours
    How old the last directory sync may be before the script flags it. Default 3.

.EXAMPLE
    Connect-MgGraph -Scopes 'User.Read.All','Organization.Read.All','Directory.Read.All'
    .\Get-DirSyncStatus.ps1 -OutputPath $Evidence

.NOTES
    Passing result : tenant sync enablement and last sync time reported; per-user
                     breakdown of cloud-only vs synced written to CSV.
    STOP condition : last sync older than -StaleSyncHours on a tenant that is
                     supposed to be syncing - every later read may be stale.
    STOP condition : in-scope objects are a mix of synced and cloud-only with no
                     explanation - that is the UPN cutover failure mode.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string] $OutputPath,

    [Parameter()]
    [int] $StaleSyncHours = 3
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

if (-not (Test-Path $OutputPath)) {
    New-Item -ItemType Directory -Path $OutputPath -Force | Out-Null
}

# --- Tenant-level sync state. ----------------------------------------------
$org = Get-MgOrganization -Property 'displayName,onPremisesSyncEnabled,onPremisesLastSyncDateTime,verifiedDomains'

# --- WHO AM I ACTUALLY LOOKING AT? -----------------------------------------
# Graph and Exchange Online authenticate separately. An interactive Graph
# sign-in can land on a DIFFERENT tenant than the EXO session in the same
# window - and then this report describes the wrong client, convincingly.
# A GUID means nothing to a reader, so lead with the default domain.
$defaultDomain = ($org.VerifiedDomains | Where-Object { $_.IsDefault }).Name

Write-Host "`n--- Session identity ---" -ForegroundColor Cyan
Write-Host ("Graph tenant : {0}" -f $org.DisplayName)  -ForegroundColor Cyan
Write-Host ("Default domain: {0}" -f $defaultDomain)   -ForegroundColor Yellow
Write-Host ("Tenant ID    : {0}" -f $ctx.TenantId)     -ForegroundColor DarkGray
Write-Host ("Signed in as : {0}" -f $ctx.Account)      -ForegroundColor Cyan

if (Get-Command Get-ConnectionInformation -ErrorAction SilentlyContinue) {
    $exo = @(Get-ConnectionInformation -ErrorAction SilentlyContinue)
    if ($exo.Count) {
        $exoTenants = @($exo | ForEach-Object { $_.TenantId } | Where-Object { $_ } | Select-Object -Unique)
        if ($exoTenants.Count -and ($exoTenants -notcontains $ctx.TenantId)) {
            Write-Warning ("STOP: Graph and Exchange Online are in DIFFERENT tenants.`n" +
                           "  Graph : {0} ({1})`n" -f $ctx.TenantId, $defaultDomain +
                           "  EXO   : {0}`n" -f ($exoTenants -join ', ') +
                           "  This report would describe a different client than your EXO session.`n" +
                           "  Disconnect-MgGraph, then Connect-MgGraph signing in with the account for this client.")
        } else {
            Write-Host 'Graph and Exchange Online agree on the tenant.' -ForegroundColor Green
        }
    } else {
        Write-Host 'No Exchange Online session in this window - Graph tenant not cross-checked.' -ForegroundColor DarkGray
    }
}

Write-Host "`nIs the default domain above the client you intend? If not, stop here." -ForegroundColor Yellow

$syncEnabled = [bool]$org.OnPremisesSyncEnabled
$lastSync    = $org.OnPremisesLastSyncDateTime

Write-Host "`n--- Tenant sync state ---" -ForegroundColor Cyan
[pscustomobject]@{
    Organization       = $org.DisplayName
    OnPremisesSync     = $syncEnabled
    LastSyncUTC        = $lastSync
    SyncAgeHours       = if ($lastSync) { [math]::Round(((Get-Date).ToUniversalTime() - $lastSync.ToUniversalTime()).TotalHours, 2) } else { $null }
} | Format-List

if ($syncEnabled -and $lastSync) {
    $ageHours = ((Get-Date).ToUniversalTime() - $lastSync.ToUniversalTime()).TotalHours
    if ($ageHours -gt $StaleSyncHours) {
        Write-Warning ("STOP: last directory sync was {0:N1} hours ago (threshold {1}). " -f $ageHours, $StaleSyncHours +
                       'Reads taken now may be stale and on-prem writes will not have landed. ' +
                       'Investigate the sync service before continuing.')
    } else {
        Write-Host ("Sync age OK: {0:N1} hours." -f $ageHours) -ForegroundColor Green
    }
} elseif ($syncEnabled) {
    Write-Warning 'Sync is enabled but no last-sync timestamp is reported. Treat all reads as suspect.'
} else {
    Write-Host 'Tenant is cloud-only. All identity writes happen in the cloud.' -ForegroundColor Green
}

# --- Verified domains: a UPN suffix cannot be set unless its domain is here. -
$org.VerifiedDomains |
    Select-Object Name, Type, @{n='IsDefault';e={$_.IsDefault}}, @{n='IsInitial';e={$_.IsInitial}} |
    Export-Csv (Join-Path $OutputPath 'verified-domains.csv') -NoTypeInformation -Encoding UTF8

Write-Host "`n--- Verified domains ---" -ForegroundColor Cyan
$org.VerifiedDomains | Select-Object Name, Type, IsDefault, IsInitial | Format-Table -AutoSize

# --- Per-user sync authority. ----------------------------------------------
Write-Host 'Reading users...' -ForegroundColor Cyan
$users = Get-MgUser -All -Property @(
    'id','displayName','userPrincipalName','mail','accountEnabled',
    'onPremisesSyncEnabled','onPremisesImmutableId','onPremisesDistinguishedName',
    'onPremisesSamAccountName','onPremisesUserPrincipalName','onPremisesLastSyncDateTime',
    'userType','createdDateTime'
)

$rows = @(foreach ($u in $users) {
    $synced = [bool]$u.OnPremisesSyncEnabled
    [pscustomobject]@{
        DisplayName           = $u.DisplayName
        UserPrincipalName     = $u.UserPrincipalName
        Mail                  = $u.Mail
        AccountEnabled        = $u.AccountEnabled
        UserType              = $u.UserType
        SyncedFromOnPrem      = $synced
        WriteAuthority        = if ($synced) { 'On-premises AD' } else { 'Cloud' }
        OnPremUPN             = $u.OnPremisesUserPrincipalName
        OnPremSamAccountName  = $u.OnPremisesSamAccountName
        OnPremDN              = $u.OnPremisesDistinguishedName
        ImmutableId           = $u.OnPremisesImmutableId
        OnPremLastSyncUTC     = $u.OnPremisesLastSyncDateTime
        CreatedUTC            = $u.CreatedDateTime
        # A synced user whose cloud UPN differs from its on-prem UPN is a
        # cutover accident waiting to happen - flag it explicitly.
        UpnMismatchOnPrem     = if ($synced -and $u.OnPremisesUserPrincipalName) {
                                    $u.UserPrincipalName -ne $u.OnPremisesUserPrincipalName
                                } else { $false }
    }
})

$csv = Join-Path $OutputPath 'dirsync-status.csv'
$rows | Sort-Object WriteAuthority, UserPrincipalName |
    Export-Csv -Path $csv -NoTypeInformation -Encoding UTF8

Write-Host "`nWritten: $csv" -ForegroundColor Green

Write-Host "`n--- Write authority breakdown ---" -ForegroundColor Cyan
$rows | Group-Object WriteAuthority |
    Select-Object @{n='WriteAuthority';e={$_.Name}}, Count |
    Format-Table -AutoSize

$mixed = @($rows | Group-Object WriteAuthority).Count -gt 1
if ($mixed) {
    Write-Warning ('Mixed write authority in this tenant. Every identity change must ' +
                   'be routed to the correct side per object - see runbooks/03-identity-upn-cutover.md. ' +
                   'Confirm the reason for the split before designing the cutover.')
}

$mismatch = @($rows | Where-Object { $_.UpnMismatchOnPrem })
if ($mismatch.Count) {
    Write-Warning ("{0} synced user(s) have a cloud UPN that differs from their on-prem UPN." -f $mismatch.Count)
    $mismatch | Select-Object DisplayName, UserPrincipalName, OnPremUPN | Format-Table -AutoSize
    $mismatch | Export-Csv (Join-Path $OutputPath 'upn-mismatch-onprem.csv') -NoTypeInformation -Encoding UTF8
}
