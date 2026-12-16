<#
.SYNOPSIS
    Enable the repo's versioned git hooks (the anonymity gate). Run once per clone.

.DESCRIPTION
    [WRITE - local git config only] Sets core.hooksPath to tools/hooks for this
    clone. Nothing leaves the machine. Undo with: git config --unset core.hooksPath

    Passing result: prints the hooks path and "Anonymity gate: PASS".
    STOP if the gate fails here: fix the findings before your first commit.
#>
[CmdletBinding()]
param()

$here = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$root = Split-Path -Parent $here
Push-Location $root
try {
    git rev-parse --is-inside-work-tree 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Not a git repository: $root. Run 'git init' first." }

    git config core.hooksPath tools/hooks
    Write-Host ("core.hooksPath = {0}" -f (git config core.hooksPath)) -ForegroundColor Cyan

    & (Join-Path $here 'Test-Anonymity.ps1')
    if ($LASTEXITCODE -eq 0) { Write-Host 'Anonymity gate: PASS' -ForegroundColor Green }
} finally { Pop-Location }
