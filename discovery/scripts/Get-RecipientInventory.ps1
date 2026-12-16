<#
.SYNOPSIS
    READ-ONLY. Inventories every recipient in one Exchange Online tenant.

.DESCRIPTION
    Discovery step D1. Produces the recipient baseline used for collision
    detection between source and target tenants.

    This script makes no changes. It is safe to run at any time, including
    during a live migration.

.PARAMETER Prefix
    The cmdlet prefix of the EXO session to query ('Src' or 'Tgt'), per
    reference/connecting.md. Pass an empty string for an unprefixed session.

.PARAMETER OutputPath
    Folder to write the CSV into. Created if absent.

.EXAMPLE
    .\Get-RecipientInventory.ps1 -Prefix Src -OutputPath $Evidence

.NOTES
    Passing result : one CSV per tenant; console Total matches what the tenant
                     admin believes they have.
    STOP condition : count differs materially from the stated figure - the gap
                     is the project, find out what it is before designing.
#>
[CmdletBinding()]
param(
    [Parameter()]
    [AllowEmptyString()]
    [string] $Prefix = '',

    [Parameter(Mandatory)]
    [string] $OutputPath,

    [Parameter()]
    [string] $Label
)

$ErrorActionPreference = 'Stop'

function Resolve-PrefixedCommand {
    param([string] $Noun, [string] $Verb = 'Get')
    $name = '{0}-{1}{2}' -f $Verb, $Prefix, $Noun
    $cmd  = Get-Command -Name $name -ErrorAction SilentlyContinue
    if (-not $cmd) {
        throw "Cmdlet '$name' not found. Is the '$Prefix' session connected? See reference/connecting.md."
    }
    $cmd
}

$getRecipient = Resolve-PrefixedCommand -Noun 'Recipient'
$getOrgConfig = Resolve-PrefixedCommand -Noun 'OrganizationConfig'

# --- Confirm which tenant we are actually reading. -------------------------
$org = & $getOrgConfig
Write-Host ("Tenant  : {0}" -f $org.Name) -ForegroundColor Cyan
Write-Host ("Prefix  : {0}" -f $(if ($Prefix) { $Prefix } else { '(none)' })) -ForegroundColor Cyan

if (-not (Test-Path $OutputPath)) {
    New-Item -ItemType Directory -Path $OutputPath -Force | Out-Null
}

# File-name label. Explicit -Label wins, then the session prefix, then 'default'.
# Keeping these separate matters: an unprefixed session is legitimate, and
# every downstream command has to be able to predict the filename.
$label = if ($Label) { $Label } elseif ($Prefix) { $Prefix } else { 'default' }
Write-Host ("File label: {0}  (files will be named *-{0}.csv)" -f $label) -ForegroundColor Cyan
$csv   = Join-Path $OutputPath "recipients-$label.csv"

Write-Host 'Reading recipients...' -ForegroundColor Cyan
$recipients = & $getRecipient -ResultSize Unlimited

$rows = @(foreach ($r in $recipients) {
    [pscustomobject]@{
        DisplayName          = $r.DisplayName
        Alias                = $r.Alias
        PrimarySmtpAddress   = [string]$r.PrimarySmtpAddress
        RecipientType        = $r.RecipientType
        RecipientTypeDetails = $r.RecipientTypeDetails
        ExternalEmailAddress = [string]$r.ExternalEmailAddress
        IsDirSynced          = $r.IsDirSynced
        WhenCreatedUTC       = $r.WhenCreatedUTC
        WhenChangedUTC       = $r.WhenChangedUTC
        HiddenFromGAL        = $r.HiddenFromAddressListsEnabled
        EmailAddresses       = ($r.EmailAddresses -join ';')
        Guid                 = $r.Guid
        Tenant               = $org.Name
    }
})

$rows | Sort-Object RecipientTypeDetails, PrimarySmtpAddress |
    Export-Csv -Path $csv -NoTypeInformation -Encoding UTF8

# --- Summary the operator reads before moving on. --------------------------
Write-Host "`nWritten: $csv" -ForegroundColor Green
Write-Host "`nBy recipient type:" -ForegroundColor Cyan
$rows | Group-Object RecipientTypeDetails |
    Sort-Object Count -Descending |
    Select-Object @{n='RecipientTypeDetails';e={$_.Name}}, Count |
    Format-Table -AutoSize

Write-Host ("Total: {0}" -f $rows.Count) -ForegroundColor Yellow

# Objects already carrying an ExchangeGuid in a target tenant are pre-staged -
# or wrongly staged. Surface them now, not at batch time.
$staged = $rows | Where-Object { $_.RecipientTypeDetails -eq 'MailUser' -and $_.ExternalEmailAddress }
if ($staged) {
    Write-Host ("`nMailUser objects with an external address: {0}" -f @($staged).Count) -ForegroundColor Yellow
    Write-Host 'If this is the target tenant, confirm each one was staged deliberately.' -ForegroundColor Yellow
}
