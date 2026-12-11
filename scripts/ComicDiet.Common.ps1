#Requires -Version 5.1
<#
.SYNOPSIS
    Shared helpers for ComicDiet (dot-sourced by setup, CLI, GUI and uninstaller).
.DESCRIPTION
    Must stay compatible with Windows PowerShell 5.1: setup.ps1 and Uninstall.ps1
    are launched by the built-in powershell.exe before PowerShell 7 is guaranteed.
    This file only defines variables and functions; it has no side effects.
#>

# Release version. Keep in step with CHANGELOG.md and the git tag.
$script:ComicDietVersion = '1.2.0'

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

# Recycle Bin size limit per drive root, filled on first use by Test-RecycleBinSupported.
$script:RecycleBinLimits = @{}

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

function Get-FreeSpace {
    <#
    .SYNOPSIS
        Free bytes on the drive holding Path, or $null when it cannot be told (for example a UNC path).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    try {
        $root = [System.IO.Path]::GetPathRoot([System.IO.Path]::GetFullPath($Path))
        if ($root.StartsWith('\\')) { return $null }
        return [System.IO.DriveInfo]::new($root).AvailableFreeSpace
    } catch {
        return $null
    }
}

function Get-RecycleBinLimit {
    <#
    .SYNOPSIS
        Largest item, in bytes, the Recycle Bin of a local drive keeps. 0 when it is turned off.
    .DESCRIPTION
        Reads the per-volume Recycle Bin settings (the same ones as the Recycle Bin's
        Properties dialog) and the NoRecycleFiles policy. A volume that was never
        configured uses the Windows default of about 5% of the drive.
    #>
    [CmdletBinding()]
    [OutputType([long])]
    param([Parameter(Mandatory)][string]$Root)

    foreach ($hive in 'HKCU:', 'HKLM:') {
        $policy = Get-ItemProperty -LiteralPath "$hive\Software\Microsoft\Windows\CurrentVersion\Policies\Explorer" -ErrorAction SilentlyContinue
        if ($policy -and $policy.PSObject.Properties['NoRecycleFiles'] -and $policy.NoRecycleFiles -eq 1) { return [long]0 }
    }

    $drive  = $Root.TrimEnd('\')
    $volume = Get-CimInstance -ClassName Win32_Volume -Filter "DriveLetter='$drive'" -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($volume -and $volume.DeviceID -match '\{[0-9A-Fa-f-]+\}') {
        $key   = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\BitBucket\Volume\$($Matches[0])"
        $props = Get-ItemProperty -LiteralPath $key -ErrorAction SilentlyContinue
        if ($props) {
            if ($props.PSObject.Properties['NukeOnDelete'] -and $props.NukeOnDelete -eq 1) { return [long]0 }
            if ($props.PSObject.Properties['MaxCapacity']) { return [long]$props.MaxCapacity * 1MB }
        }
    }
    return [long]([System.IO.DriveInfo]::new($Root).TotalSize * 0.05)
}

function Test-RecycleBinSupported {
    <#
    .SYNOPSIS
        $true when a delete of this path really goes to the Recycle Bin.
    .DESCRIPTION
        Windows deletes permanently, with no error, when there is no Recycle Bin
        (network shares, removable drives), when it is turned off for the drive, and
        when the item is larger than the bin's maximum size. All of those return $false.
        Bytes defaults to the size of the file, or of everything in the folder.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [long]$Bytes = -1
    )

    try {
        $full = [System.IO.Path]::GetFullPath($Path)
        if ($full.StartsWith('\\')) { return $false }
        $root = [System.IO.Path]::GetPathRoot($full)
        if ([System.IO.DriveInfo]::new($root).DriveType -ne [System.IO.DriveType]::Fixed) { return $false }

        if ($Bytes -lt 0) {
            $Bytes = if (Test-Path -LiteralPath $full -PathType Container) {
                [long](Get-ChildItem -LiteralPath $full -Recurse -File -Force -ErrorAction SilentlyContinue |
                    Measure-Object -Property Length -Sum).Sum
            } else {
                (Get-Item -LiteralPath $full -Force).Length
            }
        }
        # One lookup per drive per session; the settings do not change mid-run.
        if (-not $script:RecycleBinLimits.ContainsKey($root)) { $script:RecycleBinLimits[$root] = Get-RecycleBinLimit -Root $root }
        return ($Bytes -lt $script:RecycleBinLimits[$root])
    } catch {
        return $false
    }
}

function Format-ByteSize {
    <#
    .SYNOPSIS
        Formats a byte count as "123 MB" / "1.4 GB". Negative values keep their sign.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [double]$Bytes
    )

    $abs = [math]::Abs($Bytes)
    if ($abs -ge 1GB) { return '{0:0.0} GB' -f ($Bytes / 1GB) }
    if ($abs -ge 1MB) { return '{0:0.#} MB' -f ($Bytes / 1MB) }
    if ($abs -ge 1KB) { return '{0:0} KB' -f ($Bytes / 1KB) }
    return '{0:0} B' -f $Bytes
}

# ---------------------------------------------------------------------------
# Lifetime savings history
# One JSON line per converted archive, appended as each archive finishes, so a
# crash, Ctrl+C or closing the GUI mid-run never loses completed work.
# Stored per user, outside the repo, so it survives updates and re-clones.
# ---------------------------------------------------------------------------
function Get-HistoryPath {
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $base = if ($env:LOCALAPPDATA) { $env:LOCALAPPDATA } else { [System.IO.Path]::GetTempPath() }
    return (Join-Path $base 'ComicDiet\history.jsonl')
}

function Add-SavingsRecord {
    <#
    .SYNOPSIS
        Appends one converted archive to the lifetime history.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][long]$OriginalBytes,
        [Parameter(Mandatory)][long]$OptimizedBytes
    )

    $path = Get-HistoryPath
    $dir  = Split-Path -Path $path -Parent
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }

    # Numeric fields come first and the name last (JSON-escaped) so the reader can
    # parse totals with a fixed-prefix regex instead of a slow ConvertFrom-Json per line.
    $stamp = [datetime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
    $line  = '{{"ts":"{0}","in":{1},"out":{2},"name":{3}}}' -f $stamp, $OriginalBytes, $OptimizedBytes, ($Name | ConvertTo-Json -Compress)
    [System.IO.File]::AppendAllText($path, $line + [Environment]::NewLine, [System.Text.UTF8Encoding]::new($false))
}

function Get-SavingsTotal {
    <#
    .SYNOPSIS
        Totals the lifetime history. Returns zeros when there is none.
    #>
    [CmdletBinding()]
    param()

    $stats = [pscustomobject]@{
        Archives       = 0
        OriginalBytes  = [long]0
        OptimizedBytes = [long]0
        SavedBytes     = [long]0
        Since          = $null
    }
    $path = Get-HistoryPath
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $stats }

    $pattern = '^\{"ts":"(?<ts>[^"]+)","in":(?<in>\d+),"out":(?<out>\d+),'
    foreach ($line in [System.IO.File]::ReadLines($path)) {
        $m = [regex]::Match($line, $pattern)
        if (-not $m.Success) { continue }   # skip a torn or foreign line instead of failing
        if (-not $stats.Since) { $stats.Since = $m.Groups['ts'].Value.Substring(0, 10) }
        $stats.Archives++
        $stats.OriginalBytes  += [long]$m.Groups['in'].Value
        $stats.OptimizedBytes += [long]$m.Groups['out'].Value
    }
    $stats.SavedBytes = $stats.OriginalBytes - $stats.OptimizedBytes
    return $stats
}
