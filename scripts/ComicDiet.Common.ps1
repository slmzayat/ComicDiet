#Requires -Version 5.1
<#
.SYNOPSIS
    Shared helpers for ComicDiet (dot-sourced by setup, CLI, GUI and uninstaller).
.DESCRIPTION
    Must stay compatible with Windows PowerShell 5.1: setup.ps1 and Uninstall.ps1
    are launched by the built-in powershell.exe before PowerShell 7 is guaranteed.
    This file only defines variables and functions; it has no side effects.
#>

# Catppuccin Mocha palette as 24-bit ANSI escapes.
# https://github.com/catppuccin/catppuccin/blob/main/docs/style-guide.md
$script:Esc          = [char]27
$script:CtpText      = "$Esc[38;2;205;214;244m"  # primary text
$script:CtpSubtext0  = "$Esc[38;2;166;173;200m"  # muted text
$script:CtpOverlay0  = "$Esc[38;2;108;112;134m"  # decorative
$script:CtpMauve     = "$Esc[38;2;203;166;247m"  # brand accent
$script:CtpLavender  = "$Esc[38;2;180;190;254m"  # secondary accent
$script:CtpSky       = "$Esc[38;2;137;220;235m"  # headers
$script:CtpGreen     = "$Esc[38;2;166;227;161m"  # success
$script:CtpYellow    = "$Esc[38;2;249;226;175m"  # warnings
$script:CtpPeach     = "$Esc[38;2;250;179;135m"  # extract phase / skipped
$script:CtpRed       = "$Esc[38;2;243;139;168m"  # errors
$script:CtpTeal      = "$Esc[38;2;148;226;213m"  # informational
$script:Reset        = "$Esc[0m"
$script:Border       = '=' * 47

function Find-SevenZip {
    <#
    .SYNOPSIS
        Returns the full path to 7z.exe, or $null when 7-Zip is not installed.
    .DESCRIPTION
        Checks the 7-Zip registry keys, the default install folders, then PATH.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $candidates = [System.Collections.Generic.List[string]]::new()

    foreach ($key in 'HKLM:\SOFTWARE\7-Zip', 'HKCU:\SOFTWARE\7-Zip', 'HKLM:\SOFTWARE\WOW6432Node\7-Zip') {
        $props = Get-ItemProperty -LiteralPath $key -ErrorAction SilentlyContinue
        if (-not $props) { continue }
        foreach ($name in 'Path64', 'Path') {
            $value = $props.PSObject.Properties[$name]
            if ($value -and $value.Value) { $candidates.Add((Join-Path $value.Value '7z.exe')) }
        }
    }
    foreach ($root in $env:ProgramFiles, ${env:ProgramFiles(x86)}) {
        if ($root) { $candidates.Add((Join-Path $root '7-Zip\7z.exe')) }
    }

    foreach ($path in $candidates) {
        if (Test-Path -LiteralPath $path -PathType Leaf) { return $path }
    }

    $onPath = Get-Command -Name '7z.exe' -CommandType Application -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if ($onPath) { return $onPath.Source }
    return $null
}

function Find-PowerShell7 {
    <#
    .SYNOPSIS
        Returns the full path to pwsh.exe (PowerShell 7+), or $null if absent.
    .DESCRIPTION
        Falls back to the default install folder because a freshly installed
        pwsh is not on PATH until the next sign-in.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $cmd = Get-Command -Name 'pwsh.exe' -CommandType Application -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if ($cmd) { return $cmd.Source }

    $default = Join-Path $env:ProgramFiles 'PowerShell\7\pwsh.exe'
    if (Test-Path -LiteralPath $default -PathType Leaf) { return $default }
    return $null
}

function Format-Duration {
    <#
    .SYNOPSIS
        Formats a TimeSpan as Xs / XmYYs / XhYYmZZs.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [TimeSpan]$Span
    )

    if ($Span.TotalHours -ge 1) {
        return '{0:0}h{1:00}m{2:00}s' -f [math]::Floor($Span.TotalHours), $Span.Minutes, $Span.Seconds
    }
    if ($Span.TotalMinutes -ge 1) {
        return '{0:0}m{1:00}s' -f [math]::Floor($Span.TotalMinutes), $Span.Seconds
    }
    return '{0:0}s' -f [math]::Round($Span.TotalSeconds)
}

function Read-YesNo {
    <#
    .SYNOPSIS
        Prompts "(y/N)" and returns $true only for an explicit yes.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [string]$Prompt,

        [string]$Prefix = ' '
    )

    Write-Host "${Prefix}${CtpText}${Prompt}${Reset} ${CtpOverlay0}(y/N)${Reset} " -NoNewline
    $answer = $Host.UI.ReadLine()
    return [bool]($answer -match '^\s*[Yy]')
}

function Test-ExitCode {
    <#
    .SYNOPSIS
        Throws when a native command's exit code is non-zero.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$What
    )

    if ($LASTEXITCODE -ne 0) { throw "$What failed (exit code $LASTEXITCODE)." }
}
