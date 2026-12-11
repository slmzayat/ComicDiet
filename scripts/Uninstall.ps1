#Requires -Version 5.1
<#
.SYNOPSIS
    ComicDiet Uninstaller - removes ComicDiet components from this system.
.DESCRIPTION
    Removes, in order:
      1. Right-click context menu entry (HKCU registry)
      2. Desktop shortcut (ComicDiet.lnk)
      3. Downloaded binary (scripts\cjpegli.exe)  -> Recycle Bin
      4. Runtime directory (scripts\Temp\)        -> Recycle Bin
      5. Entire ComicDiet folder                  -> Recycle Bin (optional, confirms twice)

    Does NOT remove:
      - 7-Zip and PowerShell 7 (system-wide; other tools may use them)
      (Setup no longer changes the execution policy, so there is nothing to revert.)

    Safe to re-run: every step checks state before acting.
.EXAMPLE
    PS> .\Uninstall.ps1
#>

[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot 'ComicDiet.Common.ps1')

# -------------------------------------------------------------------------
# Paths (mirrors setup.ps1)
# -------------------------------------------------------------------------
$ScriptDir   = $PSScriptRoot
$RepoRoot    = Split-Path -Path $ScriptDir -Parent
$RegKey      = 'HKCU:\Software\Classes\Directory\shell\ComicDiet'
$DesktopLnk  = Join-Path ([System.Environment]::GetFolderPath('Desktop')) 'ComicDiet.lnk'
$CjpegliPath = Join-Path $ScriptDir 'cjpegli.exe'
$TempDir     = Join-Path $ScriptDir 'Temp'

Add-Type -AssemblyName Microsoft.VisualBasic

$script:Removed = 0
$script:Skipped = 0
$script:Failed  = 0

# -------------------------------------------------------------------------
# Output helpers. A destructive tool uses Red as its accent.
# -------------------------------------------------------------------------
function Write-Banner {
    Write-Host ''
    Write-Host "${CtpRed}$Border${Reset}"
    Write-Host "${CtpRed}           COMICDIET UNINSTALLER              ${Reset}"
    Write-Host "${CtpRed}$Border${Reset}"
    Write-Host "${CtpSubtext0}   This will remove ComicDiet from your system.  ${Reset}"
    Write-Host "${CtpRed}$Border${Reset}"
    Write-Host ''
}

function Write-Result {
    param(
        [Parameter(Mandatory)][ValidateSet('Done', 'Skip', 'Fail')][string]$Kind,
        [Parameter(Mandatory)][string]$Label,
        [string]$Detail = ''
    )

    $style = switch ($Kind) {
        'Done' { @{ Color = $CtpGreen; Tag = '[ OK ]' } }
        'Skip' { @{ Color = $CtpPeach; Tag = '[ -- ]' } }
        'Fail' { @{ Color = $CtpRed;   Tag = '[ XX ]' } }
    }
    $suffix = if ($Detail) { " ${CtpOverlay0}$Detail${Reset}" } else { '' }
    Write-Host "$($style.Color)$($style.Tag)${Reset} ${CtpText}$Label${Reset}$suffix"
}

function Invoke-RemovalStep {
    <# Runs one removal, tracking counts and printing a uniform result line. #>
    param(
        [Parameter(Mandatory)][string]$Label,
        [Parameter(Mandatory)][bool]$Present,
        [Parameter(Mandatory)][scriptblock]$Action,
        [string]$Detail = '',
        [string]$MissingText = 'Not found'
    )

    if (-not $Present) {
        Write-Result -Kind Skip -Label $Label -Detail $MissingText
        $script:Skipped++
        return
    }
    try {
        & $Action
        Write-Result -Kind Done -Label "$Label removed" -Detail $Detail
        $script:Removed++
    } catch {
        Write-Result -Kind Fail -Label $Label -Detail "Could not remove: $_"
        Write-Host "        ${CtpOverlay0}Delete manually: $Detail${Reset}"
        $script:Failed++
    }
}

function Move-ToRecycleBin {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][ValidateSet('File', 'Directory')][string]$Kind
    )

    # The delete below never asks: where the Recycle Bin is missing, off or too small, it
    # would erase the item permanently. Refuse instead and let the user decide.
    if (-not (Test-RecycleBinSupported -Path $Path)) {
        throw 'The Recycle Bin cannot take it here (network/removable drive, turned off, or too small), so it was left in place'
    }
    $fs = [Microsoft.VisualBasic.FileIO.FileSystem]
    if ($Kind -eq 'File') {
        $fs::DeleteFile($Path, 'OnlyErrorDialogs', 'SendToRecycleBin')
    } else {
        $fs::DeleteDirectory($Path, 'OnlyErrorDialogs', 'SendToRecycleBin')
    }
}

# -------------------------------------------------------------------------
# Entry point
# -------------------------------------------------------------------------
Write-Banner

Write-Host "${CtpYellow} The following will be removed:${Reset}"
Write-Host "${CtpOverlay0}   - Right-click context menu entry${Reset}"
Write-Host "${CtpOverlay0}   - Desktop shortcut (ComicDiet.lnk)${Reset}"
Write-Host "${CtpOverlay0}   - scripts\cjpegli.exe (moved to Recycle Bin)${Reset}"
Write-Host "${CtpOverlay0}   - scripts\Temp\ (moved to Recycle Bin)${Reset}"
Write-Host "${CtpOverlay0}   - Optionally: your lifetime savings history (asked separately)${Reset}"
Write-Host "${CtpOverlay0}   - Optionally: the entire ComicDiet folder${Reset}"
Write-Host ''

if (-not (Read-YesNo -Prompt 'Continue with uninstall?' -Prefix '')) {
    Write-Host ''
    Write-Host "${CtpSubtext0} Uninstall cancelled. Nothing was changed.${Reset}"
    Write-Host ''
    Read-Host 'Press Enter to exit' | Out-Null
    exit 0
}
Write-Host ''

Invoke-RemovalStep -Label 'Context menu entry' -Detail $RegKey -MissingText 'Not registered' `
    -Present (Test-Path -LiteralPath $RegKey) `
    -Action { Remove-Item -LiteralPath $RegKey -Recurse -Force }

Invoke-RemovalStep -Label 'Desktop shortcut' -Detail $DesktopLnk `
    -Present (Test-Path -LiteralPath $DesktopLnk) `
    -Action { Remove-Item -LiteralPath $DesktopLnk -Force }

Invoke-RemovalStep -Label 'cjpegli.exe' -Detail $CjpegliPath `
    -Present (Test-Path -LiteralPath $CjpegliPath) `
    -Action { Move-ToRecycleBin -Path $CjpegliPath -Kind File }

Invoke-RemovalStep -Label 'Temp directory' -Detail $TempDir `
    -Present (Test-Path -LiteralPath $TempDir) `
    -Action { Move-ToRecycleBin -Path $TempDir -Kind Directory }

# The lifetime savings history lives outside the repo so it survives updates and
# re-installs. It is kept unless you explicitly say otherwise.
$HistoryDir = Split-Path -Path (Get-HistoryPath) -Parent
if (Test-Path -LiteralPath $HistoryDir) {
    Write-Host ''
    if (Read-YesNo -Prompt 'Also delete your lifetime savings history?' -Prefix '') {
        Invoke-RemovalStep -Label 'Savings history' -Detail $HistoryDir -Present $true `
            -Action { Remove-Item -LiteralPath $HistoryDir -Recurse -Force }
    } else {
        Write-Result -Kind Skip -Label 'Savings history' -Detail 'Kept'
        $script:Skipped++
    }
}

# -------------------------------------------------------------------------
# Optional: remove the whole folder (double-confirmed).
# PowerShell has already read this script into memory, so recycling the
# folder it lives in is safe.
# -------------------------------------------------------------------------
Write-Host ''
Write-Host "${CtpRed}$Border${Reset}"
Write-Host "${CtpRed} OPTIONAL: Remove the entire ComicDiet folder?  ${Reset}"
Write-Host "${CtpRed}$Border${Reset}"
Write-Host "${CtpOverlay0} Folder: $RepoRoot${Reset}"
Write-Host ''

if (Read-YesNo -Prompt 'Send ComicDiet folder to Recycle Bin?' -Prefix '') {
    Write-Host ''
    Write-Host "${CtpRed} This will delete all scripts, config, and the icon.${Reset}"
    if (Read-YesNo -Prompt 'Are you sure?' -Prefix '') {
        Invoke-RemovalStep -Label 'ComicDiet folder' -Detail $RepoRoot -Present $true `
            -Action { Move-ToRecycleBin -Path $RepoRoot -Kind Directory }
    } else {
        Write-Result -Kind Skip -Label 'ComicDiet folder' -Detail 'Kept (second confirmation declined)'
        $script:Skipped++
    }
} else {
    Write-Result -Kind Skip -Label 'ComicDiet folder' -Detail 'Kept'
    $script:Skipped++
}

# -------------------------------------------------------------------------
# Summary
# -------------------------------------------------------------------------
Write-Host ''
Write-Host "${CtpRed}$Border${Reset}"
Write-Host "${CtpText}           UNINSTALL SUMMARY                  ${Reset}"
Write-Host "${CtpRed}$Border${Reset}"
Write-Host "${CtpGreen} Removed : $script:Removed item(s)${Reset}"
if ($script:Skipped -gt 0) {
    Write-Host "${CtpPeach} Skipped : $script:Skipped item(s) (already absent or kept)${Reset}"
}
if ($script:Failed -gt 0) {
    Write-Host "${CtpRed} Failed  : $script:Failed item(s)  (see messages above)${Reset}"
}
Write-Host "${CtpRed}$Border${Reset}"
Write-Host ''

if ($script:Failed -eq 0) {
    Write-Host "${CtpSubtext0} ComicDiet has been removed. Thanks for using it.${Reset}"
} else {
    Write-Host "${CtpYellow} Uninstall completed with errors. Check the items above.${Reset}"
}

Write-Host ''
Read-Host 'Press Enter to exit' | Out-Null
exit $(if ($script:Failed -eq 0) { 0 } else { 1 })
