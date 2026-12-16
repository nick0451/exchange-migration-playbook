<#
.SYNOPSIS
    Pre-publish anonymity gate. READ-ONLY. Exit 0 = clean, exit 1 = findings.

.DESCRIPTION
    Run this before every commit and push. Nothing goes to a public remote
    until it exits 0.

    It checks every file under the repo (not just tracked files, because a
    file not yet added is still one 'git add .' away from publication):

      FILE     File types that must never be in the repo (evidence CSVs,
               PDFs, screenshots, PSTs, certificates, filled lab config,
               exported findings).
      DENY     Terms from your PRIVATE denylist: client names, domains,
               tenant names, people. The denylist lives OUTSIDE the repo,
               because a denylist inside a public repo names the client.
      DOMAIN   Any domain or email domain not on the sample/vendor allowlist.
               Sample data uses contoso.com / example.com / *.example only.
      GUID     Any GUID that does not look synthetic (fixtures use repeating
               patterns) and is not on the allowlist.
      PATH     Real user-profile paths (C:\Users\<name>, /home/<name>).
      IP       Public IPv4 addresses.

    A finding is not proof of a leak, and a pass is not proof of anonymity.
    The DENY check is only as good as the denylist; keep it current every time
    evidence from a new engagement touches this machine. Engagement-specific
    numbers (exact mailbox counts, seat counts) cannot be pattern-matched at
    all - those need a human read of every diff.

.PARAMETER Path
    Repo root. Defaults to the parent of this script's folder.

.PARAMETER DenylistPath
    One term per line, case-insensitive, '#' for comments. Default:
    $HOME\.exchange-playbook\anonymity-denylist.txt. Refused if inside the repo.

.PARAMETER NoDenylist
    Run without a denylist. The gate then reports INCOMPLETE and exits 1 -
    a scan with no client terms has not checked the thing that matters most.

.EXAMPLE
    .\tools\Test-Anonymity.ps1
#>
[CmdletBinding()]
param(
    [string] $Path,
    [string] $DenylistPath = (Join-Path (Join-Path $HOME '.exchange-playbook') 'anonymity-denylist.txt'),
    [switch] $NoDenylist
)

$ErrorActionPreference = 'Stop'
# PS 5.1 does not populate $PSScriptRoot inside param() defaults - resolve here.
$here = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
if (-not $Path) { $Path = Split-Path -Parent $here }
$root = (Resolve-Path $Path).ProviderPath.TrimEnd('\','/')
$findings = New-Object System.Collections.Generic.List[object]
function Add-Finding($Rule, $File, $Line, $Match) {
    $findings.Add([pscustomobject]@{ Rule = $Rule; File = $File; Line = $Line; Match = $Match })
}

# ---------------------------------------------------------------------------
# Allowlist (in repo - safe values only: public vendor IDs, version numbers)
# ---------------------------------------------------------------------------
$allowFile = Join-Path $here 'anonymity-allowlist.txt'
$allow = @()
if (Test-Path $allowFile) {
    $allow = @(Get-Content $allowFile | ForEach-Object { $_.Trim() } |
               Where-Object { $_ -and -not $_.StartsWith('#') } | ForEach-Object { $_.ToLowerInvariant() })
}

# ---------------------------------------------------------------------------
# Denylist (outside repo)
# ---------------------------------------------------------------------------
$deny = @()
$denyStatus = 'not used'
if (-not $NoDenylist) {
    if (-not (Test-Path $DenylistPath)) {
        Write-Host "STOP: denylist not found at $DenylistPath" -ForegroundColor Red
        Write-Host "      Create it (one client term per line), or pass -NoDenylist to run an INCOMPLETE scan." -ForegroundColor Red
        exit 1
    }
    $denyFull = (Resolve-Path $DenylistPath).ProviderPath
    if ($denyFull.StartsWith($root + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) {
        Write-Host "STOP: the denylist is inside the repo ($denyFull). Move it outside - it names the client." -ForegroundColor Red
        exit 1
    }
    $deny = @(Get-Content $denyFull | ForEach-Object { $_.Trim() } |
              Where-Object { $_ -and -not $_.StartsWith('#') -and $_.Length -ge 3 })
    $denyStatus = "$($deny.Count) terms"
}

# ---------------------------------------------------------------------------
# Rules
# ---------------------------------------------------------------------------
$forbiddenFiles = @('*.csv','*.tsv','*.xlsx','*.xls','*.pdf','*.png','*.jpg','*.jpeg','*.gif','*.bmp',
                    '*.pst','*.ost','*.msg','*.eml','*.pfx','*.cer','*.p12','*.key','*.cred.xml',
                    '*.log','*.transcript','*.docx','discovery-findings-*.md','lab.config.psd1','*.local.psd1')

# Domains that may appear. Anything else is a finding.
$allowedDomainPatterns = @(
    '(^|\.)example\.(com|net|org)$', '\.example$', '^example$',
    '(^|\.)contoso\.com$', '(^|\.)fabrikam\.com$',
    '^contoso\.(mail\.)?onmicrosoft\.com$', '^fabrikam\.(mail\.)?onmicrosoft\.com$',
    '^(mail\.)?onmicrosoft\.com$',
    '^lab\.local$', '^source\.local$', '(^|\.)contoso\.local$',
    # Placeholder tenant names used in examples and fixtures
    '^(changeme-)?(source|target|lab)?tenant\.(mail\.)?onmicrosoft\.com$',
    '^changeme-(source|target)\.(mail\.)?onmicrosoft\.com$',
    # .NET namespaces that match the domain shape
    '^system\.io$',
    '(^|\.)microsoft\.com$', '(^|\.)office\.com$', '(^|\.)office365\.com$', '(^|\.)outlook\.com$',
    '(^|\.)windows\.net$', '(^|\.)azure\.com$', '(^|\.)azure\.net$', '(^|\.)live\.com$', '(^|\.)msft\.net$',
    '(^|\.)microsoftonline\.com$', '(^|\.)powershellgallery\.com$', '(^|\.)github\.com$',
    '(^|\.)githubusercontent\.com$', '(^|\.)win-acme\.com$', '(^|\.)letsencrypt\.org$',
    '(^|\.)iana\.org$', '(^|\.)ietf\.org$', '(^|\.)proxmox\.com$', '(^|\.)claude\.com$', '(^|\.)anthropic\.com$'
)
$tlds = 'com|net|org|io|co|us|uk|local|lan|corp|internal|bank|biz|info|gov|edu|ca|au|de|ad'
$domainRx = [regex]"(?i)(?<![\w.-])((?:[a-z0-9-]+\.)+(?:$tlds))(?![\w-])"
$guidRx   = [regex]'(?i)\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b'
$pathRx   = [regex]'(?i)(?:[a-z]:\\users\\(?!public\\|default\\|<|\$|%)[a-z0-9._ -]+|/home/(?!<|\$)[a-z0-9._-]+|/Users/(?!<|\$|Shared)[A-Za-z0-9._-]+)'
$ipRx     = [regex]'\b(?:\d{1,3}\.){3}\d{1,3}\b'

function Test-SafeIp([string]$ip) {
    $o = $ip.Split('.') | ForEach-Object { [int]$_ }
    if ($o | Where-Object { $_ -gt 255 }) { return $true }                 # not an IP (version string)
    if ($o[0] -in 0,10,127 -or $o[0] -ge 224) { return $true }
    if ($o[0] -eq 172 -and $o[1] -ge 16 -and $o[1] -le 31) { return $true }
    if ($o[0] -eq 192 -and $o[1] -eq 168) { return $true }
    if ($o[0] -eq 169 -and $o[1] -eq 254) { return $true }
    if ("$($o[0]).$($o[1]).$($o[2])" -in '192.0.2','198.51.100','203.0.113') { return $true }
    if ($ip -in '1.1.1.1','1.0.0.1','8.8.8.8','8.8.4.4') { return $true }
    return $false
}
function Test-SyntheticGuid([string]$g) {
    $distinct = ($g.Replace('-','').ToLowerInvariant().ToCharArray() | Sort-Object -Unique).Count
    return ($distinct -le 6)
}

# ---------------------------------------------------------------------------
# Scan
# ---------------------------------------------------------------------------
$files = Get-ChildItem -LiteralPath $root -Recurse -File -Force |
         Where-Object { $_.FullName -notmatch '[\\/]\.git[\\/]' }

foreach ($f in $files) {
    $rel = $f.FullName.Substring($root.Length + 1).Replace('/','\')

    foreach ($pat in $forbiddenFiles) {
        if ($f.Name -like $pat) { Add-Finding 'FILE' $rel 0 "file type not allowed in repo ($pat)"; break }
    }
    if ($rel -ieq 'tools\anonymity-allowlist.txt') { continue }

    $lines = @(Get-Content -LiteralPath $f.FullName -ErrorAction SilentlyContinue)
    for ($i = 0; $i -lt $lines.Count; $i++) {
        # Literal \n \t \r escapes in code would glue onto the next domain.
        $ln = ([string]$lines[$i]) -replace '\\[ntr]', ' '; $n = $i + 1
        $lower = $ln.ToLowerInvariant()

        foreach ($t in $deny) {
            if ($lower.Contains($t.ToLowerInvariant())) { Add-Finding 'DENY' $rel $n "denylist term (#$([array]::IndexOf($deny,$t)+1))" }
        }
        foreach ($m in $domainRx.Matches($ln)) {
            $d = $m.Groups[1].Value.ToLowerInvariant()
            if ($allow -contains $d) { continue }
            if (-not ($allowedDomainPatterns | Where-Object { $d -match $_ })) { Add-Finding 'DOMAIN' $rel $n $d }
        }
        foreach ($m in $guidRx.Matches($ln)) {
            $g = $m.Value.ToLowerInvariant()
            if (-not (Test-SyntheticGuid $g) -and $allow -notcontains $g) { Add-Finding 'GUID' $rel $n $g }
        }
        foreach ($m in $pathRx.Matches($ln)) { Add-Finding 'PATH' $rel $n $m.Value }
        foreach ($m in $ipRx.Matches($ln)) {
            if (-not (Test-SafeIp $m.Value) -and $allow -notcontains $m.Value) { Add-Finding 'IP' $rel $n $m.Value }
        }
    }
}

# ---------------------------------------------------------------------------
# Report
# ---------------------------------------------------------------------------
Write-Host "`nAnonymity gate - $root" -ForegroundColor Cyan
Write-Host ("Files scanned: {0}   Denylist: {1}" -f $files.Count, $denyStatus)

if ($findings.Count) {
    $findings | Sort-Object Rule, File, Line | Format-Table -AutoSize -Wrap
    $findings | Group-Object Rule | ForEach-Object { Write-Host ("  {0,-7} {1}" -f $_.Name, $_.Count) -ForegroundColor Red }
    Write-Host "`nFAIL: $($findings.Count) finding(s). Do not commit or push." -ForegroundColor Red
    Write-Host "Fix the content, or - only for a value that is public and safe - add it to tools\anonymity-allowlist.txt." -ForegroundColor Red
    exit 1
}
if ($NoDenylist) {
    Write-Host "`nINCOMPLETE: pattern rules clean, but no denylist was checked. Not a pass." -ForegroundColor Yellow
    exit 1
}
Write-Host "`nPASS: no findings. Still read your diff for engagement-specific numbers before pushing." -ForegroundColor Green
exit 0
