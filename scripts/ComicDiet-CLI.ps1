#Requires -Version 7.4
<#
.SYNOPSIS
    ComicDiet CLI - comic archive optimization engine.
.DESCRIPTION
    Extracts, sanitizes, optimizes and repacks comic archives one at a time.
    JPEG/PNG images are re-encoded with Google Jpegli (-d 1.0, chroma 4:4:4) in
    parallel at BelowNormal priority; WebP images and PNGs with transparency are
    kept as-is. Output is always .cbz, written to an "Optimized Comics" folder.

    Run it directly for scripting, or let ComicDiet.ps1 (the GUI) launch it.
    Output mirrors the source layout: archives found in subfolders of a folder
    source land in the matching subfolder of that folder's "Optimized Comics".

    Exit code: 0 when every archive succeeded (or nothing needed doing), 1 when
    at least one archive failed, 2 when cancelled.
.PARAMETER Source
    One or more folders and/or archive files (.cbr .cbz .cb7 .cbt).
.PARAMETER SourceListFile
    UTF-8 text file with one path per line. Used by the GUI so paths containing
    commas or quotes survive intact.
.PARAMETER PathTo7z
    Path to 7z.exe. Default: auto-detected.
.PARAMETER PathToCjpegli
    Path to cjpegli.exe. Default: cjpegli.exe next to this script.
.PARAMETER DryRun
    Show what would be produced without touching any file.
.PARAMETER KeepOriginals
    Do not move the source archives to the Recycle Bin after conversion.
.PARAMETER TempRoot
    Folder for the per-archive working directories. Default: Temp next to this script.
    Needs roughly twice the size of the largest archive free.
.PARAMETER CancelFile
    Path of a file whose existence asks the run to stop cleanly (the GUI's Cancel button).
    A cancelled run exits with code 2 and keeps every original.
.PARAMETER EmitSummary
    Print one machine-readable "@@SUMMARY@@ {json}" line at the end (used by the GUI).
.PARAMETER Compact
    Quiet output for embedding in a UI: no logo or banners, a one-line header, and a
    summary that only lists failures and what happened to the originals.
.EXAMPLE
    PS> .\ComicDiet-CLI.ps1 -Source 'C:\Comics\Unread' -DryRun
#>

[CmdletBinding(DefaultParameterSetName = 'Direct')]
param(
    [Parameter(ParameterSetName = 'Direct', Mandatory, Position = 0)]
    [ValidateNotNullOrEmpty()]
    [string[]]$Source,

    [Parameter(ParameterSetName = 'ListFile', Mandatory)]
    [ValidateScript({ Test-Path -LiteralPath $_ -PathType Leaf })]
    [string]$SourceListFile,

    [string]$PathTo7z,

    [ValidateNotNullOrEmpty()]
    [string]$PathToCjpegli = (Join-Path $PSScriptRoot 'cjpegli.exe'),

    [switch]$DryRun,
    [switch]$KeepOriginals,

    [ValidateNotNullOrEmpty()]
    [string]$TempRoot = (Join-Path $PSScriptRoot 'Temp'),

    [string]$CancelFile,
    [switch]$EmitSummary,
    [switch]$Compact
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot 'ComicDiet.Common.ps1')

if ($PSCmdlet.ParameterSetName -eq 'ListFile') {
    $Source = @(Get-Content -LiteralPath $SourceListFile -Encoding utf8 |
        ForEach-Object { $_.Trim().Trim('"') } |
        Where-Object { $_ })
    if ($Source.Count -eq 0) { throw "Source list file is empty: $SourceListFile" }
}

# Progress bars only make sense on an interactive console. When the GUI captures
# our output they would otherwise leak escape sequences into its log.
$ShowProgress = -not [Console]::IsOutputRedirected
if (-not $ShowProgress) {
    $ProgressPreference = 'SilentlyContinue'
    # Redirected output defaults to the OEM code page; the GUI reads UTF-8.
    [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
}
$PSStyle.Progress.View = 'Minimal'

# Stage glyphs (plain ASCII so every terminal renders them)
$IcoExtract  = '>>'
$IcoSanitize = '::'
$IcoOptimize = '**'
$IcoRepack   = '##'
$IcoSuccess  = 'OK'
$IcoFailed   = 'XX'
$IcoTrash    = '~~'
$IcoWebP     = '~~'

$OutputFolderName   = 'Optimized Comics'
$SupportedExtension = [System.Collections.Generic.HashSet[string]]::new(
    [string[]]@('.cbr', '.cbz', '.cb7', '.cbt'), [System.StringComparer]::OrdinalIgnoreCase)
$ImageExtension     = [System.Collections.Generic.HashSet[string]]::new(
    [string[]]@('.jpg', '.jpeg', '.png'), [System.StringComparer]::OrdinalIgnoreCase)
$JunkFileName       = [System.Collections.Generic.HashSet[string]]::new(
    [string[]]@('thumbs.db', 'ethumbs.db', 'desktop.ini', '.ds_store'), [System.StringComparer]::OrdinalIgnoreCase)

# Required for Recycle Bin deletes via Microsoft.VisualBasic.FileIO.FileSystem
Add-Type -AssemblyName Microsoft.VisualBasic
Add-Type -AssemblyName System.IO.Compression.FileSystem

# --- Tool discovery ---------------------------------------------------------
if (-not $DryRun) {
    if (-not $PathTo7z) { $PathTo7z = Find-SevenZip }
    if (-not $PathTo7z -or -not (Test-Path -LiteralPath $PathTo7z -PathType Leaf)) {
        throw 'FATAL: 7-Zip not found. Run Install.bat or pass -PathTo7z.'
    }
    if (-not (Test-Path -LiteralPath $PathToCjpegli -PathType Leaf)) {
        throw "FATAL: cjpegli not found at $PathToCjpegli. Run Install.bat."
    }
}

# --- Source parsing -----------------------------------------------------------
# Accepts folders and/or single archives. The output folder is anchored to the
# first valid input so results land somewhere predictable.
$Archives  = [System.Collections.Generic.List[System.IO.FileInfo]]::new()
$Seen      = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
# Each archive gets its own output folder: the source layout is mirrored under the
# source folder's "Optimized Comics", so same-named issues in different series never collide.
$OutputDirFor = [System.Collections.Generic.Dictionary[string, string]]::new([System.StringComparer]::OrdinalIgnoreCase)
$OutputRoots  = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
$OutputDir    = $null    # first output root: shown in the header and holds the error log

foreach ($entry in $Source) {
    if (Test-Path -LiteralPath $entry -PathType Container) {
        $root        = (Resolve-Path -LiteralPath $entry).ProviderPath
        $entryOutput = Join-Path $root $OutputFolderName
        if (-not $OutputDir) { $OutputDir = $entryOutput }
        [void]$OutputRoots.Add($entryOutput)

        # An unreadable subfolder is reported and skipped instead of aborting the whole run.
        $found = @(Get-ChildItem -LiteralPath $root -Recurse -File -ErrorAction SilentlyContinue -ErrorVariable scanErrors)
        foreach ($scanError in $scanErrors) {
            Write-Host "${CtpYellow}[!] Skipping unreadable path: $($scanError.TargetObject)${Reset}"
        }
        foreach ($file in $found) {
            if (-not $SupportedExtension.Contains($file.Extension)) { continue }
            $relative = [System.IO.Path]::GetRelativePath($root, $file.DirectoryName)
            # Skip every "Optimized Comics" folder, not just this source's own: an earlier run
            # on a subfolder leaves one there, and its files are outputs, not originals.
            if (($relative -split '[\\/]') -contains $OutputFolderName) { continue }
            if (-not $Seen.Add($file.FullName)) { continue }
            $OutputDirFor[$file.FullName] = if ($relative -eq '.') { $entryOutput } else { Join-Path $entryOutput $relative }
            $Archives.Add($file)
        }
    } elseif (Test-Path -LiteralPath $entry -PathType Leaf) {
        $file = Get-Item -LiteralPath $entry
        if ($SupportedExtension.Contains($file.Extension)) {
            $fileOutput = Join-Path $file.DirectoryName $OutputFolderName
            if ($Seen.Add($file.FullName)) {
                $OutputDirFor[$file.FullName] = $fileOutput
                $Archives.Add($file)
            }
            [void]$OutputRoots.Add($fileOutput)
            if (-not $OutputDir) { $OutputDir = $fileOutput }
        } else {
            Write-Host "${CtpYellow}[!] Skipping unsupported file: $entry${Reset}"
        }
    } else {
        Write-Host "${CtpYellow}[!] Skipping invalid path: $entry${Reset}"
    }
}

if (-not $OutputDir) { throw 'No valid source paths found.' }

$TotalFiles = $Archives.Count
if ($TotalFiles -eq 0) {
    Write-Host "${CtpYellow}[!] No supported comic archives found.${Reset}"
    exit 0
}

# --- Filename cleanup ---------------------------------------------------------
# Strips release-group tags in (), [], {} or <> and collapses whitespace.
$RegexGroups = '[\w ]+-Empire|Fan Made|Empire Syndicate|Son of Ultron-Empire|Digital HC|Deathglobe-GetComics|The Last Kryptonian-DCP|Pyrate-DCP|Marika-Empire|Zone-Empire|digital-Empire|Megan-Empire|Onyx-Empire|Empire|Minutemen Syndicate|Minutemen-Zone|Minutemen-PhD|Minutemen-DarthScanner|Minutemen-TheKid|Minutemen|Novus-Z|Novus-G|Novus|GetComics|GodMagnus|DCP|Kileko|Thorn|Phaze|BiteMe|Fawkes|Oroboros|TLK|Walkabout-DCP|Mephisto|digital|webrip|c2c|fixed|scan|HR'
$GroupTagRegex = [regex]::new("\s*[\(\[\{\<]($RegexGroups)[\)\]\}\>]\s*",
    [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)

function Get-CleanName {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$BaseName)

    $stripped = $GroupTagRegex.Replace($BaseName, ' ')
    $clean    = ($stripped -replace '\s+', ' ').Trim(' ', '-', '_')
    if ($clean) { return $clean }
    return $BaseName.Trim()    # name was only a tag; keep something usable
}

function Get-OutputPath {
    <# First free "<name>.cbz", "<name>_1.cbz", ... in Dir. A dry run passes Taken so it predicts the same suffixes. #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Dir,
        [Parameter(Mandatory)][string]$Name,
        [System.Collections.Generic.HashSet[string]]$Taken
    )

    $path = Join-Path $Dir "$Name.cbz"
    $n    = 1
    while ((Test-Path -LiteralPath $path) -or (Test-Path -LiteralPath "$path.part") -or
           ($null -ne $Taken -and $Taken.Contains($path))) {
        $path = Join-Path $Dir "${Name}_$n.cbz"
        $n++
    }
    if ($null -ne $Taken) { [void]$Taken.Add($path) }
    return $path
}

# --- Concurrency (scales to the host; no artificial ceiling) -------------------
$ramMb         = [System.GC]::GetGCMemoryInfo().TotalAvailableMemoryBytes / 1MB
$ThrottleLimit = [int][math]::Max(1, [math]::Min([math]::Floor($ramMb / 500),
                                                  [math]::Floor([Environment]::ProcessorCount * 0.75)))

# --- Dry run ------------------------------------------------------------------
if ($DryRun) {
    Write-Host "`n${CtpYellow}[*] DRY RUN ACTIVATED. Operations simulated.${Reset}`n"
    Write-Host "${CtpOverlay0}Calculated Concurrency Limit: $ThrottleLimit threads"
    Write-Host "Output Directory: $OutputDir${Reset}"
    if ($KeepOriginals) {
        Write-Host "${CtpOverlay0}[*] Originals would be preserved (-KeepOriginals).${Reset}"
    } else {
        Write-Host "${CtpYellow}[*] Originals would be moved to Recycle Bin upon successful conversion (kept where the Recycle Bin is unavailable).${Reset}"
    }
    Write-Host ''
    $planned = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($archive in $Archives) {
        Write-Host "${CtpText}IN : $($archive.FullName)${Reset}"
        Write-Host "${CtpSky}OUT: $(Get-OutputPath -Dir $OutputDirFor[$archive.FullName] -Name (Get-CleanName $archive.BaseName) -Taken $planned)${Reset}`n"
    }
    exit 0
}

# --- Environment setup ----------------------------------------------------------
New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null
$ErrorLogPath = Join-Path $OutputDir 'ComicDiet_Errors.log'
$BaseTemp     = $TempRoot

# A killed run (window closed, Ctrl+C) never reaches its cleanup. Sweep what it left
# behind; the 24h cutoff keeps a run that is still going in another window safe.
# Only GUID-named folders are touched, so a shared -TempRoot is never swept blindly.
$StaleCutoff = [datetime]::Now.AddHours(-24)
if (Test-Path -LiteralPath $BaseTemp -PathType Container) {
    Get-ChildItem -LiteralPath $BaseTemp -Directory -Force |
        Where-Object { $_.Name -match '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$' -and $_.LastWriteTime -lt $StaleCutoff } |
        Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
}
foreach ($outRoot in $OutputRoots) {
    if (Test-Path -LiteralPath $outRoot -PathType Container) {
        Get-ChildItem -LiteralPath $outRoot -Filter '*.cbz.part' -File -Recurse -ErrorAction SilentlyContinue |
            Where-Object { $_.LastWriteTime -lt $StaleCutoff } |
            Remove-Item -Force -ErrorAction SilentlyContinue
    }
}

$Cancelled = $false

function Test-Cancelled {
    return [bool]($CancelFile -and (Test-Path -LiteralPath $CancelFile))
}

function Assert-NotCancelled {
    if (Test-Cancelled) { throw [System.OperationCanceledException]::new() }
}

function Assert-FreeSpace {
    <# Throws when the temp or output drive clearly cannot hold this archive. An estimate, not a guarantee. #>
    param([long]$ArchiveBytes, [string]$OutDir)

    $margin   = 100MB
    $needTemp = 2 * $ArchiveBytes + $margin      # extracted pages (about the archive size) plus headroom
    $needOut  = $ArchiveBytes + $margin          # the new .cbz
    $tempRoot = [System.IO.Path]::GetPathRoot([System.IO.Path]::GetFullPath($BaseTemp))
    $outRoot  = [System.IO.Path]::GetPathRoot([System.IO.Path]::GetFullPath($OutDir))

    $checks = if ($tempRoot -eq $outRoot) {
        @(@{ Path = $BaseTemp; Need = $needTemp + $needOut; Label = 'working/output drive' })
    } else {
        @(@{ Path = $BaseTemp; Need = $needTemp; Label = 'temp drive' },
          @{ Path = $OutDir;   Need = $needOut;  Label = 'output drive' })
    }
    foreach ($c in $checks) {
        $free = Get-FreeSpace -Path $c.Path
        if ($null -ne $free -and $free -lt $c.Need) {
            throw "Not enough free space on the $($c.Label) (need about $(Format-ByteSize $c.Need), free $(Format-ByteSize $free))."
        }
    }
}

function Invoke-SevenZip {
    <# Runs 7z with a real argument list (no hand-quoted string) and stops promptly on cancel. #>
    param(
        [Parameter(Mandatory)][string[]]$Arguments,
        [string]$WorkingDirectory
    )

    $psi = [System.Diagnostics.ProcessStartInfo]::new($PathTo7z)
    foreach ($a in $Arguments) { $psi.ArgumentList.Add($a) }
    if ($WorkingDirectory) { $psi.WorkingDirectory = $WorkingDirectory }
    $psi.UseShellExecute        = $false
    $psi.CreateNoWindow         = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError  = $true

    $p = [System.Diagnostics.Process]::Start($psi)
    try {
        $stdout = $p.StandardOutput.ReadToEndAsync()
        $stderr = $p.StandardError.ReadToEndAsync()
        while (-not $p.WaitForExit(500)) {
            if (Test-Cancelled) {
                try { $p.Kill($true) } catch { Write-Verbose "7z already exited: $_" }
                throw [System.OperationCanceledException]::new()
            }
        }
        $p.WaitForExit()
        [void]$stdout.GetAwaiter().GetResult()
        $detail = ($stderr.GetAwaiter().GetResult() -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -First 1)
        return [pscustomobject]@{ ExitCode = $p.ExitCode; Detail = "$detail".Trim() }
    } finally {
        $p.Dispose()
    }
}

$TotalOriginalBytes  = 0L
$TotalOptimizedBytes = 0L
$Counter             = 0
$SuccessCount        = 0
$FailCount           = 0
$TrashCount          = 0
$TrashFailures       = 0
$RecycleSkipped      = 0
$SuccessfulOriginals = [System.Collections.Generic.List[string]]::new()
$FailedArchives      = [System.Collections.Generic.List[pscustomobject]]::new()
$Clock               = [System.Diagnostics.Stopwatch]::StartNew()

$TotalInputMb      = [math]::Round((($Archives | Measure-Object -Property Length -Sum).Sum / 1MB), 2)
$OriginalsBehavior = if ($KeepOriginals) { 'Preserved (-KeepOriginals)' } else { 'Move to Recycle Bin on success' }

function Get-Timestamp { [datetime]::Now.ToString('yyyy-MM-dd HH:mm:ss') }

function Write-ErrorLog {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string[]]$Line)
    # Never throws: a log that cannot be written must not abort the run or its cleanup.
    try {
        Add-Content -LiteralPath $ErrorLogPath -Value $Line -Encoding utf8 -ErrorAction Stop
    } catch {
        Write-Host "${CtpYellow}[!] Could not write the error log: $($_.Exception.Message)${Reset}"
        foreach ($l in $Line) { Write-Host "${CtpOverlay0}    $l${Reset}" }
    }
}

# ASCII logo (figlet "standard"). Single quotes keep backslashes literal; '' is an apostrophe.
$Logo = @(
    '  ____                _      ____  _      _   ',
    ' / ___|___  _ __ ___ (_) ___|  _ \(_) ___| |_ ',
    '| |   / _ \| ''_ ` _ \| |/ __| | | | |/ _ \ __|',
    '| |__| (_) | | | | | | | (__| |_| | |  __/ |_ ',
    ' \____\___/|_| |_| |_|_|\___|____/|_|\___|\__|'
)
$LogoColors = @($CtpMauve, $CtpMauve, $CtpLavender, $CtpSky, $CtpSky)

if ($Compact) {
    # The GUI already shows the source and options; one line is all the log needs.
    $fileWord = if ($TotalFiles -eq 1) { 'file' } else { 'files' }
    Write-Host "${CtpOverlay0}$TotalFiles $fileWord, $TotalInputMb MB, $ThrottleLimit threads${Reset}`n"
} else {
    Write-Host ''
    Write-Host "${CtpMauve}$Border${Reset}"
    for ($i = 0; $i -lt $Logo.Count; $i++) {
        Write-Host "$($LogoColors[$i])$($Logo[$i])${Reset}"
    }
    $tagline = "Comic Archive Optimization Suite v$ComicDietVersion"
    Write-Host "${CtpOverlay0}$(' ' * [math]::Max(0, [int](($Border.Length - $tagline.Length) / 2)))$tagline${Reset}"
    Write-Host "${CtpMauve}$Border${Reset}"
    $sourceDisplay = if ($Source.Count -eq 1) { $Source[0] } else { "$($Source.Count) sources" }
    Write-Host "${CtpText} Source      : ${CtpOverlay0}$sourceDisplay${Reset}"
    $outputDisplay = if ($OutputRoots.Count -gt 1) { "$OutputDir (+$($OutputRoots.Count - 1) more)" } else { $OutputDir }
    Write-Host "${CtpText} Output      : ${CtpOverlay0}$outputDisplay${Reset}"
    Write-Host "${CtpText} Archives    : $TotalFiles files ${CtpOverlay0}($TotalInputMb MB)${Reset}"
    Write-Host "${CtpText} Concurrency : $ThrottleLimit threads${Reset}"
    Write-Host "${CtpText} Originals   : ${CtpYellow}$OriginalsBehavior${Reset}"
    Write-Host "${CtpMauve}$Border${Reset}"
    Write-Host ''
}

# Runs from the finally block so the summary appears on every exit path.
function Write-ComicDietSummary {
    if ($script:TotalFiles -le 0) { return }

    $savedBytes = $script:TotalOriginalBytes - $script:TotalOptimizedBytes
    $savedMb    = [math]::Round($savedBytes / 1MB, 2)
    $pctSaved   = if ($script:TotalOriginalBytes -gt 0) {
        [math]::Round(($savedBytes / $script:TotalOriginalBytes) * 100, 1)
    } else { 0 }
    $runtime = Format-Duration $script:Clock.Elapsed

    if ($script:ShowProgress) {
        Write-Progress -Activity 'ComicDiet Pipeline' -Completed
        Write-Progress -Activity 'Image Optimization' -Completed -Id 2
    }

    if ($script:FailedArchives.Count -gt 0) {
        Write-Host "`n${CtpRed}$Border${Reset}"
        Write-Host "${CtpRed}                FAILED ARCHIVES                ${Reset}"
        Write-Host "${CtpRed}$Border${Reset}"
        foreach ($failed in $script:FailedArchives) {
            Write-Host "${CtpRed} -${Reset} ${CtpText}$($failed.Name)${Reset}"
            Write-Host "   ${CtpOverlay0}$($failed.Reason)${Reset}"
        }
    }

    $resultColor = if ($savedBytes -gt 0) { $CtpGreen } else { $CtpYellow }
    if ($script:Compact) {
        # The GUI status bar carries the totals; the log only needs what needs attention.
        if ($script:TrashCount -gt 0) {
            Write-Host "${CtpYellow}~~ $script:TrashCount original(s) moved to the Recycle Bin${Reset}"
        }
        if ($script:RecycleSkipped -gt 0) {
            Write-Host "${CtpYellow}!! $script:RecycleSkipped original(s) kept (no usable Recycle Bin)${Reset}"
        }
        if ($script:TrashFailures -gt 0) {
            Write-Host "${CtpRed}XX $script:TrashFailures original(s) could not be recycled${Reset}"
        }
        if ($script:Cancelled) {
            Write-Host "${CtpYellow}!! Cancelled before finishing${Reset}"
        }
    } else {
    Write-Host "`n${CtpMauve}$Border${Reset}"
    Write-Host "${CtpSky}             COMICDIET BATCH SUMMARY           ${Reset}"
    Write-Host "${CtpMauve}$Border${Reset}"
    Write-Host "${CtpText} Files Queued    : $script:TotalFiles${Reset}"
    Write-Host "${CtpGreen} Succeeded       : $script:SuccessCount${Reset}"
    if ($script:FailCount -gt 0) {
        Write-Host "${CtpRed} Failed          : $script:FailCount${Reset}"
    } else {
        Write-Host "${CtpOverlay0} Failed          : 0${Reset}"
    }
    Write-Host "${CtpOverlay0} Original Size   : $([math]::Round($script:TotalOriginalBytes / 1MB, 2)) MB${Reset}"
    Write-Host "${CtpLavender} Optimized Size  : $([math]::Round($script:TotalOptimizedBytes / 1MB, 2)) MB${Reset}"
    Write-Host "${resultColor} Space Reclaimed : $savedMb MB${Reset}"
    Write-Host "${resultColor} Total Reduction : $pctSaved %${Reset}"
    try {
        $lifetime = Get-SavingsTotal
        if ($lifetime.Archives -gt 0) {
            Write-Host "${CtpMauve} Lifetime Saved  : $(Format-ByteSize $lifetime.SavedBytes) ($($lifetime.Archives) $(if ($lifetime.Archives -eq 1) { 'comic' } else { 'comics' }))${Reset}"
        }
    } catch {
        Write-Verbose "Lifetime stats unavailable: $_"
    }
    if ($script:TrashCount -gt 0) {
        Write-Host "${CtpYellow} Originals Recycled: $script:TrashCount (Recycle Bin)${Reset}"
    }
    if ($script:RecycleSkipped -gt 0) {
        Write-Host "${CtpYellow} Originals Kept  : $script:RecycleSkipped (no usable Recycle Bin)${Reset}"
    }
    if ($script:TrashFailures -gt 0) {
        Write-Host "${CtpRed} Recycle Failures : $script:TrashFailures${Reset}"
    }
    if ($script:Cancelled) {
        Write-Host "${CtpYellow} Run was cancelled before finishing.${Reset}"
    }
    Write-Host "${CtpText} Total Runtime   : $runtime${Reset}"
    Write-Host "${CtpMauve}$Border${Reset}`n"
    }

    # One stable, machine-readable line so the GUI never has to scrape the text above.
    if ($script:EmitSummary) {
        $payload = [ordered]@{
            succeeded      = $script:SuccessCount
            failed         = $script:FailCount
            cancelled      = [bool]$script:Cancelled
            originalBytes  = $script:TotalOriginalBytes
            optimizedBytes = $script:TotalOptimizedBytes
            savedBytes     = $savedBytes
            percent        = $pctSaved
            outputDir      = $script:OutputDir
        }
        Write-Host ('@@SUMMARY@@ ' + ($payload | ConvertTo-Json -Compress))
    }
}

try {
    foreach ($archive in $Archives) {
        if (Test-Cancelled) { $Cancelled = $true; break }
        $archiveClock = [System.Diagnostics.Stopwatch]::StartNew()
        $Counter++
        $percentage = [math]::Round(($Counter / $TotalFiles) * 100)

        if ($ShowProgress) {
            if ($Counter -gt 1) {
                $avgSeconds = $Clock.Elapsed.TotalSeconds / ($Counter - 1)
                $eta        = [TimeSpan]::FromSeconds($avgSeconds * ($TotalFiles - ($Counter - 1)))
                $activity   = "ComicDiet Pipeline [$Counter/$TotalFiles | elapsed $(Format-Duration $Clock.Elapsed) | ETA $(Format-Duration $eta)]"
            } else {
                $activity   = "ComicDiet Pipeline [$Counter/$TotalFiles | calculating ETA...]"
            }
            Write-Progress -Activity $activity -Status "Processing: $($archive.Name)" -PercentComplete $percentage
        }

        # Work in a portable folder next to the script by default (avoids AppData / AV heuristics).
        $tempDir = Join-Path $BaseTemp ([guid]::NewGuid().ToString())

        # Collision-safe output name, in this archive's own (mirrored) output folder
        $archiveOutDir = $OutputDirFor[$archive.FullName]
        $finalOutPath  = Get-OutputPath -Dir $archiveOutDir -Name (Get-CleanName $archive.BaseName)
        $partPath      = "$finalOutPath.part"

        $imageErrors = [System.Collections.Concurrent.ConcurrentQueue[string]]::new()

        try {
            Assert-FreeSpace -ArchiveBytes $archive.Length -OutDir $archiveOutDir
            New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
            New-Item -ItemType Directory -Path $archiveOutDir -Force | Out-Null

            # Stage 1: extract
            Write-Host "${CtpPeach}[$percentage%] $IcoExtract  EXTRACTING:${Reset} $($archive.Name)"
            $extract = Invoke-SevenZip -Arguments @('x', $archive.FullName, "-o$tempDir", '-p-', '-y', '-bso0', '-bsp0')
            if ($extract.ExitCode -ne 0) {
                $why = if ($extract.Detail) { " ($($extract.Detail))" } else { '' }
                throw "Extraction failed or archive is password-protected.$why"
            }
            Assert-NotCancelled

            # Stage 2: sanitize
            Write-Host "${CtpOverlay0}[$percentage%] $IcoSanitize  SANITIZING: Purging system artifacts...${Reset}"
            Get-ChildItem -LiteralPath $tempDir -Directory -Recurse -Force |
                Where-Object { $_.Name -eq '__MACOSX' } |
                Remove-Item -Recurse -Force

            # Stage 3: one pass over the extracted files - drop junk, classify the rest.
            # WebP is preserved untouched.
            $webpCount = 0
            $images    = [System.Collections.Generic.List[System.IO.FileInfo]]::new()
            foreach ($file in Get-ChildItem -LiteralPath $tempDir -File -Recurse -Force) {
                if ($JunkFileName.Contains($file.Name) -or $file.Name.StartsWith('._')) {
                    Remove-Item -LiteralPath $file.FullName -Force
                } elseif ($ImageExtension.Contains($file.Extension)) {
                    $images.Add($file)
                } elseif ($file.Extension -eq '.webp') {
                    $webpCount++
                }
            }
            if ($webpCount -gt 0) {
                Write-Host "${CtpTeal}[$percentage%] $IcoWebP  INFO      :${Reset} $webpCount WebP image(s) will be preserved as-is."
            }

            # Stage 4: optimize in parallel
            $totalImages = $images.Count
            Write-Host "${CtpSky}[$percentage%] $IcoOptimize  OPTIMIZING:${Reset} Dispatching $totalImages image(s) to Jpegli ($ThrottleLimit threads)..."

            $doneCounter = [int[]]::new(1)

            $images | ForEach-Object -Parallel {
                $img      = $_
                $ext      = $img.Extension.ToLowerInvariant()
                # Unique per image: two images sharing a base name (x.jpg and x.png) must not
                # share a temp file, and the name must never match a real page in the archive.
                $tmpTag   = [guid]::NewGuid().ToString('N').Substring(0, 8)
                $outFile  = Join-Path $img.DirectoryName "$($img.BaseName).cdtmp-$tmpTag.jpg"
                $counter  = $using:doneCounter
                $total    = $using:totalImages
                $errors   = $using:imageErrors
                $progress = $using:ShowProgress
                $cancel   = $using:CancelFile
                $process  = $null

                try {
                    if ($cancel -and [System.IO.File]::Exists($cancel)) { return }   # cancelled: skip the rest quickly
                    # Alpha guard: PNG colour types 4 and 6 carry transparency, which JPEG cannot hold.
                    if ($ext -eq '.png') {
                        $header = [byte[]]::new(26)
                        $stream = [System.IO.File]::OpenRead($img.FullName)
                        try { $read = $stream.Read($header, 0, 26) } finally { $stream.Dispose() }
                        if ($read -ge 26 -and $header[25] -in 4, 6) { return }
                    }

                    $psi = [System.Diagnostics.ProcessStartInfo]::new($using:PathToCjpegli)
                    foreach ($arg in $img.FullName, $outFile, '-d', '1.0', '--chroma_subsampling=444') {
                        $psi.ArgumentList.Add($arg)
                    }
                    $psi.RedirectStandardOutput = $true
                    $psi.RedirectStandardError  = $true
                    $psi.UseShellExecute        = $false
                    $psi.CreateNoWindow         = $true

                    $process = [System.Diagnostics.Process]::Start($psi)
                    try { $process.PriorityClass = 'BelowNormal' } catch { Write-Verbose 'Could not lower priority (process already exited).' }   # process may already have exited

                    $stderrTask = $process.StandardError.ReadToEndAsync()
                    $stdoutTask = $process.StandardOutput.ReadToEndAsync()

                    if (-not $process.WaitForExit(60000)) {
                        $process.Kill($true)
                        throw 'Timeout (60s)'
                    }
                    $stderr = $stderrTask.GetAwaiter().GetResult()
                    [void]$stdoutTask.GetAwaiter().GetResult()

                    if ($process.ExitCode -ne 0) {
                        $detail = if ([string]::IsNullOrWhiteSpace($stderr)) { '' } else { ": $($stderr.Trim())" }
                        throw "exit $($process.ExitCode)$detail"
                    }

                    # Size-regression guard: keep Jpegli output only when it is smaller.
                    if ([System.IO.File]::Exists($outFile)) {
                        $outSize = ([System.IO.FileInfo]::new($outFile)).Length
                        $target  = if ($ext -eq '.png') {
                            Join-Path $img.DirectoryName "$($img.BaseName).jpg"
                        } else {
                            $img.FullName
                        }
                        # A PNG must not overwrite a different, already-existing JPEG.
                        $blocked = ($ext -eq '.png') -and [System.IO.File]::Exists($target)

                        if ($outSize -lt $img.Length -and -not $blocked) {
                            [System.IO.File]::Delete($img.FullName)
                            [System.IO.File]::Move($outFile, $target, $true)
                        } else {
                            [System.IO.File]::Delete($outFile)
                        }
                    }
                } catch {
                    if ([System.IO.File]::Exists($outFile)) {
                        try { [System.IO.File]::Delete($outFile) } catch { Write-Verbose "Could not delete $outFile" }
                    }
                    $errors.Enqueue("IMG: $($img.FullName) -> $_")
                } finally {
                    if ($null -ne $process) { $process.Dispose() }
                    $done = [System.Threading.Interlocked]::Increment([ref]$counter[0])
                    # Throttle UI refreshes to avoid buffer tearing.
                    if ($progress -and $total -gt 0 -and ($done % 5 -eq 0 -or $done -eq $total)) {
                        Write-Progress -Activity 'Image Optimization' -Status "Encoding... ($done / $total)" `
                            -PercentComplete ([math]::Round(($done / $total) * 100)) -Id 2
                    }
                }
            } -ThrottleLimit $ThrottleLimit

            if ($ShowProgress) { Write-Progress -Activity 'Image Optimization' -Completed -Id 2 }
            Assert-NotCancelled

            # Flush per-image errors to the log (first 5 only, one batched write).
            if ($imageErrors.Count -gt 0) {
                $errorList = $imageErrors.ToArray()
                $errorCap  = 5
                $logLines  = [System.Collections.Generic.List[string]]::new()
                $logLines.Add("[$(Get-Timestamp)] Archive: $($archive.FullName) -> $($errorList.Count) image error(s)")
                foreach ($line in $errorList | Select-Object -First $errorCap) { $logLines.Add("  $line") }
                if ($errorList.Count -gt $errorCap) {
                    $logLines.Add("  ...and $($errorList.Count - $errorCap) additional image errors suppressed.")
                }
                Write-ErrorLog -Line $logLines
            }

            # Defensive sweep: no temp encoder leftovers may reach the repack (AV can lock fresh files).
            # The pattern is unique to this tool, so genuine pages are never touched.
            Get-ChildItem -LiteralPath $tempDir -Filter '*.cdtmp-*.jpg' -Recurse -File -Force -ErrorAction SilentlyContinue |
                Remove-Item -Force -ErrorAction SilentlyContinue

            # Stage 5: repack as a stored (uncompressed) zip; images are already compressed.
            # Written to name.cbz.part and renamed only after verification, so a killed run
            # never leaves a half-written file that looks like a finished .cbz.
            $expectedFiles = @(Get-ChildItem -LiteralPath $tempDir -File -Recurse -Force).Count
            if ($expectedFiles -eq 0) { throw 'Archive contained no files.' }

            Write-Host "${CtpLavender}[$percentage%] $IcoRepack  REPACKING :${Reset} $($archive.Name)"
            # -mcu=on stores non-ASCII file names as UTF-8 so every reader shows them correctly.
            $pack = Invoke-SevenZip -WorkingDirectory $tempDir `
                -Arguments @('a', '-tzip', $partPath, '.\*', '-mx0', '-mcu=on', '-bso0', '-bsp0')
            if ($pack.ExitCode -ne 0) {
                $why = if ($pack.Detail) { " ($($pack.Detail))" } else { '' }
                throw "Repacking failure.$why"
            }

            # Stage 6: verify before the original is ever queued for the Recycle Bin.
            $test = Invoke-SevenZip -Arguments @('t', $partPath, '-bso0', '-bsp0')
            if ($test.ExitCode -ne 0) { throw 'Output failed the integrity test.' }
            $zip = [System.IO.Compression.ZipFile]::OpenRead($partPath)
            try { $actualFiles = @($zip.Entries | Where-Object { $_.Name }).Count } finally { $zip.Dispose() }
            if ($actualFiles -ne $expectedFiles) {
                throw "Output has $actualFiles file(s) but $expectedFiles were expected."
            }
            Move-Item -LiteralPath $partPath -Destination $finalOutPath

            $finalSize = (Get-Item -LiteralPath $finalOutPath).Length
            # Only successful archives count towards the totals, so failures cannot inflate "reclaimed".
            $TotalOriginalBytes  += $archive.Length
            $TotalOptimizedBytes += $finalSize
            $SuccessCount++
            $SuccessfulOriginals.Add($archive.FullName)

            # Recorded per archive (not at the end) so an interrupted run keeps its savings.
            try {
                Add-SavingsRecord -Name $archive.Name -OriginalBytes $archive.Length -OptimizedBytes $finalSize
            } catch {
                Write-ErrorLog -Line "[$(Get-Timestamp)] HISTORY WRITE FAILED: $_"
            }

            $inMb     = [math]::Round($archive.Length / 1MB, 2)
            $outMb    = [math]::Round($finalSize / 1MB, 2)
            $pct      = if ($archive.Length -gt 0) { [math]::Round((($archive.Length - $finalSize) / $archive.Length) * 100, 1) } else { 0 }
            $pctText  = if ($pct -ge 0) { "-$pct%" } else { "+$([math]::Abs($pct))%" }
            $errMark  = if ($imageErrors.Count -gt 0) { " ${CtpYellow}($($imageErrors.Count) image errors)${Reset}" } else { '' }
            Write-Host ("${CtpGreen}[$percentage%] $IcoSuccess  SUCCESS [$(Format-Duration $archiveClock.Elapsed)]:${Reset} " +
                "$(Split-Path -Leaf $finalOutPath) ${CtpOverlay0}($inMb MB > $outMb MB, $pctText)${Reset}$errMark`n")
        } catch [System.OperationCanceledException] {
            $Cancelled = $true
            Write-Host "${CtpYellow}[!] CANCELLED: $($archive.Name) (partial output removed)${Reset}`n"
            # Only the .part file: the finished name exists only once verified, and must stay.
            if (Test-Path -LiteralPath $partPath) { Remove-Item -LiteralPath $partPath -Force -ErrorAction SilentlyContinue }
            break
        } catch {
            $FailCount++
            $reason = ("$_" -replace '\s+', ' ').Trim()
            $FailedArchives.Add([pscustomobject]@{ Name = $archive.Name; Reason = $reason })
            Write-ErrorLog -Line "[$(Get-Timestamp)] ARCHIVE: $($archive.FullName): $_"
            Write-Host "${CtpRed}[$percentage%] $IcoFailed  FAILED  [$(Format-Duration $archiveClock.Elapsed)]:${Reset} $($archive.Name). Check error log.`n"
            # A half-written output is worse than none. Only the .part file: a verified .cbz is
            # never deleted here, because its original may already be queued for the Recycle Bin.
            if (Test-Path -LiteralPath $partPath) { Remove-Item -LiteralPath $partPath -Force -ErrorAction SilentlyContinue }
        } finally {
            if (Test-Path -LiteralPath $tempDir) {
                Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    # Recycle originals of successful conversions
    if ($Cancelled -and $SuccessfulOriginals.Count -gt 0) {
        Write-Host "${CtpYellow}[*] Cancelled: all originals were kept, including the $($SuccessfulOriginals.Count) already converted.${Reset}"
    }
    if (-not $KeepOriginals -and -not $Cancelled -and $SuccessfulOriginals.Count -gt 0) {
        if (-not $Compact) {   # compact mode reports the outcome once, in the summary
            Write-Host "${CtpYellow}[*] $IcoTrash  Moving $($SuccessfulOriginals.Count) original archive(s) to Recycle Bin...${Reset}"
        }
        foreach ($original in $SuccessfulOriginals) {
            # Network and removable drives have no Recycle Bin, and a bin that is turned off or
            # smaller than the file deletes it permanently. Keep the original in all those cases.
            if (-not (Test-RecycleBinSupported -Path $original)) {
                $RecycleSkipped++
                Write-Host "${CtpYellow}[!] Kept (the Recycle Bin here would delete it permanently): $original${Reset}"
                Write-ErrorLog -Line "[$(Get-Timestamp)] ORIGINAL KEPT (no usable Recycle Bin for this file): $original"
                continue
            }
            try {
                [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($original, 'OnlyErrorDialogs', 'SendToRecycleBin')
                $TrashCount++
            } catch {
                $TrashFailures++
                Write-ErrorLog -Line "[$(Get-Timestamp)] RECYCLE FAILED: $original -> $_"
            }
        }
    }
} finally {
    Write-ComicDietSummary
}

if ($Cancelled) { exit 2 }
if ($FailCount -gt 0) { exit 1 }
exit 0
