<#
.SYNOPSIS
    READ-ONLY. Captures type, GUIDs, size, item count and hold state for every
    mailbox in one tenant.

.DESCRIPTION
    Discovery step D5. This is THE baseline file for the whole project. Runbook 01
    step X4, runbook 02 step H6, runbook 05, and the post-migration verification
    checklist all compare against it. If you generate nothing else in discovery,
    generate this.

    ExchangeGuid and ArchiveGuid are the values that must be stamped on a target
    mail-enabled user for a cross-tenant move. Item count and size are the
    authoritative identity signals used to tell live mailboxes from accidental
    ones - see discovery/know-your-objects.md.

    This script makes no changes.

.PARAMETER Prefix
    Cmdlet prefix of the EXO session to query ('Src' or 'Tgt'). Empty for unprefixed.

.PARAMETER OutputPath
    Folder to write the CSV into. Created if absent.

.PARAMETER IncludeFolderCounts
    Also walk every folder per mailbox for an exact item total. Much slower, and
    the number that matters most when identifying an accidental mailbox. Use it
    on the in-scope set, not on a whole large tenant.

.PARAMETER Identity
    Optional. Limit to specific mailboxes rather than the whole tenant.

.EXAMPLE
    .\Get-MailboxProfile.ps1 -Prefix Src -OutputPath $Evidence

.EXAMPLE
    .\Get-MailboxProfile.ps1 -Prefix Tgt -OutputPath $Evidence -Identity 'user@contoso.com' -IncludeFolderCounts

.NOTES
    Passing result : CSV with RecipientTypeDetails, ExchangeGuid, ArchiveGuid,
                     ItemCount, TotalItemSize, hold flags and IsDirSynced per mailbox.
    STOP condition : any in-scope mailbox has an empty ExchangeGuid - a
                     cross-tenant move cannot be staged without it.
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
    [switch] $IncludeFolderCounts,

    [Parameter()]
    [string[]] $Identity
)

$ErrorActionPreference = 'Stop'

function Resolve-PrefixedCommand {
    param([string] $Noun, [string] $Verb = 'Get')
    $name = '{0}-{1}{2}' -f $Verb, $Prefix, $Noun
    $cmd = Get-Command -Name $name -ErrorAction SilentlyContinue
    if (-not $cmd) {
        throw "Cmdlet '$name' not found. Is the '$Prefix' session connected? See reference/connecting.md."
    }
    $cmd
}

$getMailbox    = Resolve-PrefixedCommand -Noun 'Mailbox'
$getMbxStats   = Resolve-PrefixedCommand -Noun 'MailboxStatistics'
$getFolderStat = Resolve-PrefixedCommand -Noun 'MailboxFolderStatistics'
$getOrg        = Resolve-PrefixedCommand -Noun 'OrganizationConfig'

$org = & $getOrg
Write-Host ("Tenant: {0}" -f $org.Name) -ForegroundColor Cyan

if (-not (Test-Path $OutputPath)) {
    New-Item -ItemType Directory -Path $OutputPath -Force | Out-Null
}

# File-name label. Explicit -Label wins, then the session prefix, then 'default'.
# Keeping these separate matters: an unprefixed session is legitimate, and
# every downstream command has to be able to predict the filename.
$label = if ($Label) { $Label } elseif ($Prefix) { $Prefix } else { 'default' }
Write-Host ("File label: {0}  (files will be named *-{0}.csv)" -f $label) -ForegroundColor Cyan

Write-Host 'Reading mailboxes...' -ForegroundColor Cyan
$mailboxes = if ($Identity) {
    foreach ($id in $Identity) { & $getMailbox -Identity $id -ErrorAction Stop }
} else {
    & $getMailbox -ResultSize Unlimited
}

function ConvertTo-Bytes {
    param($Size)
    if (-not $Size) { return 0 }
    $s = [string]$Size
    if ($s -match '\(([\d,]+)\s+bytes\)') {
        return [int64]($Matches[1] -replace ',', '')
    }
    0
}

$total = @($mailboxes).Count
$i     = 0

$rows = @(foreach ($m in $mailboxes) {
    $i++
    Write-Progress -Activity 'Profiling mailboxes' -Status $m.PrimarySmtpAddress `
                   -PercentComplete (($i / [math]::Max($total,1)) * 100)

    $s = & $getMbxStats -Identity $m.Identity -ErrorAction SilentlyContinue

    $bytes   = ConvertTo-Bytes $s.TotalItemSize
    $delBytes = ConvertTo-Bytes $s.TotalDeletedItemSize

    $folderItems = $null
    $folderCount = $null
    if ($IncludeFolderCounts) {
        $folders = & $getFolderStat -Identity $m.Identity -FolderScope All -ErrorAction SilentlyContinue
        if ($folders) {
            $folderItems = ($folders | Measure-Object -Property ItemsInFolder -Sum).Sum
            $folderCount = @($folders).Count
        }
    }

    $hasArchive = $m.ArchiveGuid -and
                  $m.ArchiveGuid -ne [guid]::Empty -and
                  $m.ArchiveGuid.ToString() -ne '00000000-0000-0000-0000-000000000000'

    [pscustomobject]@{
        DisplayName           = $m.DisplayName
        Alias                 = $m.Alias
        UserPrincipalName     = [string]$m.UserPrincipalName
        PrimarySmtpAddress    = [string]$m.PrimarySmtpAddress
        RecipientTypeDetails  = $m.RecipientTypeDetails

        # --- The values a cross-tenant stage must reproduce exactly. ---
        ExchangeGuid          = [string]$m.ExchangeGuid
        ArchiveGuid           = [string]$m.ArchiveGuid
        HasArchive            = $hasArchive
        ArchiveState          = $m.ArchiveState
        LegacyExchangeDN      = $m.LegacyExchangeDN

        # --- The authoritative identity signals. ---
        ItemCount             = $s.ItemCount
        DeletedItemCount      = $s.DeletedItemCount
        TotalItemSize         = [string]$s.TotalItemSize
        SizeGB                = [math]::Round($bytes / 1GB, 3)
        DeletedSizeGB         = [math]::Round($delBytes / 1GB, 3)
        FolderItemTotal       = $folderItems
        FolderCount           = $folderCount

        # --- Weak signal. Recorded for completeness; do not decide on it. ---
        LastLogonTime         = $s.LastLogonTime

        # --- Preserve vs destroy fork (licensing L4). ---
        LitigationHoldEnabled = $m.LitigationHoldEnabled
        InPlaceHolds          = ($m.InPlaceHolds -join ';')
        RetentionPolicy       = $m.RetentionPolicy
        ComplianceTagHold     = $m.ComplianceTagHoldApplied
        DelayHoldApplied      = $m.DelayHoldApplied

        ProhibitSendQuota     = [string]$m.ProhibitSendQuota
        IsDirSynced           = $m.IsDirSynced
        WhenCreatedUTC        = $m.WhenCreatedUTC
        WhenMailboxCreated    = $m.WhenMailboxCreated
        EmailAddresses        = ($m.EmailAddresses -join ';')
        Tenant                = $org.Name
    }
})
Write-Progress -Activity 'Profiling mailboxes' -Completed

$csv = Join-Path $OutputPath "mailbox-profile-$label.csv"
$rows | Sort-Object SizeGB -Descending |
    Export-Csv -Path $csv -NoTypeInformation -Encoding UTF8

Write-Host "`nWritten: $csv" -ForegroundColor Green

# --- Summary the cutover window is sized from. -----------------------------
Write-Host "`n--- Profile summary ---" -ForegroundColor Cyan
[pscustomobject]@{
    Mailboxes    = $rows.Count
    TotalGB      = [math]::Round(($rows.SizeGB | Measure-Object -Sum).Sum, 1)
    LargestGB    = [math]::Round(($rows.SizeGB | Measure-Object -Maximum).Maximum, 1)
    Over50GB     = @($rows | Where-Object { $_.SizeGB -gt 50 }).Count
    Over100GB    = @($rows | Where-Object { $_.SizeGB -gt 100 }).Count
    WithArchive  = @($rows | Where-Object { $_.HasArchive }).Count
    OnHold       = @($rows | Where-Object { $_.LitigationHoldEnabled -eq $true -or $_.InPlaceHolds }).Count
    TotalItems   = ($rows.ItemCount | Measure-Object -Sum).Sum
} | Format-List

Write-Host '--- By type ---' -ForegroundColor Cyan
$rows | Group-Object RecipientTypeDetails |
    Select-Object @{n='Type';e={$_.Name}}, Count | Format-Table -AutoSize

# --- STOP conditions. ------------------------------------------------------
$noGuid = @($rows | Where-Object { -not $_.ExchangeGuid -or $_.ExchangeGuid -eq '00000000-0000-0000-0000-000000000000' })
if ($noGuid.Count) {
    Write-Warning ("STOP: {0} mailbox(es) have no ExchangeGuid. A cross-tenant move cannot be staged for these." -f $noGuid.Count)
    $noGuid | Select-Object DisplayName, PrimarySmtpAddress | Format-Table -AutoSize
}

$big = @($rows | Where-Object { $_.SizeGB -gt 100 })
if ($big.Count) {
    Write-Warning ("{0} mailbox(es) exceed 100 GB. These take far longer than a standard schedule assumes - sync them early." -f $big.Count)
    $big | Select-Object DisplayName, PrimarySmtpAddress, SizeGB, ItemCount | Format-Table -AutoSize
}

$archiveNoGuid = @($rows | Where-Object { $_.ArchiveState -eq 'Local' -and -not $_.HasArchive })
if ($archiveNoGuid.Count) {
    Write-Warning ("{0} mailbox(es) report an archive state but no ArchiveGuid. Investigate before staging." -f $archiveNoGuid.Count)
}
