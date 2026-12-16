<#
.SYNOPSIS
    READ-ONLY. Inventories UPNs, primary SMTP addresses, proxy addresses and
    LegacyExchangeDN for every mailbox-bearing recipient in one tenant.

.DESCRIPTION
    Discovery step D3. Three things come out of this that later steps depend on:

      1. UPN vs primary SMTP mismatches. Legal, common, and the most reliable
         source of confusion during cutover - they are two values needing two
         separate writes.
      2. Whether the target delivery domain is stamped on every mailbox. A hybrid
         move will not complete without it.
      3. LegacyExchangeDN, needed as an X500 proxy on the target so replies to
         old mail and cached Outlook entries keep resolving.

    This script makes no changes.

.PARAMETER Prefix
    Cmdlet prefix of the EXO session to query ('Src' or 'Tgt'). Empty for unprefixed.

.PARAMETER OutputPath
    Folder to write the CSV into. Created if absent.

.PARAMETER Label
    Suffix for the output filenames. Defaults to -Prefix, or 'default' when the
    session is unprefixed. Set it explicitly so downstream commands can predict
    the filename regardless of how you connected - an unprefixed session is
    legitimate and still needs a meaningful label.

.PARAMETER TargetDeliveryDomain
    Optional, and always a '*.mail.onmicrosoft.com' routing domain - NOT the
    organisation's primary SMTP domain. Both hybrid and cross-tenant moves route
    on the target tenant's '<tenant>.mail.onmicrosoft.com'. When supplied, the
    script reports which recipients are missing it as a proxy address, and warns
    if the value does not look like a routing domain.

.PARAMETER IncludeSystemRecipients
    Include Exchange's own plumbing (Discovery, arbitration, audit, public
    folder and scheduling mailboxes) in the checks. Off by default: they are
    never migration scope, and left in they are the loudest thing in the output.

.EXAMPLE
    .\Get-UpnInventory.ps1 -Prefix Src -OutputPath $Evidence -TargetDeliveryDomain 'contoso.mail.onmicrosoft.com'

.NOTES
    Passing result : CSV with UPN, primary SMTP, all proxies, LegacyExchangeDN,
                     and a UpnMatchesSmtp flag per user.
    STOP condition : any mailbox missing the target delivery domain when the move
                     is hybrid - it will move and then fail to complete, or
                     complete and stop receiving mail.
#>
[CmdletBinding()]
param(
    [Parameter()]
    [AllowEmptyString()]
    [string] $Prefix = '',

    [Parameter(Mandatory)]
    [string] $OutputPath,

    [Parameter()]
    [string] $Label,

    [Parameter()]
    [string] $TargetDeliveryDomain,

    [Parameter()]
    [switch] $IncludeSystemRecipients
)

$ErrorActionPreference = 'Stop'

# Recipient types that exist for Exchange's own plumbing. Never migration
# scope, and they dominate the output of a small tenant: on a live hybrid run
# the single object reported as "missing its routing address" was the Discovery
# Search Mailbox, while 24 real mail users went unreported.
$script:SystemRecipientTypes = @(
    'DiscoveryMailbox'
    'ArbitrationMailbox'
    'AuditLogMailbox'
    'PublicFolderMailbox'
    'SchedulingMailbox'
    'MonitoringMailbox'
    'SupervisoryReviewPolicyMailbox'
)

function Resolve-PrefixedCommand {
    param([string] $Noun, [string] $Verb = 'Get')
    $name = '{0}-{1}{2}' -f $Verb, $Prefix, $Noun
    $cmd = Get-Command -Name $name -ErrorAction SilentlyContinue
    if (-not $cmd) {
        throw "Cmdlet '$name' not found. Is the '$Prefix' session connected? See reference/connecting.md."
    }
    $cmd
}

$getMailbox  = Resolve-PrefixedCommand -Noun 'Mailbox'
$getMailUser = Resolve-PrefixedCommand -Noun 'MailUser'
$getOrg      = Resolve-PrefixedCommand -Noun 'OrganizationConfig'

$org = & $getOrg
Write-Host ("Tenant: {0}" -f $org.Name) -ForegroundColor Cyan

# A target delivery domain that is not a routing domain is almost always the
# organisation's primary SMTP domain entered by mistake. Every recipient
# already carries that, so the gate below would pass on everything and prove
# nothing. Warn, do not block - an unusual tenant is still the engineer's call.
if ($TargetDeliveryDomain -and $TargetDeliveryDomain -notmatch '\.mail\.onmicrosoft\.com$') {
    Write-Warning ("-TargetDeliveryDomain is '{0}', which is not a *.mail.onmicrosoft.com routing domain. " -f $TargetDeliveryDomain +
                   'Hybrid and cross-tenant moves both route on the target tenant routing domain, not the primary SMTP domain. ' +
                   'If you meant the primary domain, the check below will pass on every object and tell you nothing. ' +
                   'Read the right one: Get-AcceptedDomain | Where-Object { $_.DomainName -like "*.mail.onmicrosoft.com" }')
}

if (-not (Test-Path $OutputPath)) {
    New-Item -ItemType Directory -Path $OutputPath -Force | Out-Null
}

# File-name label. Explicit -Label wins, then the session prefix, then 'default'.
# Keeping these separate matters: an unprefixed session is legitimate, and
# every downstream command has to be able to predict the filename.
$label = if ($Label) { $Label } elseif ($Prefix) { $Prefix } else { 'default' }
Write-Host ("File label: {0}  (files will be named *-{0}.csv)" -f $label) -ForegroundColor Cyan

Write-Host 'Reading mailboxes...' -ForegroundColor Cyan
$mailboxes = & $getMailbox -ResultSize Unlimited

Write-Host 'Reading mail users...' -ForegroundColor Cyan
$mailUsers = & $getMailUser -ResultSize Unlimited -ErrorAction SilentlyContinue

function ConvertTo-UpnRow {
    param($Object, [string] $Kind)

    $addresses = @($Object.EmailAddresses)
    $addrText  = ($addresses -join ';')
    $smtp      = [string]$Object.PrimarySmtpAddress
    $upn       = [string]$Object.UserPrincipalName
    $x500      = ($addresses | Where-Object { $_ -like 'X500:*' }) -join ';'
    $rtd       = [string]$Object.RecipientTypeDetails

    [pscustomobject]@{
        Kind                 = $Kind
        DisplayName          = $Object.DisplayName
        Alias                = $Object.Alias
        UserPrincipalName    = $upn
        PrimarySmtpAddress   = $smtp
        UpnMatchesSmtp       = ($upn -and $smtp -and ($upn -ieq $smtp))
        UpnDomain            = if ($upn -match '@') { $upn.Split('@')[-1] } else { $null }
        SmtpDomain           = if ($smtp -match '@') { $smtp.Split('@')[-1] } else { $null }
        SmtpAliasCount       = @($addresses | Where-Object { $_ -clike 'smtp:*' }).Count
        # Uppercase SMTP: is the PRIMARY. More than one is an invalid object that
        # Set-Mailbox refuses to edit; it needs Set-ADUser -Replace on-prem.
        PrimarySmtpCount     = @($addresses | Where-Object { $_ -clike 'SMTP:*' }).Count
        EmailAddresses       = $addrText
        X500Addresses        = $x500
        LegacyExchangeDN     = $Object.LegacyExchangeDN
        ExternalEmailAddress = [string]$Object.ExternalEmailAddress
        RecipientTypeDetails = $Object.RecipientTypeDetails
        IsDirSynced          = $Object.IsDirSynced
        HiddenFromGAL        = $Object.HiddenFromAddressListsEnabled
        IsSystemRecipient    = ($script:SystemRecipientTypes -contains $rtd)
        # Pre-computed so the CSV answers the gate without re-deriving it.
        HasTargetDeliveryDomain = if ($TargetDeliveryDomain) {
                                      [bool]($addrText -match [regex]::Escape($TargetDeliveryDomain))
                                  } else { $null }
    }
}

$rows = @()
$rows += foreach ($m in $mailboxes) { ConvertTo-UpnRow -Object $m -Kind 'Mailbox' }
$rows += foreach ($m in $mailUsers) { ConvertTo-UpnRow -Object $m -Kind 'MailUser' }

$csv = Join-Path $OutputPath "upn-inventory-$label.csv"
$rows | Sort-Object Kind, PrimarySmtpAddress |
    Export-Csv -Path $csv -NoTypeInformation -Encoding UTF8

Write-Host "`nWritten: $csv" -ForegroundColor Green

# --- Scope the checks. -----------------------------------------------------
# MailUser rows are in scope, and that is not cosmetic. Before a hybrid move
# the mailboxes are on-prem; in the cloud they are MailUser objects mirroring
# them, carrying the synced proxy addresses. Cross-tenant is the same shape in
# reverse - the staged target objects are MEUs, not mailboxes. Filtering these
# checks to Kind -eq 'Mailbox' collected every mail user into the CSV and then
# excluded every one of them from every gate.
$sysRows = @($rows | Where-Object { $_.IsSystemRecipient })
$scoped  = if ($IncludeSystemRecipients) { @($rows) } else { @($rows | Where-Object { -not $_.IsSystemRecipient }) }

Write-Host "`n--- In scope ---" -ForegroundColor Cyan
Write-Host ("Rows read: {0}    in scope: {1}    system recipients excluded: {2}" -f
    @($rows).Count, $scoped.Count, $(if ($IncludeSystemRecipients) { 0 } else { $sysRows.Count })) -ForegroundColor Gray
foreach ($k in @($scoped | Group-Object Kind | Sort-Object Name)) {
    Write-Host ("  {0,-10} {1}" -f $k.Name, $k.Count) -ForegroundColor Gray
}

# --- Are you connected to the side the mailboxes are on? -------------------
# A pass-shaped result from the empty side of a hybrid is the most expensive
# thing this script can print, so say it rather than leaving the engineer to
# notice the denominator.
$mbxCount = @($scoped | Where-Object { $_.Kind -eq 'Mailbox' }).Count
$muCount  = @($scoped | Where-Object { $_.Kind -eq 'MailUser' }).Count
if ($muCount -gt 0 -and $mbxCount -lt ($muCount / 4)) {
    Write-Warning ("This session holds {0} mailbox(es) and {1} mail user(s). " -f $mbxCount, $muCount +
                   'That is the normal shape of a hybrid tenant BEFORE any move - the mailboxes are on-prem and the ' +
                   'cloud holds mail users mirroring them. The address checks below are still valid here, because a ' +
                   'mail user carries the synced proxy addresses. Per-mailbox reads are NOT: size, item count, folder ' +
                   'counts, permissions, delegation and mobile devices must be run from on-prem EMS, or they return ' +
                   'almost nothing and read as a pass. See reference/module-setup.md, ' +
                   '"Which steps need which session".')
}

# --- UPN vs SMTP mismatch. -------------------------------------------------
$mismatch = @($scoped | Where-Object { -not $_.UpnMatchesSmtp -and $_.UserPrincipalName })
Write-Host "`n--- UPN vs primary SMTP ---" -ForegroundColor Cyan
Write-Host ("Recipients where UPN and primary SMTP differ: {0} of {1}" -f $mismatch.Count, $scoped.Count) -ForegroundColor $(if ($mismatch.Count) { 'Yellow' } else { 'Green' })

if ($mismatch.Count) {
    $mismatch | Group-Object Kind | ForEach-Object { Write-Host ("  {0,-10} {1}" -f $_.Name, $_.Count) -ForegroundColor Yellow }
    $mismatch | Select-Object Kind, DisplayName, UserPrincipalName, PrimarySmtpAddress |
        Export-Csv (Join-Path $OutputPath "upn-smtp-mismatch-$label.csv") -NoTypeInformation -Encoding UTF8
    Write-Host 'These are TWO values needing TWO writes at cutover. See runbooks/03-identity-upn-cutover.md.' -ForegroundColor Yellow
}

# --- Missing X500 source. --------------------------------------------------
$noLegacyDn = @($scoped | Where-Object { -not $_.LegacyExchangeDN })
if ($noLegacyDn.Count) {
    Write-Warning ("{0} recipient(s) have no LegacyExchangeDN. Replies to historic mail will NDR after the move." -f $noLegacyDn.Count)
}

# --- Multi-primary objects: invalid, and Set-Mailbox will not fix them. -----
$multiPrimary = @($scoped | Where-Object { $_.PrimarySmtpCount -ne 1 })
if ($multiPrimary.Count) {
    Write-Warning ("STOP: {0} object(s) do not have exactly one primary (uppercase SMTP:) address. " -f $multiPrimary.Count +
                   'These are invalid objects. Exchange refuses to edit them through Set-Mailbox; ' +
                   'they need Set-ADUser -Replace on-prem. See discovery/00-discovery-checklist.md D3.')
    $multiPrimary | Select-Object DisplayName, PrimarySmtpAddress, PrimarySmtpCount |
        Format-Table -AutoSize
    $multiPrimary | Export-Csv (Join-Path $OutputPath "multi-primary-smtp-$label.csv") -NoTypeInformation -Encoding UTF8
}

# --- Target delivery domain check (hybrid pre-flight). ---------------------
if ($TargetDeliveryDomain) {
    Write-Host "`n--- Target delivery domain: $TargetDeliveryDomain ---" -ForegroundColor Cyan

    $missing = @($scoped | Where-Object { -not $_.HasTargetDeliveryDomain })

    Write-Host ("Carrying the routing address: {0} of {1}" -f ($scoped.Count - $missing.Count), $scoped.Count) -ForegroundColor Gray

    if ($missing.Count) {
        $out = Join-Path $OutputPath 'missing-routing-address.csv'
        $missing | Select-Object Kind, DisplayName, UserPrincipalName, PrimarySmtpAddress, RecipientTypeDetails, IsDirSynced, EmailAddresses |
            Export-Csv -Path $out -NoTypeInformation -Encoding UTF8

        Write-Warning ("STOP: {0} recipient(s) are missing the routing address. Written to {1}. " -f $missing.Count, $out +
                       'Fix the email address policy before starting any move - see runbooks/02-hybrid-mailbox-move.md step H2.')
        $missing | Group-Object Kind | ForEach-Object { Write-Host ("  {0,-10} {1}" -f $_.Name, $_.Count) -ForegroundColor Yellow }
        $missing | Select-Object Kind, DisplayName, PrimarySmtpAddress -First 20 | Format-Table -AutoSize
    } else {
        Write-Host 'Every in-scope recipient carries the target delivery domain. Routing gate PASSED.' -ForegroundColor Green
    }
}
