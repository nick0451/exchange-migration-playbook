<#
.SYNOPSIS
    Establishes every session the lab needs, non-interactively, in one call.

.DESCRIPTION
    Designed for a caller whose PowerShell process does NOT persist between
    invocations - each run re-establishes from scratch, with no prompts:

      * on-premises Exchange  -> Get-OnPrem* cmdlets (reuses a disconnected
                                 session where possible, which is much faster
                                 than building a new one)
      * Exchange Online       -> unprefixed Get-Mailbox etc. (certificate auth)
      * Microsoft Graph       -> certificate auth

    Dot-source it at the top of any working script:

        . "$PSScriptRoot\..\lab\Connect-Lab.ps1" -Mode Hybrid

    Every connection is verified before the script returns. It prints which
    organisation each session actually landed in, because "correct command,
    wrong tenant" is its own failure mode (F34) and the only guard against it is
    reading the org back every time.

.PARAMETER Mode
    Hybrid      - on-prem + one EXO tenant (runbooks 02, 03, 04, 06)
    CrossTenant - Src + Tgt EXO tenants (runbooks 01, 05)
    Cloud       - EXO + Graph only, no on-prem
    OnPrem      - on-premises only

.PARAMETER ConfigPath
    Defaults to lab.config.psd1 beside this script.

.PARAMETER Force
    Tear down existing sessions and rebuild rather than reusing.

.PARAMETER Quiet
    Suppress the banner. Verification still runs; failures still throw.

.EXAMPLE
    .\Connect-Lab.ps1 -Mode Hybrid

.NOTES
    Returns a summary object describing what connected.
    Throws on any verification failure - a half-connected lab is worse than no
    connection, because commands silently hit the wrong place.
#>
[CmdletBinding()]
param(
    [Parameter()]
    [ValidateSet('Hybrid','CrossTenant','Cloud','OnPrem')]
    [string] $Mode = 'Hybrid',

    [Parameter()]
    [string] $ConfigPath,

    [Parameter()]
    [switch] $Force,

    [Parameter()]
    [switch] $Quiet
)

$ErrorActionPreference = 'Stop'

function Write-LabHost {
    param([string] $Message, [string] $Colour = 'Gray')
    if (-not $Quiet) { Write-Host $Message -ForegroundColor $Colour }
}

# ---------------------------------------------------------------------------
# Config
# ---------------------------------------------------------------------------
if (-not $ConfigPath) {
    $ConfigPath = Join-Path $PSScriptRoot 'lab.config.psd1'
}
if (-not (Test-Path $ConfigPath)) {
    $example = Join-Path $PSScriptRoot 'lab.config.example.psd1'
    if (Test-Path $example) {
        throw ("Config not found: $ConfigPath`n" +
               "  Copy the template and fill it in:`n" +
               "    Copy-Item '$example' '$ConfigPath'`n" +
               "  lab.config.psd1 is gitignored on purpose - it carries tenant and app IDs.")
    }
    throw "Config not found: $ConfigPath"
}

$cfg = Import-PowerShellDataFile -Path $ConfigPath

function Assert-NoPlaceholder {
    param([hashtable] $Section, [string] $Label, [string[]] $Keys)
    foreach ($k in $Keys) {
        $v = [string]$Section[$k]
        if ($v -match 'CHANGEME' -or [string]::IsNullOrWhiteSpace($v)) {
            throw "lab.config.psd1 -> $Label.$k is still a placeholder ('$v'). Fill it in before connecting."
        }
    }
}

# ---------------------------------------------------------------------------
# Module check - fail with the fix, not a cryptic cmdlet-not-found
# ---------------------------------------------------------------------------
function Assert-Module {
    param([string] $Name, [version] $Minimum)
    $m = Get-Module -ListAvailable -Name $Name |
         Sort-Object Version -Descending | Select-Object -First 1
    if (-not $m) {
        throw "Module '$Name' is not installed. Run: Install-Module $Name -Scope CurrentUser -Force"
    }
    if ($Minimum -and $m.Version -lt $Minimum) {
        throw "Module '$Name' is $($m.Version); $Minimum or later is required. Run: Update-Module $Name"
    }
    $m.Version
}

# ---------------------------------------------------------------------------
# On-premises Exchange
# ---------------------------------------------------------------------------
function Connect-LabOnPrem {
    param([hashtable] $O)

    Assert-NoPlaceholder -Section $O -Label 'OnPrem' -Keys @('ExchangeFqdn','DomainNetbios')

    $credPath = Join-Path $env:LOCALAPPDATA 'ExchangeMigrationLab\OnPrem.cred.xml'
    if (-not (Test-Path $credPath)) {
        throw "No stored on-prem credential. Run lab\Save-LabCredential.ps1 once, then retry."
    }
    $cred = Import-Clixml $credPath

    $uri = '{0}://{1}/PowerShell/' -f $O.Scheme, $O.ExchangeFqdn

    $session = $null

    # Reuse a disconnected session where we can - it is several seconds faster
    # and this script runs on every single invocation.
    if ($O.ReuseSession -and -not $Force) {
        try {
            $candidate = Get-PSSession -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -eq $O.SessionName }
            if ($candidate) {
                if ($candidate.State -eq 'Disconnected') {
                    $session = Connect-PSSession -Session $candidate -ErrorAction Stop
                    Write-LabHost "  on-prem : reconnected existing session" 'DarkGray'
                } elseif ($candidate.State -eq 'Opened') {
                    $session = $candidate
                    Write-LabHost "  on-prem : reusing open session" 'DarkGray'
                }
            }
        } catch {
            Write-LabHost "  on-prem : could not reuse session ($($_.Exception.Message)); building a new one" 'DarkYellow'
            $session = $null
        }
    }

    if ($Force) {
        Get-PSSession -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -eq $O.SessionName } |
            Remove-PSSession -ErrorAction SilentlyContinue
        $session = $null
    }

    if (-not $session) {
        $params = @{
            ConfigurationName = 'Microsoft.Exchange'
            ConnectionUri     = $uri
            Credential        = $cred
            Authentication    = $O.Authentication
            Name              = $O.SessionName
            ErrorAction       = 'Stop'
        }
        if ($O.Scheme -eq 'https') {
            $params['SessionOption'] = New-PSSessionOption -SkipRevocationCheck
        }
        try {
            $session = New-PSSession @params
        } catch {
            throw ("Could not open an on-premises Exchange session to {0}.`n" -f $uri) +
                  ("  Auth      : {0}`n" -f $O.Authentication) +
                  ("  Account   : {0}`n" -f $cred.UserName) +
                  ("  Error     : {0}`n" -f $_.Exception.Message) +
                  "  Check: name resolves, 80/443 reachable, and for a non-domain-joined`n" +
                  "  workstation that TrustedHosts includes this host (see lab\README.md)."
        }
    }

    Import-PSSession -Session $session -Prefix $O.Prefix -DisableNameChecking -AllowClobber |
        Out-Null

    # Verification: prove we are talking to a real Exchange org.
    $servers = & "Get-$($O.Prefix)ExchangeServer" -ErrorAction Stop
    if (-not $servers) {
        throw 'On-prem session opened but Get-ExchangeServer returned nothing. RBAC on the account?'
    }

    [pscustomobject]@{
        Component = 'OnPremExchange'
        Uri       = $uri
        Account   = $cred.UserName
        Prefix    = $O.Prefix
        Servers   = ($servers.Name -join ', ')
        Version   = ($servers | Select-Object -First 1).AdminDisplayVersion
    }
}

# ---------------------------------------------------------------------------
# Exchange Online
# ---------------------------------------------------------------------------
function Connect-LabExo {
    param([hashtable] $C, [string] $Label)

    Assert-NoPlaceholder -Section $C -Label $Label -Keys @('Organization','AppId','CertThumbprint')

    $thumb = $C.CertThumbprint
    if (-not (Test-Path "Cert:\CurrentUser\My\$thumb")) {
        throw "Certificate $thumb is not in Cert:\CurrentUser\My. Was the app registration done with a different cert?"
    }

    $params = @{
        AppId                 = $C.AppId
        CertificateThumbprint = $thumb
        Organization          = $C.Organization
        ShowBanner            = $false
        ErrorAction           = 'Stop'
    }
    if ($C.Prefix) { $params['Prefix'] = $C.Prefix }

    try {
        Connect-ExchangeOnline @params
    } catch {
        throw ("Exchange Online connection failed for {0}.`n" -f $C.Organization) +
              ("  Error: {0}`n" -f $_.Exception.Message) +
              "  Check: Exchange.ManageAsApp granted AND consented, and the service`n" +
              "  principal holds a directory role (Global Reader is enough for discovery).`n" +
              "  The permission alone resolves to nothing - see tests\tenant-setup.md T3.2."
    }

    $org = & "Get-$($C.Prefix)OrganizationConfig" -ErrorAction Stop

    [pscustomobject]@{
        Component    = "ExchangeOnline$(if ($C.Prefix) { " ($($C.Prefix))" })"
        Organization = $org.Name
        Identity     = [string]$org.Identity
        Prefix       = $(if ($C.Prefix) { $C.Prefix } else { '(none)' })
    }
}

# ---------------------------------------------------------------------------
# Microsoft Graph
# ---------------------------------------------------------------------------
function Connect-LabGraph {
    param([hashtable] $C)

    Assert-NoPlaceholder -Section $C -Label 'Cloud' -Keys @('TenantId','AppId','CertThumbprint')

    try {
        Connect-MgGraph -ClientId $C.AppId -TenantId $C.TenantId `
            -CertificateThumbprint $C.CertThumbprint -NoWelcome -ErrorAction Stop
    } catch {
        throw ("Graph connection failed.`n  Error: {0}" -f $_.Exception.Message)
    }

    $ctx = Get-MgContext
    if (-not $ctx) { throw 'Connect-MgGraph returned no context.' }

    # AuditLog.Read.All is the one that silently ruins D4 if absent.
    $needed = @('User.Read.All','Group.Read.All','Directory.Read.All','AuditLog.Read.All','Organization.Read.All','OnPremDirectorySynchronization.Read.All')
    $missing = @($needed | Where-Object { $ctx.Scopes -notcontains $_ })

    if ($missing -contains 'AuditLog.Read.All') {
        Write-Warning ('AuditLog.Read.All is NOT granted. signInActivity will be null for every user ' +
                       'and Get-SignInActivity.ps1 will STOP - correctly. Grant and consent it in the app registration.')
    }
    if ($missing.Count) {
        Write-LabHost ("  graph   : missing scopes -> {0}" -f ($missing -join ', ')) 'DarkYellow'
    }

    [pscustomobject]@{
        Component     = 'MicrosoftGraph'
        TenantId      = $ctx.TenantId
        AppName       = $ctx.AppName
        ScopeCount    = @($ctx.Scopes).Count
        MissingScopes = $(if ($missing.Count) { $missing -join ', ' } else { '(none)' })
    }
}

# ---------------------------------------------------------------------------
# Run
# ---------------------------------------------------------------------------
$started = Get-Date
$results = New-Object System.Collections.ArrayList

Write-LabHost "`nConnect-Lab  mode=$Mode" 'Cyan'

if ($Mode -in @('Hybrid','Cloud','CrossTenant')) {
    Assert-Module -Name 'ExchangeOnlineManagement' -Minimum ([version]'3.0.0') | Out-Null
    Assert-Module -Name 'Microsoft.Graph.Authentication' | Out-Null
}

switch ($Mode) {

    'OnPrem' {
        [void]$results.Add((Connect-LabOnPrem -O $cfg.OnPrem))
    }

    'Hybrid' {
        [void]$results.Add((Connect-LabOnPrem -O $cfg.OnPrem))
        [void]$results.Add((Connect-LabExo   -C $cfg.Cloud -Label 'Cloud'))
        [void]$results.Add((Connect-LabGraph -C $cfg.Cloud))
    }

    'Cloud' {
        [void]$results.Add((Connect-LabExo   -C $cfg.Cloud -Label 'Cloud'))
        [void]$results.Add((Connect-LabGraph -C $cfg.Cloud))
    }

    'CrossTenant' {
        if (-not $cfg.CrossTenant.Enabled) {
            throw 'CrossTenant.Enabled is $false in lab.config.psd1. Set it once both tenants are provisioned.'
        }
        [void]$results.Add((Connect-LabExo -C $cfg.CrossTenant.Source -Label 'CrossTenant.Source'))
        [void]$results.Add((Connect-LabExo -C $cfg.CrossTenant.Target -Label 'CrossTenant.Target'))

        # F34: two sessions that turn out to be the same tenant is the failure
        # this check exists for.
        $orgs = $results | Where-Object { $_.Component -like 'ExchangeOnline*' }
        if (@($orgs).Count -eq 2 -and $orgs[0].Organization -eq $orgs[1].Organization) {
            throw ("Src and Tgt resolved to the SAME organisation ({0}). " -f $orgs[0].Organization) +
                  'Stop and fix the config before running anything - see reference\connecting.md C2.'
        }
    }
}

if (-not $Quiet) {
    Write-Host ''
    $results | Format-List
    Write-Host ("Connected in {0:N1}s" -f ((Get-Date) - $started).TotalSeconds) -ForegroundColor Green

    $td = $cfg.Cloud.TargetDeliveryDomain
    if ($td -notmatch 'CHANGEME') {
        Write-Host ("TargetDeliveryDomain (config): {0}" -f $td) -ForegroundColor DarkGray
        Write-Host "Confirm it against Get-AcceptedDomain before using it in a move." -ForegroundColor DarkGray
    }
}

# Make the evidence folder path available to whatever dot-sourced this.
if ($cfg.EvidenceRoot -notmatch 'CHANGEME') {
    $global:Evidence = Join-Path $cfg.EvidenceRoot (Get-Date -Format 'yyyyMMdd-HHmm')
    if (-not (Test-Path $global:Evidence)) {
        New-Item -ItemType Directory -Path $global:Evidence -Force | Out-Null
    }
    Write-LabHost ("Evidence: {0}" -f $global:Evidence) 'DarkGray'
}

$global:LabConfig = $cfg
$results
