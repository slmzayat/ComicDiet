#Requires -Version 5.1
<#
.SYNOPSIS
    ComicDiet Setup - one-time installer and dependency bootstrapper.
.DESCRIPTION
    Run once after cloning or downloading ComicDiet. Safe to re-run; every step is idempotent.

      1. Relaunches in PowerShell 7 (installing it via winget when missing).
      2. Leaves your execution policy alone (ComicDiet's launchers bypass it per process).
      3. Unblocks the .ps1 files (needed after a ZIP download).
      4. Installs 7-Zip via winget when missing.
      5. Downloads cjpegli.exe from the newest libjxl release that still ships it,
         verifies the release's SHA-256 digest, and places it in scripts\.
      6. Optionally adds a folder right-click entry and a Desktop shortcut.
      7. Creates Uninstall.lnk in the repo root.
.EXAMPLE
    PS> .\setup.ps1
#>

[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot 'ComicDiet.Common.ps1')

# winget exit code for "already installed / no applicable upgrade".
$WingetAlreadyInstalled = -1978335189

# -------------------------------------------------------------------------
# Output helpers
# -------------------------------------------------------------------------
function Write-Header {
    Write-Host ''
    Write-Host "${CtpMauve}$Border${Reset}"
    Write-Host "${CtpSky}          COMICDIET SETUP INSTALLER          ${Reset}"
    Write-Host "${CtpMauve}$Border${Reset}"
    Write-Host "${CtpOverlay0}   Installing dependencies for ComicDiet     ${Reset}"
    Write-Host "${CtpMauve}$Border${Reset}"
    Write-Host ''
}

function Write-Step {
    param(
        [Parameter(Mandatory)]
        [ValidateSet('OK', 'Warn', 'Fail', 'Info')]
        [string]$Level,

        [Parameter(Mandatory)]
        [string]$Label,

        [string]$Detail = ''
    )

    $style = switch ($Level) {
        'OK'   { @{ Color = $CtpGreen;    Tag = '[ OK ]' } }
        'Warn' { @{ Color = $CtpYellow;   Tag = '[ !! ]' } }
        'Fail' { @{ Color = $CtpRed;      Tag = '[ XX ]' } }
        'Info' { @{ Color = $CtpLavender; Tag = '[ >> ]' } }
    }
    $suffix = if ($Detail) { " ${CtpOverlay0}$Detail${Reset}" } else { '' }
    Write-Host "$($style.Color)$($style.Tag)${Reset} ${CtpText}$Label${Reset}$suffix"
}

function Write-Indent {
    param([Parameter(Mandatory)][string]$Text)
    Write-Host "        ${CtpOverlay0}$Text${Reset}"
}

function Exit-Setup {
    <# Prints guidance, waits for Enter so the window stays readable, then exits. #>
    param(
        [Parameter(Mandatory)][string]$Label,
        [string[]]$Hint = @(),
        [int]$ExitCode = 1
    )
    Write-Step -Level Fail -Label $Label
    foreach ($line in $Hint) { Write-Indent $line }
    Write-Host ''
    Read-Host 'Press Enter to exit' | Out-Null
    exit $ExitCode
}

function Install-WingetPackage {
    param([Parameter(Mandatory)][string]$Id)

    & winget install --id $Id --silent --accept-source-agreements --accept-package-agreements
    if ($LASTEXITCODE -notin 0, $WingetAlreadyInstalled) {
        throw "winget exited with code $LASTEXITCODE while installing $Id."
    }
}

# -------------------------------------------------------------------------
# Step 0: make sure we run under PowerShell 7+
# Install.bat starts the built-in Windows PowerShell 5.1, which is enough to
# get here. The remaining steps and the app itself need PowerShell 7.4+.
# -------------------------------------------------------------------------
if ($PSVersionTable.PSVersion -lt [version]'7.4') {
    $pwsh = Find-PowerShell7

    if (-not $pwsh) {
        Write-Header
        if (-not (Get-Command -Name winget -ErrorAction SilentlyContinue)) {
            Exit-Setup -Label 'winget not available' `
                -Hint "Install 'App Installer' from the Microsoft Store, then re-run."
        }

        Write-Step -Level Info -Label 'PowerShell 7 not found' -Detail 'Installing via winget...'
        try {
            Install-WingetPackage -Id 'Microsoft.PowerShell'
        } catch {
            Exit-Setup -Label 'PowerShell 7 installation failed' -Hint "$_"
        }
        Write-Step -Level OK -Label 'PowerShell 7 installed'

        $pwsh = Find-PowerShell7
        if (-not $pwsh) {
            Exit-Setup -Label 'PowerShell 7 installed but not found yet' `
                -Hint 'Close this window and double-click Install.bat again.' -ExitCode 0
        }
    }

    & $pwsh -NoProfile -ExecutionPolicy Bypass -File $PSCommandPath
    exit $LASTEXITCODE
}

# -------------------------------------------------------------------------
# Running in PowerShell 7.4+
# -------------------------------------------------------------------------
$ScriptDir    = $PSScriptRoot
$RepoRoot     = Split-Path -Path $ScriptDir -Parent
$MainScript   = Join-Path $ScriptDir 'ComicDiet.ps1'
$CliScript    = Join-Path $ScriptDir 'ComicDiet-CLI.ps1'
$CjpegliPath  = Join-Path $ScriptDir 'cjpegli.exe'
$LauncherBat  = Join-Path $RepoRoot  'ComicDiet.bat'
$UninstallBat = Join-Path $ScriptDir 'Uninstall.bat'
$UninstallLnk = Join-Path $RepoRoot  'Uninstall.lnk'
$CustomIcon   = Join-Path $ScriptDir 'ComicDiet.ico'
$ContextKey   = 'HKCU:\Software\Classes\Directory\shell\ComicDiet'
$FallbackIcon = Join-Path $env:SystemRoot 'System32\imageres.dll,13'
$IconLocation = if (Test-Path -LiteralPath $CustomIcon) { "$CustomIcon,0" } else { $FallbackIcon }

Write-Header

# -------------------------------------------------------------------------
# Step 1: execution policy (deliberately not modified: every launcher passes
# -ExecutionPolicy Bypass for its own process, so a persistent change is not needed
# and would weaken a stricter policy such as AllSigned)
# -------------------------------------------------------------------------
Write-Step -Level OK -Label 'Execution policy' -Detail 'Left unchanged (launchers bypass it per process only)'

# -------------------------------------------------------------------------
# Step 2: unblock downloaded scripts (removes the Zone.Identifier stream)
# -------------------------------------------------------------------------
Write-Step -Level Info -Label 'Unblocking script files...'
$unblocked = 0
foreach ($file in Get-ChildItem -LiteralPath $ScriptDir -Filter '*.ps1' -File) {
    if (Get-Item -LiteralPath $file.FullName -Stream Zone.Identifier -ErrorAction SilentlyContinue) {
        Unblock-File -LiteralPath $file.FullName
        $unblocked++
    }
}
if ($unblocked -gt 0) {
    Write-Step -Level OK -Label 'Script files unblocked' -Detail "$unblocked file(s)"
} else {
    Write-Step -Level OK -Label 'Script files' -Detail 'No unblocking needed'
}

# -------------------------------------------------------------------------
# Step 3: 7-Zip
# -------------------------------------------------------------------------
Write-Step -Level Info -Label 'Checking 7-Zip...'
$sevenZip = Find-SevenZip
if ($sevenZip) {
    Write-Step -Level OK -Label '7-Zip' -Detail "Found at $sevenZip"
} else {
    if (-not (Get-Command -Name winget -ErrorAction SilentlyContinue)) {
        Exit-Setup -Label 'winget not found' `
            -Hint "Install 'App Installer' from the Microsoft Store, or install 7-Zip from https://7-zip.org, then re-run."
    }
    Write-Step -Level Info -Label '7-Zip not found' -Detail 'Installing via winget...'
    try {
        Install-WingetPackage -Id '7zip.7zip'
    } catch {
        Exit-Setup -Label '7-Zip installation failed' -Hint "$_", 'Install it manually from https://7-zip.org and re-run.'
    }

    $sevenZip = Find-SevenZip
    if ($sevenZip) {
        Write-Step -Level OK -Label '7-Zip installed' -Detail $sevenZip
    } else {
        Write-Step -Level Warn -Label '7-Zip installed but not located yet' -Detail 'A shell restart may be needed'
    }
}

# -------------------------------------------------------------------------
# Step 4: cjpegli.exe
# libjxl dropped cjpegli.exe from its Windows builds after v0.11.x, so the
# newest release is not always usable. Walk releases newest-first and take
# the first whose Windows x64 zip contains it. A ranged read of the zip's
# central directory finds it without downloading the whole 40 MB archive.
# -------------------------------------------------------------------------
function Test-ZipContainsEntry {
    <# Ranged-reads the tail of a remote zip and looks for a file name in its central directory. #>
    param(
        [Parameter(Mandatory)][string]$Uri,
        [Parameter(Mandatory)][string]$EntryName,
        [Parameter(Mandatory)][long]$Size,
        [Parameter(Mandatory)][hashtable]$Headers
    )

    # The CDN rejects suffix ranges ("bytes=-N"), so ask for explicit offsets.
    $tail = [math]::Min($Size, 262144)
    $rangeHeaders = $Headers.Clone()
    $rangeHeaders['Range'] = "bytes=$($Size - $tail)-$($Size - 1)"
    try {
        $response = Invoke-WebRequest -Uri $Uri -Headers $rangeHeaders -ErrorAction Stop
        if ($response.StatusCode -ne 206) { return $null }   # range ignored: caller falls back
        $text = [System.Text.Encoding]::Latin1.GetString([byte[]]$response.Content)
        return $text.Contains($EntryName)
    } catch {
        return $null                                         # unknown: caller falls back
    }
}

function Get-PinnedCjpegliHash {
    <# SHA-256 values of known-good cjpegli.exe builds, from scripts\cjpegli.sha256. #>
    $file = Join-Path $ScriptDir 'cjpegli.sha256'
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { return @() }
    foreach ($line in Get-Content -LiteralPath $file) {
        if ($line -match '^\s*(?<hex>[0-9a-fA-F]{64})\b') { $Matches['hex'].ToUpperInvariant() }
    }
}

function Install-Cjpegli {
    param([Parameter(Mandatory)][string]$Destination)

    $headers  = @{ 'User-Agent' = 'ComicDiet-Setup/2.0'; 'Accept' = 'application/vnd.github+json' }
    $releases = Invoke-RestMethod -Uri 'https://api.github.com/repos/libjxl/libjxl/releases?per_page=10' -Headers $headers

    foreach ($release in $releases) {
        if ($release.prerelease -or $release.draft) { continue }
        $tag = $release.tag_name

        # Prefer the static build: one self-contained exe, no DLL dependencies.
        $asset = $release.assets |
            Where-Object { $_.name -match 'windows' -and $_.name -match 'x64' -and $_.name -match '\.zip$' } |
            Sort-Object { $_.name -notmatch 'static' } |
            Select-Object -First 1
        if (-not $asset) { continue }

        $hasEntry = Test-ZipContainsEntry -Uri $asset.browser_download_url -EntryName 'cjpegli.exe' -Size $asset.size -Headers $headers
        if ($hasEntry -eq $false) {
            Write-Indent "$tag has no cjpegli.exe, trying an older release..."
            continue
        }

        $sizeMb = [math]::Round($asset.size / 1MB, 1)
        Write-Step -Level Info -Label "Downloading libjxl $tag" -Detail "$($asset.name) ($sizeMb MB)"

        $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) "ComicDiet_Setup_$([guid]::NewGuid())"
        New-Item -ItemType Directory -Path $tempDir | Out-Null
        try {
            $zipPath = Join-Path $tempDir $asset.name
            Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $zipPath -Headers $headers

            # GitHub publishes a per-asset digest ("sha256:<hex>"). Verify it when present.
            $digestProp = $asset.PSObject.Properties['digest']
            $digest     = if ($digestProp) { [string]$digestProp.Value } else { '' }
            $zipHash    = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash
            $digestOk   = $false
            if ($digest -match '^sha256:(?<hex>[0-9a-fA-F]{64})$') {
                if ($zipHash -ne $Matches['hex']) {
                    throw "SHA-256 mismatch for $($asset.name): expected $($Matches['hex']), got $zipHash."
                }
                $digestOk = $true
                Write-Step -Level OK -Label 'Download verified' -Detail "SHA-256 matches GitHub's published digest"
            } else {
                Write-Step -Level Warn -Label 'No published digest' -Detail "Zip SHA-256: $zipHash (the exe must match the pinned list instead)"
            }

            # Extract and verify inside the temp folder; only a verified exe is moved into place,
            # so an interrupted setup can never leave an unverified cjpegli.exe behind.
            $stagedExe = Join-Path $tempDir 'cjpegli.exe'
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            $zip = [System.IO.Compression.ZipFile]::OpenRead($zipPath)
            try {
                $entry = $zip.Entries | Where-Object { $_.Name -eq 'cjpegli.exe' } | Select-Object -First 1
                if (-not $entry) {
                    Write-Indent "$tag zip has no cjpegli.exe, trying an older release..."
                    continue
                }
                [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $stagedExe, $true)
            } finally {
                $zip.Dispose()
            }

            $exeHash = (Get-FileHash -LiteralPath $stagedExe -Algorithm SHA256).Hash
            $pinned  = $exeHash -in (Get-PinnedCjpegliHash)

            # Fail closed: install only what GitHub's digest or the pinned list vouches for.
            if (-not $digestOk -and -not $pinned) {
                throw "Could not verify cjpegli.exe from $tag (no published digest and the SHA-256 $exeHash is not in scripts\cjpegli.sha256). Nothing was installed."
            }
            Move-Item -LiteralPath $stagedExe -Destination $Destination -Force
        } finally {
            Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
        }

        if ($pinned) {
            Write-Step -Level OK -Label 'Pinned hash' -Detail 'cjpegli.exe matches scripts\cjpegli.sha256'
        } else {
            Write-Step -Level Info -Label 'Not in the pinned list' -Detail "Verified via GitHub's digest only (not listed in scripts\cjpegli.sha256)"
        }
        Write-Step -Level OK -Label 'cjpegli.exe installed' -Detail $Destination
        Write-Indent "Version : $tag"
        Write-Indent "SHA-256 : $exeHash"
        Write-Indent "Verify  : https://github.com/libjxl/libjxl/releases/tag/$tag"
        return
    }

    throw 'No recent libjxl release contains cjpegli.exe.'
}

Write-Step -Level Info -Label 'Checking cjpegli.exe...'
if (Test-Path -LiteralPath $CjpegliPath -PathType Leaf) {
    $presentHash = (Get-FileHash -LiteralPath $CjpegliPath -Algorithm SHA256).Hash
    if ($presentHash -in (Get-PinnedCjpegliHash)) {
        Write-Step -Level OK -Label 'cjpegli.exe' -Detail 'Already present, matches the pinned hash'
    } else {
        Write-Step -Level Warn -Label 'cjpegli.exe' -Detail 'Present but NOT in scripts\cjpegli.sha256 (unverified or modified)'
        Write-Indent 'Delete it and re-run setup to download a verified copy.'
    }
    Write-Indent "SHA-256: $presentHash"
    Write-Indent 'To upgrade, delete cjpegli.exe and re-run setup.'
} else {
    try {
        Install-Cjpegli -Destination $CjpegliPath
    } catch {
        Exit-Setup -Label 'cjpegli.exe download failed' -Hint @(
            "$_",
            'Check your internet connection and try again, or download it manually:',
            'https://github.com/libjxl/libjxl/releases/tag/v0.11.2  (jxl-x64-windows-static.zip, bin\cjpegli.exe)',
            "and place it in: $ScriptDir"
        )
    }
}

# -------------------------------------------------------------------------
# Step 5: folder right-click menu (optional, HKCU, no admin needed)
# -------------------------------------------------------------------------
Write-Host ''
$pwshExe        = Find-PowerShell7
# conhost --headless: the GUI opens without a console window (and without Windows Terminal).
$conhost        = Join-Path $env:SystemRoot 'System32\conhost.exe'
$contextCommand = "`"$conhost`" --headless `"$pwshExe`" -NoProfile -ExecutionPolicy Bypass -File `"$MainScript`" -Source `"%1`""
$commandKey     = "$ContextKey\command"

function Register-ContextMenu {
    New-Item -Path $ContextKey -Force | Out-Null
    Set-ItemProperty -LiteralPath $ContextKey -Name '(default)' -Value 'Optimize with ComicDiet'
    Set-ItemProperty -LiteralPath $ContextKey -Name 'Icon' -Value $IconLocation
    New-Item -Path $commandKey -Force | Out-Null
    Set-ItemProperty -LiteralPath $commandKey -Name '(default)' -Value $contextCommand
}

if (Test-Path -LiteralPath $ContextKey) {
    $registered = (Get-ItemProperty -LiteralPath $commandKey -Name '(default)' -ErrorAction SilentlyContinue).'(default)'
    if ($registered -eq $contextCommand) {
        Write-Step -Level OK -Label 'Context menu' -Detail "Already registered ('Optimize with ComicDiet')"
    } elseif (Read-YesNo -Prompt 'The folder right-click entry is out of date. Update it?') {
        try {
            Register-ContextMenu
            Write-Step -Level OK -Label 'Context menu updated'
        } catch {
            Write-Step -Level Warn -Label 'Context menu update failed' -Detail "$_"
        }
    }
} elseif (Read-YesNo -Prompt "Add 'Optimize with ComicDiet' to the folder right-click menu?") {
    try {
        Register-ContextMenu
        Write-Step -Level OK -Label 'Context menu registered' -Detail 'Right-click any folder > Optimize with ComicDiet'
    } catch {
        Write-Step -Level Warn -Label 'Context menu registration failed' -Detail "$_"
    }
} else {
    Write-Host "${CtpOverlay0}   Skipped. Re-run setup any time to add it.${Reset}"
}

# -------------------------------------------------------------------------
# Shortcut helper (COM objects are released explicitly)
# -------------------------------------------------------------------------
function Save-Shortcut {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Target,
        [Parameter(Mandatory)][string]$WorkingDirectory,
        [Parameter(Mandatory)][string]$Description,
        [Parameter(Mandatory)][string]$Icon,

        [ValidateSet(1, 7)][int]$WindowStyle = 1   # 1 normal, 7 minimized
    )

    $shell = New-Object -ComObject WScript.Shell
    try {
        $link = $shell.CreateShortcut($Path)
        $link.TargetPath       = $Target
        $link.WorkingDirectory = $WorkingDirectory
        $link.Description      = $Description
        $link.IconLocation     = $Icon
        $link.WindowStyle      = $WindowStyle
        $link.Save()
        [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($link)
    } finally {
        [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($shell)
    }
}

# -------------------------------------------------------------------------
# Step 6: Desktop shortcut (optional)
# -------------------------------------------------------------------------
Write-Host ''
if (Read-YesNo -Prompt 'Create a Desktop shortcut for ComicDiet?') {
    try {
        $desktopLink = Join-Path ([System.Environment]::GetFolderPath('Desktop')) 'ComicDiet.lnk'
        Save-Shortcut -Path $desktopLink -Target $LauncherBat -WorkingDirectory $RepoRoot `
            -Description 'ComicDiet - Comic Archive Optimizer' -Icon $IconLocation -WindowStyle 7   # the launcher's own window only flashes; keep it minimized
        Write-Step -Level OK -Label 'Desktop shortcut created' -Detail $desktopLink
    } catch {
        Write-Step -Level Warn -Label 'Shortcut creation failed' -Detail "$_"
    }
} else {
    Write-Host "${CtpOverlay0}   Skipped.${Reset}"
}

# -------------------------------------------------------------------------
# Step 7: Uninstall.lnk in the repo root (always created)
# shell32.dll index 31 is the recycle-bin icon on Windows 10/11.
# -------------------------------------------------------------------------
if (Test-Path -LiteralPath $UninstallBat) {
    try {
        # Working directory outside the repo: a process whose cwd is the folder blocks the
        # uninstaller from moving that folder to the Recycle Bin.
        Save-Shortcut -Path $UninstallLnk -Target $UninstallBat -WorkingDirectory ([System.IO.Path]::GetTempPath()) `
            -Description 'Uninstall ComicDiet' -Icon (Join-Path $env:SystemRoot 'System32\shell32.dll,31')
        Write-Step -Level OK -Label 'Uninstall shortcut created' -Detail $UninstallLnk
    } catch {
        Write-Step -Level Warn -Label 'Uninstall shortcut' -Detail "Could not create: $_"
    }
} else {
    Write-Step -Level Warn -Label 'Uninstall shortcut' -Detail 'scripts\Uninstall.bat not found, skipping'
}

# -------------------------------------------------------------------------
# Summary
# -------------------------------------------------------------------------
Write-Host ''
Write-Host "${CtpMauve}$Border${Reset}"
Write-Host "${CtpGreen}             SETUP COMPLETE                   ${Reset}"
Write-Host "${CtpMauve}$Border${Reset}"
Write-Host ''
Write-Host "${CtpText} ComicDiet is ready.${Reset}"
Write-Host ''
Write-Host "${CtpOverlay0}   Double-click ComicDiet.bat to open the app.${Reset}"
if (Test-Path -LiteralPath $ContextKey) {
    Write-Host "${CtpOverlay0}   Or right-click any folder > Optimize with ComicDiet${Reset}"
}
Write-Host ''
Write-Host "${CtpText} CLI (advanced):${Reset}"
Write-Host "${CtpOverlay0}   pwsh -File `"$CliScript`" -Source `"C:\Path\To\Comics`"${Reset}"
Write-Host ''
Write-Host "${CtpText} CLI flags:${Reset}"
Write-Host "${CtpOverlay0}   -DryRun        Preview without modifying files${Reset}"
Write-Host "${CtpOverlay0}   -KeepOriginals Skip moving originals to Recycle Bin${Reset}"
Write-Host ''
Write-Host "${CtpMauve}$Border${Reset}"
Write-Host ''

Read-Host 'Press Enter to exit' | Out-Null
