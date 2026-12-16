<#
.SYNOPSIS
    READ-ONLY. Audits cross-tenant staged mail-enabled users against their source
    mailboxes, per person, and flags identity defects.

.DESCRIPTION
    Discovery step D1b. This is the check no validator performs for you.

    Batch validation confirms the target object is a MailUser and that the X500
    addresses it needs are present. It does NOT confirm that the ExchangeGuid on
    the target belongs to the same human. Two staged MEUs can hold each other's
    GUID. Validation then fails for an unrelated reason - a missing X500 - and
    resolving it by adding whatever X500 the error names lets the batch run,
    delivering each mailbox into the other person's account.

    Never resolve a validation error by adding the value it names until the GUID
    is proven to be the right person's.

    This script makes no changes.

.PARAMETER OutputPath
    Folder to write the CSVs into. Created if absent.

.PARAMETER SourcePrefix
    Cmdlet prefix of the source EXO session. Default 'Src'.

.PARAMETER TargetPrefix
    Cmdlet prefix of the target EXO session. Default 'Tgt'.

.PARAMETER TargetDomain
    Target tenant's primary mail domain, e.g. 'target.example.com'. Used to flag MEUs
    whose primary SMTP is still in a source domain.

.PARAMETER MappingCsv
    Optional. A CSV with SourcePrimarySmtp,TargetPrimarySmtp columns, used
    instead of joining on display name. REQUIRED when display names are not
    unique - the script tells you when that is the case.

.EXAMPLE
    .\Compare-StagedIdentity.ps1 -OutputPath $Evidence -TargetDomain 'target.example.com'

.EXAMPLE
    .\Compare-StagedIdentity.ps1 -OutputPath $Evidence -MappingCsv .\people.csv

.NOTES
    Passing result : every row Flags = 'OK', or every flag explained and assigned.
    STOP condition : any GUID-MISMATCH or GUID-FOREIGN. Correct from a fresh read
                     of the source Get-Mailbox, in writing, before touching X500.
    STOP condition : any DUPLICATE-DISPLAYNAME. The join key is ambiguous, so no
                     other flag on that row can be trusted. Supply -MappingCsv.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string] $OutputPath,

    [Parameter()]
    [AllowEmptyString()]
    [string] $SourcePrefix = 'Src',

    [Parameter()]
    [AllowEmptyString()]
    [string] $TargetPrefix = 'Tgt',

    [Parameter()]
    [string] $TargetDomain,

    [Parameter()]
    [string] $MappingCsv
)

$ErrorActionPreference = 'Stop'

# Every connected Exchange session exposes exactly one Get-<prefix>OrganizationConfig,
# so that command set is an authoritative list of the prefixes actually loaded.
# An empty string means a session connected without -Prefix.
function Get-LoadedPrefix {
    Get-Command -Name 'Get-*OrganizationConfig' -ErrorAction SilentlyContinue |
        ForEach-Object {
            if ($_.Name -match '^Get-(.*)OrganizationConfig$') { $Matches[1] }
        } | Select-Object -Unique
}

function Format-PrefixList {
    $p = @(Get-LoadedPrefix)
    if (-not $p.Count) { return '(no Exchange session is connected in this window)' }
    ($p | ForEach-Object { if ($_) { "-Prefix $_" } else { "(no prefix)" } }) -join ', '
}

function Resolve-PrefixedCommand {
    param([string] $Prefix, [string] $Noun, [string] $Role)
    $name = 'Get-{0}{1}' -f $Prefix, $Noun
    $cmd = Get-Command -Name $name -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd }

    $shown = if ($Prefix) { "'$Prefix'" } else { "(empty)" }
    throw ("Cmdlet '$name' not found, so the $Role prefix $shown does not match any connected session.`n" +
           "  Loaded in this window : {0}`n" -f (Format-PrefixList) +
           "  If you connected without -Prefix, pass -{0}Prefix '' (empty string).`n" -f $Role +
           "  This script compares TWO tenants and needs both connected AT ONCE, each with its own`n" +
           "  prefix - see reference/connecting.md C2. One session cannot be both sides.")
}

if ($SourcePrefix -eq $TargetPrefix) {
    throw ("SourcePrefix and TargetPrefix are both '$SourcePrefix'. Source and target would be the same`n" +
           "  session, so every GUID would trivially match and the audit would prove nothing.`n" +
           "  Loaded in this window: {0}" -f (Format-PrefixList))
}

$getSrcMailbox  = Resolve-PrefixedCommand -Prefix $SourcePrefix -Noun 'Mailbox'   -Role 'Source'
$getSrcOrg      = Resolve-PrefixedCommand -Prefix $SourcePrefix -Noun 'OrganizationConfig' -Role 'Source'
$getTgtMailUser = Resolve-PrefixedCommand -Prefix $TargetPrefix -Noun 'MailUser'  -Role 'Target'
$getTgtRecipient= Resolve-PrefixedCommand -Prefix $TargetPrefix -Noun 'Recipient' -Role 'Target'
$getTgtOrg      = Resolve-PrefixedCommand -Prefix $TargetPrefix -Noun 'OrganizationConfig' -Role 'Target'

# F34: two prefixes that resolve to the SAME organisation is a real mistake, not
# a theoretical one. Catch it before reading a single mailbox.
$srcOrg = & $getSrcOrg
$tgtOrg = & $getTgtOrg
Write-Host ("Source org : {0}" -f $srcOrg.Name) -ForegroundColor Cyan
Write-Host ("Target org : {0}" -f $tgtOrg.Name) -ForegroundColor Cyan
if ($srcOrg.Name -eq $tgtOrg.Name) {
    throw ("Both prefixes resolve to the SAME organisation ({0}).`n" -f $srcOrg.Name +
           "  Connect the source and target tenants in one window with different prefixes`n" +
           "  before running this - see reference/connecting.md C2.")
}

if (-not (Test-Path $OutputPath)) {
    New-Item -ItemType Directory -Path $OutputPath -Force | Out-Null
}

function Get-X500Set {
    param($Addresses, $LegacyDn)
    $set = @()
    foreach ($a in @($Addresses)) {
        $s = "$a"
        if ($s -like 'X500:*') { $set += $s.Substring(5).Trim() }
    }
    # LegacyExchangeDN must also exist as an X500 on the target.
    if ($LegacyDn) { $set += "$LegacyDn".Trim() }
    $set | Where-Object { $_ } | Select-Object -Unique
}

# ---------------------------------------------------------------------------
# Read both sides
# ---------------------------------------------------------------------------
Write-Host 'Reading source mailboxes...' -ForegroundColor Cyan
$srcRaw = & $getSrcMailbox -ResultSize Unlimited

$src = @(foreach ($m in $srcRaw) {
    [pscustomobject]@{
        DisplayName        = $m.DisplayName
        PrimarySmtpAddress = [string]$m.PrimarySmtpAddress
        ExchangeGuid       = [string]$m.ExchangeGuid
        ArchiveGuid        = [string]$m.ArchiveGuid
        LegacyExchangeDN   = [string]$m.LegacyExchangeDN
        X500Set            = (Get-X500Set -Addresses $m.EmailAddresses -LegacyDn $m.LegacyExchangeDN)
    }
})

Write-Host 'Reading target mail users...' -ForegroundColor Cyan
$tgtRaw = & $getTgtMailUser -ResultSize Unlimited

$tgt = @(foreach ($u in $tgtRaw) {
    [pscustomobject]@{
        DisplayName          = $u.DisplayName
        PrimarySmtpAddress   = [string]$u.PrimarySmtpAddress
        ExternalEmailAddress = [string]$u.ExternalEmailAddress
        ExchangeGuid         = [string]$u.ExchangeGuid
        ArchiveGuid          = [string]$u.ArchiveGuid
        X500Set              = (Get-X500Set -Addresses $u.EmailAddresses -LegacyDn $null)
    }
})

$src | Select-Object DisplayName, PrimarySmtpAddress, ExchangeGuid, ArchiveGuid, LegacyExchangeDN,
    @{n='X500';e={$_.X500Set -join ';'}} |
    Export-Csv (Join-Path $OutputPath 'src-identity.csv') -NoTypeInformation -Encoding UTF8

$tgt | Select-Object DisplayName, PrimarySmtpAddress, ExternalEmailAddress, ExchangeGuid, ArchiveGuid,
    @{n='X500';e={$_.X500Set -join ';'}} |
    Export-Csv (Join-Path $OutputPath 'tgt-meu-identity.csv') -NoTypeInformation -Encoding UTF8

Write-Host ("Source mailboxes: {0}   Target MEUs: {1}" -f $src.Count, $tgt.Count) -ForegroundColor Cyan

# ---------------------------------------------------------------------------
# Build the join. Display name is the HUMAN-INTENT key - we use it to ask
# "do these two objects agree about who they are?", then check the GUIDs.
# That is different from identifying an object BY its name, which K4 forbids.
# An ambiguous key invalidates every other flag on the row, so it is checked
# first and loudly.
# ---------------------------------------------------------------------------
$pairs       = @()
$ambiguous   = @()

if ($MappingCsv) {
    if (-not (Test-Path $MappingCsv)) { throw "MappingCsv not found: $MappingCsv" }
    $map = Import-Csv $MappingCsv
    foreach ($col in @('SourcePrimarySmtp','TargetPrimarySmtp')) {
        if ($map[0].PSObject.Properties.Name -notcontains $col) {
            throw "MappingCsv must contain a '$col' column."
        }
    }
    Write-Host ("Joining by mapping file ({0} rows)." -f @($map).Count) -ForegroundColor Cyan
    foreach ($row in $map) {
        $pairs += [pscustomobject]@{
            Key    = $row.SourcePrimarySmtp
            Source = $src | Where-Object { $_.PrimarySmtpAddress -eq $row.SourcePrimarySmtp } | Select-Object -First 1
            Target = $tgt | Where-Object { $_.PrimarySmtpAddress -eq $row.TargetPrimarySmtp } | Select-Object -First 1
        }
    }
} else {
    Write-Host 'Joining by DisplayName. Supply -MappingCsv if names are not unique.' -ForegroundColor Cyan

    $dupSrc = @($src | Group-Object DisplayName | Where-Object { $_.Count -gt 1 })
    $dupTgt = @($tgt | Group-Object DisplayName | Where-Object { $_.Count -gt 1 })
    $ambiguous = @(($dupSrc + $dupTgt) | Select-Object -ExpandProperty Name -Unique)

    $keys = @(($src.DisplayName + $tgt.DisplayName) | Where-Object { $_ } | Select-Object -Unique)
    foreach ($k in $keys) {
        $pairs += [pscustomobject]@{
            Key    = $k
            Source = $src | Where-Object { $_.DisplayName -eq $k } | Select-Object -First 1
            Target = $tgt | Where-Object { $_.DisplayName -eq $k } | Select-Object -First 1
        }
    }
}

# ---------------------------------------------------------------------------
# Flag each pair
# ---------------------------------------------------------------------------
$rows = @(foreach ($p in $pairs) {
    $s = $p.Source
    $t = $p.Target
    $flags = @()

    if ($ambiguous -contains $p.Key) { $flags += 'DUPLICATE-DISPLAYNAME' }

    if (-not $s -and $t) { $flags += 'NO-SOURCE' }
    if ($s -and -not $t) { $flags += 'NO-TARGET' }

    if ($s -and $t) {
        if ($t.ExchangeGuid -ne $s.ExchangeGuid) {
            # Does the target's GUID belong to somebody else entirely?
            $owner = $src | Where-Object {
                $_.ExchangeGuid -eq $t.ExchangeGuid -and $_.ExchangeGuid -and
                $_.ExchangeGuid -ne '00000000-0000-0000-0000-000000000000'
            } | Select-Object -First 1
            if ($owner) { $flags += "GUID-FOREIGN(belongs to: $($owner.DisplayName))" }
            else        { $flags += 'GUID-MISMATCH' }
        }

        $srcHasArchive = $s.ArchiveGuid -and $s.ArchiveGuid -ne '00000000-0000-0000-0000-000000000000'
        $tgtHasArchive = $t.ArchiveGuid -and $t.ArchiveGuid -ne '00000000-0000-0000-0000-000000000000'
        if ($srcHasArchive -and -not $tgtHasArchive) { $flags += 'ARCHIVE-UNSTAMPED' }

        # EVERY source X500 must be present on the target, not just LegacyExchangeDN.
        $missing = @($s.X500Set | Where-Object { $t.X500Set -notcontains $_ })
        if ($missing.Count) { $flags += ("X500-MISSING({0})" -f $missing.Count) }

        if ($TargetDomain -and $t.PrimarySmtpAddress -and
            $t.PrimarySmtpAddress -notlike "*@$TargetDomain") {
            $flags += 'SMTP-NOT-TARGET-DOMAIN'
        }
    }

    [pscustomobject]@{
        Person              = $p.Key
        SourceSmtp          = $s.PrimarySmtpAddress
        TargetSmtp          = $t.PrimarySmtpAddress
        SourceExchangeGuid  = $s.ExchangeGuid
        TargetExchangeGuid  = $t.ExchangeGuid
        GuidMatch           = ($s -and $t -and $s.ExchangeGuid -eq $t.ExchangeGuid)
        SourceX500Count     = @($s.X500Set).Count
        TargetX500Count     = @($t.X500Set).Count
        MissingX500         = (@($s.X500Set | Where-Object { $t.X500Set -notcontains $_ }) -join ';')
        ExternalEmailAddress= $t.ExternalEmailAddress
        Flags               = $(if ($flags.Count) { $flags -join ' | ' } else { 'OK' })
    }
})

$csv = Join-Path $OutputPath 'staged-identity-audit.csv'
$rows | Sort-Object @{e={$_.Flags -eq 'OK'}}, Person |
    Export-Csv -Path $csv -NoTypeInformation -Encoding UTF8

Write-Host "`nWritten: $csv" -ForegroundColor Green

# ---------------------------------------------------------------------------
# Report
# ---------------------------------------------------------------------------
$bad = @($rows | Where-Object { $_.Flags -ne 'OK' })

Write-Host "`n--- Staged identity audit ---" -ForegroundColor Cyan
Write-Host ("People compared : {0}" -f $rows.Count)
Write-Host ("Clean           : {0}" -f ($rows.Count - $bad.Count))
Write-Host ("Flagged         : {0}" -f $bad.Count) -ForegroundColor $(if ($bad.Count) { 'Yellow' } else { 'Green' })

if ($ambiguous.Count) {
    Write-Warning ("STOP: {0} display name(s) are not unique. The join key is ambiguous and NO other flag " -f $ambiguous.Count +
                   'on those rows can be trusted. Re-run with -MappingCsv providing SourcePrimarySmtp,TargetPrimarySmtp.')
    $ambiguous | ForEach-Object { "    $_" }
}

$guidBad = @($rows | Where-Object { $_.Flags -match 'GUID-' })
if ($guidBad.Count) {
    Write-Warning ("STOP: {0} row(s) carry a GUID defect. A swapped ExchangeGuid delivers a mailbox into " -f $guidBad.Count +
                   'the wrong person''s account. Correct from a fresh source Get-Mailbox read, in writing, ' +
                   'BEFORE touching any X500.')
    $guidBad | Select-Object Person, SourceExchangeGuid, TargetExchangeGuid, Flags | Format-Table -AutoSize
}

if ($bad.Count) {
    Write-Host "`n--- All flagged rows ---" -ForegroundColor Yellow
    $bad | Select-Object Person, SourceSmtp, TargetSmtp, Flags | Format-Table -AutoSize -Wrap
} else {
    Write-Host 'All staged identities clean.' -ForegroundColor Green
}

Write-Host "`nReminder: never resolve a validation error by adding the value it names" -ForegroundColor DarkGray
Write-Host "until the GUID is proven to be the right person's." -ForegroundColor DarkGray
