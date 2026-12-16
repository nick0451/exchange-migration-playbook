<#
.SYNOPSIS
    One-time: store the on-premises Exchange credential so Connect-Lab.ps1 can
    run without prompting.

.DESCRIPTION
    Writes a DPAPI-encrypted PSCredential via Export-CliXml. The file can only be
    decrypted by the SAME Windows user on the SAME machine - copying it elsewhere
    yields nothing usable.

    It is written to %LOCALAPPDATA%, deliberately NOT the repo and NOT Documents,
    because Documents is frequently OneDrive-synced on Windows 11 and an
    encrypted credential has no business leaving the machine.

    Run once. Re-run only when the password changes.

.PARAMETER Name
    Credential slot. 'OnPrem' is what Connect-Lab.ps1 looks for by default.

.PARAMETER Force
    Overwrite an existing stored credential without asking.

.EXAMPLE
    .\Save-LabCredential.ps1
    # Prompts for LAB\svc-migration and stores it.

.NOTES
    The account needs Exchange "Recipient Management" for the move and
    provisioning runbooks, or "View-Only Organization Management" if you only
    intend to run discovery. Domain Admin is not required and is worth avoiding
    even in a lab - the runbooks are written against least privilege and the lab
    should prove that is sufficient.
#>
[CmdletBinding()]
param(
    [Parameter()]
    [string] $Name = 'OnPrem',

    [Parameter()]
    [switch] $Force
)

$ErrorActionPreference = 'Stop'

$store = Join-Path $env:LOCALAPPDATA 'ExchangeMigrationLab'
if (-not (Test-Path $store)) {
    New-Item -ItemType Directory -Path $store -Force | Out-Null
}

$path = Join-Path $store "$Name.cred.xml"

if ((Test-Path $path) -and -not $Force) {
    $existing = Import-Clixml $path
    Write-Host "A credential is already stored for '$Name':" -ForegroundColor Yellow
    Write-Host ("  User : {0}" -f $existing.UserName)
    Write-Host ("  Path : {0}" -f $path)
    Write-Host "Re-run with -Force to replace it." -ForegroundColor Yellow
    return
}

Write-Host "Storing credential slot '$Name'." -ForegroundColor Cyan
Write-Host "Enter it as DOMAIN\username (NetBIOS) or user@domain (UPN)." -ForegroundColor Cyan

$cred = Get-Credential -Message "On-premises Exchange account for lab slot '$Name'"
if (-not $cred) { throw 'Cancelled - nothing stored.' }

$cred | Export-Clixml -Path $path

# Prove it round-trips before telling anyone it worked.
$check = Import-Clixml $path
if ($check.UserName -ne $cred.UserName) {
    throw "Stored credential did not round-trip correctly. Expected $($cred.UserName), got $($check.UserName)."
}

Write-Host "`nStored." -ForegroundColor Green
[pscustomobject]@{
    Slot       = $Name
    UserName   = $check.UserName
    Path       = $path
    Protection = 'DPAPI - this Windows user, this machine only'
} | Format-List

Write-Host 'Connect-Lab.ps1 will now run without prompting.' -ForegroundColor Green
