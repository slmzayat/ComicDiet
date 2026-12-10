#Requires -Version 7.4
<#
.SYNOPSIS
    ComicDiet - Comic Archive Optimizer (primary entry point)
.DESCRIPTION
    Drag-and-drop GUI for ComicDiet. Accepts folders and individual archives.
    Launches ComicDiet-CLI.ps1 as the optimization engine.

    Accepts an optional -Source parameter so it can be launched from the
    Windows Explorer context menu with a folder pre-populated.
#>

[CmdletBinding()]
param(
    # Optional: pre-populate source field (used by the Explorer context menu).
    [string]$Source = ''
)

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'ComicDiet.Common.ps1')

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# -------------------------------------------------------------------------
# Catppuccin Mocha palette
# Variable names follow the official Catppuccin style guide:
# https://github.com/catppuccin/catppuccin/blob/main/docs/style-guide.md
# Mauve is the primary accent (per the style guide's default).
# -------------------------------------------------------------------------
function ConvertTo-Color([string]$hex) { [System.Drawing.ColorTranslator]::FromHtml($hex) }

# Surface hierarchy: Crust < Mantle < Base < Surface0 < Surface1 < Surface2
$ClrBase     = ConvertTo-Color "#1e1e2e"   # main window background
$ClrMantle   = ConvertTo-Color "#181825"   # inputs, log area
$ClrSurface0 = ConvertTo-Color "#313244"   # raised surfaces, log header

# Text hierarchy: Text > Subtext1 > Subtext0 > Overlay2 > Overlay1 > Overlay0
$ClrText     = ConvertTo-Color "#cdd6f4"   # primary text  - AAA on all surfaces
$ClrSubtext0 = ConvertTo-Color "#a6adc8"   # muted text    - AA on all surfaces
$ClrOverlay0 = ConvertTo-Color "#6c7086"   # decorative only (separators, borders)

# Accents - per style guide, Mauve is the default brand accent
$ClrMauve    = ConvertTo-Color "#cba6f7"   # primary brand / borders / title
$ClrLavender = ConvertTo-Color "#b4befe"   # secondary accent / repack phase
$ClrSky      = ConvertTo-Color "#89dceb"   # headers / optimize phase
$ClrGreen    = ConvertTo-Color "#a6e3a1"   # success
$ClrRed      = ConvertTo-Color "#f38ba8"   # errors
$ClrYellow   = ConvertTo-Color "#f9e2af"   # warnings
$ClrPeach    = ConvertTo-Color "#fab387"   # extract phase
$ClrTeal     = ConvertTo-Color "#94e2d5"   # informational (WebP notice - matches CLI)

# -------------------------------------------------------------------------
# Paths
# -------------------------------------------------------------------------
$ScriptDir          = $PSScriptRoot
$CliScript          = Join-Path $ScriptDir "ComicDiet-CLI.ps1"
$SupportedExts      = @(".cbr", ".cbz", ".cb7", ".cbt")  # mirrors ComicDiet-CLI.ps1
$script:SelectedItems = @()   # holds validated paths (folders and/or files)

function Test-SupportedSource([string]$path) {
    # Folders are always accepted; files only with a supported archive extension.
    # -LiteralPath: comic names are full of [brackets], which -Path treats as wildcards.
    if (Test-Path -LiteralPath $path -PathType Container) { return $true }
    return (Test-Path -LiteralPath $path -PathType Leaf) -and
           ($SupportedExts -contains [System.IO.Path]::GetExtension($path).ToLowerInvariant())
}

if (-not (Test-Path -LiteralPath $CliScript)) {
    [System.Windows.Forms.MessageBox]::Show(
        "ComicDiet-CLI.ps1 not found in:`n$ScriptDir`n`nPlace ComicDiet.ps1 and ComicDiet-CLI.ps1 in the same folder.",
        "ComicDiet",
        [System.Windows.Forms.MessageBoxButtons]::OK,
        [System.Windows.Forms.MessageBoxIcon]::Error
    ) | Out-Null
    exit 1
}

# -------------------------------------------------------------------------
# Fonts
# -------------------------------------------------------------------------
$installed = [System.Drawing.Text.InstalledFontCollection]::new().Families.Name
$monoFace  = if ("Cascadia Mono" -in $installed) { "Cascadia Mono" } else { "Consolas" }
$FontUI    = [System.Drawing.Font]::new("Segoe UI",  9)
$FontUIB   = [System.Drawing.Font]::new("Segoe UI",  9, [System.Drawing.FontStyle]::Bold)
$FontMono  = [System.Drawing.Font]::new($monoFace,   9)
$FontMonoS = [System.Drawing.Font]::new($monoFace,   8)
$FontSmall = [System.Drawing.Font]::new("Segoe UI",  8)

# -------------------------------------------------------------------------
# Tooltips
# -------------------------------------------------------------------------
$Tips = [System.Windows.Forms.ToolTip]::new()
$Tips.InitialDelay = 400
$Tips.ReshowDelay  = 200

# -------------------------------------------------------------------------
# Selection state helper
# Single source of truth for all input paths. Called by every selection
# entry-point (drag-drop, browse, typed path) to keep state consistent.
# -------------------------------------------------------------------------
function Sync-Selection([string[]]$items) {
    $script:SelectedItems = @($items | Where-Object { $_ -and (Test-Path -LiteralPath $_) })
    $count = $script:SelectedItems.Count

    if ($count -eq 0) {
        $TxtSource.Text        = ""
        $BtnRun.Enabled        = $false
        $StatusLabel.ForeColor = $ClrSubtext0
        $StatusLabel.Text      = "Ready"
        return
    }

    if ($count -eq 1) {
        $TxtSource.Text        = $script:SelectedItems[0]
        $name = [System.IO.Path]::GetFileName($script:SelectedItems[0])
        $StatusLabel.ForeColor = $ClrSky
        $StatusLabel.Text      = "Source: $name"
    } else {
        $TxtSource.Text        = "$count archives selected"
        $name = [System.IO.Path]::GetFileName($script:SelectedItems[0])
        $StatusLabel.ForeColor = $ClrSky
        $StatusLabel.Text      = "$count archives selected  -  first: $name"
    }
    $BtnRun.Enabled = $true
}

# -------------------------------------------------------------------------
# Form
# -------------------------------------------------------------------------
$Form                 = [System.Windows.Forms.Form]::new()
$Form.Text            = "ComicDiet"
$Form.Size            = [System.Drawing.Size]::new(800, 560)
$Form.MinimumSize     = [System.Drawing.Size]::new(660, 440)
$Form.StartPosition   = "CenterScreen"
$Form.BackColor       = $ClrBase
$Form.ForeColor       = $ClrText
$Form.Font            = $FontUI
$Form.FormBorderStyle = "Sizable"
$Form.KeyPreview      = $true
$Form.AllowDrop       = $true   # whole window is a drop target

# -- Window icon ------------------------------------------------------------
# Checks for ComicDiet.ico next to this script (user-supplied custom icon).
# Falls back to extracting an icon from imageres.dll (ships on every Windows).
# Fails silently so a missing icon never crashes the GUI.
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class NativeIcon {
    [DllImport("shell32.dll", CharSet=CharSet.Auto)]
    public static extern uint ExtractIconEx(string szFileName, int nIconIndex,
        IntPtr[] phiconLarge, IntPtr[] phiconSmall, uint nIcons);
}
'@ -ErrorAction SilentlyContinue

try {
    $customIco = Join-Path $PSScriptRoot "ComicDiet.ico"
    if (Test-Path $customIco) {
        $Form.Icon = [System.Drawing.Icon]::new($customIco)
    } else {
        $imgRes = Join-Path $env:SystemRoot "System32\imageres.dll"
        $large  = [IntPtr[]]::new(1)
        $small  = [IntPtr[]]::new(1)
        $count  = [NativeIcon]::ExtractIconEx($imgRes, 13, $large, $small, 1)
        if ($count -gt 0 -and $large[0] -ne [IntPtr]::Zero) {
            $Form.Icon = [System.Drawing.Icon]::FromHandle($large[0])
        }
    }
} catch { Write-Verbose "Window icon unavailable: $_" }

# -------------------------------------------------------------------------
# Keyboard shortcuts
# -------------------------------------------------------------------------
$Form.Add_KeyDown({
    param($s, $e)
    if ($e.KeyCode -eq "Return" -and $BtnRun.Enabled) {
        $BtnRun.PerformClick()
        $e.SuppressKeyPress = $true
    }
    if ($e.KeyCode -eq "Escape") {
        $TxtLog.Focus()
        $e.SuppressKeyPress = $true
    }
})

# -------------------------------------------------------------------------
# StatusStrip (bottom of window)
# -------------------------------------------------------------------------
$StatusStrip           = [System.Windows.Forms.StatusStrip]::new()
$StatusStrip.BackColor = $ClrMantle
$StatusStrip.SizingGrip = $true

$StatusLabel           = [System.Windows.Forms.ToolStripStatusLabel]::new()
$StatusLabel.Text      = "Ready"
$StatusLabel.ForeColor = $ClrSubtext0
$StatusLabel.Font      = $FontSmall
$StatusLabel.Spring    = $true
$StatusLabel.TextAlign = "MiddleLeft"

$StatusTime            = [System.Windows.Forms.ToolStripStatusLabel]::new()
$StatusTime.Text       = ""
$StatusTime.ForeColor  = $ClrSubtext0
$StatusTime.Font       = $FontSmall
$StatusTime.TextAlign  = "MiddleRight"

$StatusStrip.Items.AddRange(@($StatusLabel, $StatusTime))

# -------------------------------------------------------------------------
# Title row
# -------------------------------------------------------------------------
$PanelTop           = [System.Windows.Forms.Panel]::new()
$PanelTop.Dock      = "Top"
$PanelTop.Height    = 52
$PanelTop.BackColor = $ClrBase

$LblTitle           = [System.Windows.Forms.Label]::new()
$LblTitle.Text      = "ComicDiet"
$LblTitle.Font      = [System.Drawing.Font]::new("Segoe UI", 18, [System.Drawing.FontStyle]::Bold)
$LblTitle.ForeColor = $ClrMauve
$LblTitle.AutoSize  = $true
$LblTitle.Location  = [System.Drawing.Point]::new(16, 8)

$LblSub             = [System.Windows.Forms.Label]::new()
$LblSub.Text        = "Comic Archive Optimizer"
$LblSub.Font        = $FontUI
$LblSub.ForeColor   = $ClrSubtext0
$LblSub.AutoSize    = $true
$LblSub.Location    = [System.Drawing.Point]::new(164, 20)

$PanelTop.Controls.AddRange(@($LblTitle, $LblSub))

# -------------------------------------------------------------------------
# Source folder row
# Layout: [Label] / [Textbox ................] [Browse] / [Helper text]
# The entire form accepts drag-and-drop; folder path lands in TxtSource.
# -------------------------------------------------------------------------
$PanelFolder           = [System.Windows.Forms.Panel]::new()
$PanelFolder.Dock      = "Top"
$PanelFolder.Height    = 72
$PanelFolder.BackColor = $ClrBase
$PanelFolder.Padding   = [System.Windows.Forms.Padding]::new(16, 6, 16, 4)

$LblSourceCaption           = [System.Windows.Forms.Label]::new()
$LblSourceCaption.Text      = "Source folder"
$LblSourceCaption.Font      = $FontSmall
$LblSourceCaption.ForeColor = $ClrSubtext0
$LblSourceCaption.AutoSize  = $true
$LblSourceCaption.Location  = [System.Drawing.Point]::new(16, 6)

$TxtSource                  = [System.Windows.Forms.TextBox]::new()
$TxtSource.PlaceholderText  = "Drag a folder here or click Browse..."
$TxtSource.Font             = $FontMono
$TxtSource.BackColor        = $ClrMantle
$TxtSource.ForeColor        = $ClrText
$TxtSource.BorderStyle      = "FixedSingle"
$TxtSource.Height           = 26
$TxtSource.Anchor           = "Left,Right,Top"
$TxtSource.Location         = [System.Drawing.Point]::new(16, 24)
$TxtSource.Width            = 660
$TxtSource.AllowDrop        = $true   # also accepts drops directly

$BtnBrowse                  = [System.Windows.Forms.Button]::new()
$BtnBrowse.Text             = "Browse..."
$BtnBrowse.Font             = $FontUI
$BtnBrowse.BackColor        = $ClrSurface0
$BtnBrowse.ForeColor        = $ClrText
$BtnBrowse.FlatStyle        = "Flat"
$BtnBrowse.FlatAppearance.BorderColor = $ClrSubtext0
$BtnBrowse.Height           = 26
$BtnBrowse.Width            = 90
$BtnBrowse.Anchor           = "Right,Top"
$BtnBrowse.Location         = [System.Drawing.Point]::new(718, 24)
$BtnBrowse.Cursor           = "Hand"
$Tips.SetToolTip($BtnBrowse, "Open folder picker")

$LblHelper                  = [System.Windows.Forms.Label]::new()
$LblHelper.Text             = "Optimized archives are saved to an 'Optimized Comics' subfolder inside the source."
$LblHelper.Font             = $FontSmall
$LblHelper.ForeColor        = $ClrSubtext0
$LblHelper.AutoSize         = $true
$LblHelper.Location         = [System.Drawing.Point]::new(16, 54)

# Folder picker (option A: Browse stays folder-only; files via drag-and-drop)
$BtnBrowse.Add_Click({
    $dlg = [System.Windows.Forms.FolderBrowserDialog]::new()
    $dlg.Description = "Select the folder containing comic archives"
    if ($script:SelectedItems.Count -eq 1 -and (Test-Path -LiteralPath $script:SelectedItems[0] -PathType Container)) {
        $dlg.SelectedPath = $script:SelectedItems[0]
    }
    if ($dlg.ShowDialog() -eq "OK") {
        Sync-Selection @($dlg.SelectedPath)
    }
})

# TextChanged: validate typed or pasted paths.
# Skips validation when text is our own display string ("N archives selected").
$TxtSource.Add_TextChanged({
    $val = $TxtSource.Text.Trim()
    if (-not $val -or $val -match "^\d+ archives selected$") { return }
    if (Test-SupportedSource $val) {
        Sync-Selection @($val)
    } else {
        $BtnRun.Enabled = $false
    }
})

# Resize: stretch textbox, pin browse button
$PanelFolder.Add_Resize({
    $TxtSource.Width  = $PanelFolder.Width - 16 - 90 - 16 - 8
    $BtnBrowse.Left   = $PanelFolder.Width - 90 - 16
})

$PanelFolder.Controls.AddRange(@($LblSourceCaption, $TxtSource, $BtnBrowse, $LblHelper))

# -------------------------------------------------------------------------
# Options row  (checkboxes grouped left)
# -------------------------------------------------------------------------
$PanelOpts           = [System.Windows.Forms.Panel]::new()
$PanelOpts.Dock      = "Top"
$PanelOpts.Height    = 32
$PanelOpts.BackColor = $ClrBase
$PanelOpts.Padding   = [System.Windows.Forms.Padding]::new(16, 4, 16, 4)

$ChkKeepOriginals            = [System.Windows.Forms.CheckBox]::new()
$ChkKeepOriginals.Text       = "Keep Originals"
$ChkKeepOriginals.ForeColor  = $ClrText
$ChkKeepOriginals.AutoSize   = $true
$ChkKeepOriginals.Location   = [System.Drawing.Point]::new(16, 7)
$ChkKeepOriginals.Checked    = $false  # default: originals go to the Recycle Bin after a successful conversion
$ChkKeepOriginals.Cursor     = "Hand"
$Tips.SetToolTip($ChkKeepOriginals, "Skip moving originals to the Recycle Bin after conversion.")

$PanelOpts.Controls.Add($ChkKeepOriginals)

# -------------------------------------------------------------------------
# Buttons row  (primary action left; Clear Log proximity-placed below)
# -------------------------------------------------------------------------
$PanelButtons           = [System.Windows.Forms.Panel]::new()
$PanelButtons.Dock      = "Top"
$PanelButtons.Height    = 44
$PanelButtons.BackColor = $ClrBase
$PanelButtons.Padding   = [System.Windows.Forms.Padding]::new(16, 6, 16, 6)

$BtnRun                 = [System.Windows.Forms.Button]::new()
$BtnRun.Text            = "Optimize Comics"
$BtnRun.Font            = $FontUIB
$BtnRun.BackColor       = $ClrMauve
$BtnRun.ForeColor       = $ClrBase
$BtnRun.FlatStyle       = "Flat"
$BtnRun.FlatAppearance.BorderSize = 0
$BtnRun.Height          = 32
$BtnRun.Width           = 160
$BtnRun.Location        = [System.Drawing.Point]::new(624, 6)
$BtnRun.Anchor          = "Top"
$BtnRun.Cursor          = "Hand"
$BtnRun.Enabled         = $false   # disabled until valid source path is set
$Tips.SetToolTip($BtnRun, "Start optimization  (Enter)")

# Right-align to match Browse button's right edge
$PanelButtons.Add_Resize({ $BtnRun.Left = $PanelButtons.Width - 16 - $BtnRun.Width })

$PanelButtons.Controls.Add($BtnRun)

# -------------------------------------------------------------------------
# Progress bar (thin marquee, shown only while running)
# -------------------------------------------------------------------------
$ProgressBar                        = [System.Windows.Forms.ProgressBar]::new()
$ProgressBar.Dock                   = "Top"
$ProgressBar.Height                 = 3
$ProgressBar.Style                  = "Marquee"
$ProgressBar.MarqueeAnimationSpeed  = 25
$ProgressBar.Visible                = $false
$ProgressBar.ForeColor              = $ClrMauve

# -------------------------------------------------------------------------
# Log header row  (label left, Clear Log button right - proximity to log)
# -------------------------------------------------------------------------
$PanelLogHeader           = [System.Windows.Forms.Panel]::new()
$PanelLogHeader.Dock      = "Top"
$PanelLogHeader.Height    = 28
$PanelLogHeader.BackColor = $ClrSurface0

$LblLogHeader             = [System.Windows.Forms.Label]::new()
$LblLogHeader.Text        = "Output"
$LblLogHeader.Font        = $FontSmall
$LblLogHeader.ForeColor   = $ClrSubtext0
$LblLogHeader.AutoSize    = $true
$LblLogHeader.Location    = [System.Drawing.Point]::new(12, 7)

$BtnClear                 = [System.Windows.Forms.Button]::new()
$BtnClear.Text            = "Clear Log"
$BtnClear.Font            = $FontSmall
$BtnClear.BackColor       = $ClrSurface0
$BtnClear.ForeColor       = $ClrText
$BtnClear.FlatStyle       = "Flat"
$BtnClear.FlatAppearance.BorderColor = $ClrSubtext0
$BtnClear.FlatAppearance.BorderSize  = 1
$BtnClear.Height          = 22
$BtnClear.Width           = 80
$BtnClear.Anchor          = "Right,Top"
$BtnClear.Location        = [System.Drawing.Point]::new(700, 3)
$BtnClear.Cursor          = "Hand"
$BtnClear.Enabled         = $false   # disabled until log has content
$BtnClear.Add_Click({ $TxtLog.Clear(); $BtnClear.Enabled = $false })

$PanelLogHeader.Add_Resize({ $BtnClear.Left = $PanelLogHeader.Width - 80 - 8 })
$PanelLogHeader.Controls.AddRange(@($LblLogHeader, $BtnClear))

# -------------------------------------------------------------------------
# Separator
# -------------------------------------------------------------------------
$Sep           = [System.Windows.Forms.Panel]::new()
$Sep.Dock      = "Top"
$Sep.Height    = 1
$Sep.BackColor = $ClrOverlay0

# -------------------------------------------------------------------------
# Log output
# -------------------------------------------------------------------------
$TxtLog             = [System.Windows.Forms.RichTextBox]::new()
$TxtLog.Dock        = "Fill"
$TxtLog.BackColor   = $ClrMantle
$TxtLog.ForeColor   = $ClrText
$TxtLog.Font        = $FontMonoS
$TxtLog.ReadOnly    = $true
$TxtLog.BorderStyle = "None"
$TxtLog.ScrollBars  = "Vertical"
$TxtLog.WordWrap    = $false
$TxtLog.Padding     = [System.Windows.Forms.Padding]::new(8)

# -------------------------------------------------------------------------
# Drag-and-drop: entire Form is a drop target.
# TxtSource also accepts drops directly.
# -------------------------------------------------------------------------
$DropAction = {
    param($s, $e)
    if (-not $e.Data.GetDataPresent([System.Windows.Forms.DataFormats]::FileDrop)) { return }

    $dropped = $e.Data.GetData([System.Windows.Forms.DataFormats]::FileDrop)
    $valid   = @($dropped | Where-Object { Test-SupportedSource $_ })
    $skipped = $dropped.Count - $valid.Count

    if ($valid.Count -gt 0) {
        Sync-Selection $valid
        if ($skipped -gt 0) {
            $StatusLabel.Text += "  ($skipped unsupported item(s) ignored)"
        }
    } else {
        $StatusLabel.ForeColor = $ClrYellow
        $StatusLabel.Text      = "No supported archives found in the dropped items."
    }
}
$DragEnterAction = {
    param($s, $e)
    $e.Effect = if ($e.Data.GetDataPresent([System.Windows.Forms.DataFormats]::FileDrop)) {
        [System.Windows.Forms.DragDropEffects]::Copy
    } else {
        [System.Windows.Forms.DragDropEffects]::None
    }
}

$Form.Add_DragDrop($DropAction)
$Form.Add_DragEnter($DragEnterAction)
$TxtSource.Add_DragDrop($DropAction)
$TxtSource.Add_DragEnter($DragEnterAction)

# -------------------------------------------------------------------------
# ANSI stripper and log colorizer
# -------------------------------------------------------------------------
$AnsiRx = [System.Text.RegularExpressions.Regex]::new('\x1B\[[0-9;]*m')

function Add-LogLine([string]$raw) {
    $line = $AnsiRx.Replace($raw, "").TrimEnd()
    if (-not $line) { return }

    $color = $ClrText
    if     ($line -match "OK\s+SUCCESS")                     { $color = $ClrGreen  }
    elseif ($line -match "XX\s+FAILED")                      { $color = $ClrRed    }
    elseif ($line -match ">>\s+EXTRACTING")                  { $color = $ClrPeach }
    elseif ($line -match "\*\*\s+OPTIMIZING")                { $color = $ClrSky   }
    elseif ($line -match "##\s+REPACKING")                   { $color = $ClrLavender }
    elseif ($line -match "::\s+SANITIZING")                  { $color = $ClrSubtext0   }
    elseif ($line -match "^=+$")                             { $color = $ClrMauve   }
    elseif ($line -match "Space Reclaimed|Total Reduction")  { $color = $ClrGreen  }
    elseif ($line -match "~~\s+Moving")                      { $color = $ClrYellow }
    elseif ($line -match "BATCH SUMMARY|RUN INITIALIZED")    { $color = $ClrSky   }
    elseif ($line -match "Failed\s*:\s*0")                   { $color = $ClrSubtext0   }
    elseif ($line -match "Failed\s*:\s*[1-9]|XX\s|error")   { $color = $ClrRed    }
    elseif ($line -match "~~\s+INFO")                        { $color = $ClrTeal   }
    elseif ($line -match "!!")                               { $color = $ClrYellow }

    $TxtLog.SelectionStart  = $TxtLog.TextLength
    $TxtLog.SelectionLength = 0
    $TxtLog.SelectionColor  = $color
    $TxtLog.AppendText("$line`n")
    $TxtLog.ScrollToCaret()
}

# -------------------------------------------------------------------------
# Run logic
# The CLI runs as a child pwsh process. Its output is read with non-blocking
# ReadLineAsync tasks that a WinForms timer drains on the UI thread, so the
# window never freezes and no cross-thread event handlers are needed.
# -------------------------------------------------------------------------
$script:Proc           = $null
$script:Pumps          = @()
$script:PollTimer      = $null
$script:StartTime      = $null
$script:TempSourceFile = $null

function Open-OutputPump([System.IO.StreamReader]$reader) {
    # Hashtables are reference types, so the timer handler can mutate .Task in place.
    return @{ Reader = $reader; Task = $reader.ReadLineAsync() }
}

function Receive-ProcessOutput {
    # Moves every line that has already arrived into the log; never blocks.
    foreach ($pump in $script:Pumps) {
        while ($null -ne $pump.Task -and $pump.Task.IsCompleted) {
            $line = $pump.Task.GetAwaiter().GetResult()
            if ($null -eq $line) { $pump.Task = $null; break }   # end of stream
            Add-LogLine $line
            $pump.Task = $pump.Reader.ReadLineAsync()
        }
    }
}

function Clear-TempSourceFile {
    if ($script:TempSourceFile -and (Test-Path -LiteralPath $script:TempSourceFile)) {
        Remove-Item -LiteralPath $script:TempSourceFile -Force -ErrorAction SilentlyContinue
    }
    $script:TempSourceFile = $null
}

function Close-PollTimer {
    if ($null -ne $script:PollTimer) {
        $script:PollTimer.Stop()
        $script:PollTimer.Dispose()
        $script:PollTimer = $null
    }
}

function Complete-Run {
    Close-PollTimer
    $exitCode = $script:Proc.ExitCode
    $script:Proc.Dispose()
    $script:Proc  = $null
    $script:Pumps = @()
    Clear-TempSourceFile

    $ProgressBar.Visible = $false
    $BtnRun.Enabled      = $true
    $BtnRun.Text         = "Optimize Comics"

    if ($null -ne $script:StartTime) {
        $total = [datetime]::Now - $script:StartTime
        $StatusTime.Text = "Finished in $([math]::Floor($total.TotalMinutes))m$($total.Seconds.ToString('00'))s"
    }

    if ($exitCode -eq 0) {
        $StatusLabel.ForeColor = $ClrGreen
        $StatusLabel.Text      = "Done."
    } else {
        $StatusLabel.ForeColor = $ClrRed
        $StatusLabel.Text      = "Finished with errors (exit code $exitCode). See the log above."
    }
}

$BtnRun.Add_Click({
    # $script:SelectedItems is the authoritative list - BtnRun is disabled when it is empty
    if ($script:SelectedItems.Count -eq 0) {
        $StatusLabel.ForeColor = $ClrYellow
        $StatusLabel.Text      = "Select a source folder or archives first."
        return
    }

    $pwshExe = Find-PowerShell7
    if (-not $pwshExe) {
        $StatusLabel.ForeColor = $ClrRed
        $StatusLabel.Text      = "PowerShell 7 not found. Run Install.bat."
        return
    }

    # Write all paths to a UTF-8 temp file (one per line).
    # Robust against paths containing commas, quotes, spaces, or unicode -
    # avoids brittle command-line parsing of array values in -File mode.
    $script:TempSourceFile = Join-Path ([System.IO.Path]::GetTempPath()) "ComicDiet_Sources_$([guid]::NewGuid()).txt"
    try {
        $script:SelectedItems | Set-Content -LiteralPath $script:TempSourceFile -Encoding utf8
    } catch {
        $StatusLabel.ForeColor = $ClrRed
        $StatusLabel.Text      = "Could not write temp source list: $_"
        return
    }

    $psi = [System.Diagnostics.ProcessStartInfo]::new($pwshExe)
    foreach ($arg in "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $CliScript,
                     "-SourceListFile", $script:TempSourceFile) {
        $psi.ArgumentList.Add($arg)
    }
    if ($ChkKeepOriginals.Checked) { $psi.ArgumentList.Add("-KeepOriginals") }
    $psi.UseShellExecute         = $false
    $psi.CreateNoWindow          = $true
    $psi.RedirectStandardOutput  = $true
    $psi.RedirectStandardError   = $true
    $psi.StandardOutputEncoding  = [System.Text.Encoding]::UTF8
    $psi.StandardErrorEncoding   = [System.Text.Encoding]::UTF8

    $BtnRun.Enabled        = $false
    $BtnRun.Text           = "Optimizing..."
    $BtnClear.Enabled      = $true
    $ProgressBar.Visible   = $true
    $StatusLabel.ForeColor = $ClrSky
    $StatusLabel.Text      = "Optimizing..."
    $StatusTime.Text       = ""
    $TxtLog.Clear()

    $summary = if ($script:SelectedItems.Count -eq 1) { $script:SelectedItems[0] } else { "$($script:SelectedItems.Count) items" }
    Add-LogLine ">> Starting optimization for: $summary"
    Add-LogLine ""

    try {
        $script:StartTime = [datetime]::Now
        $script:Proc      = [System.Diagnostics.Process]::Start($psi)
        $script:Pumps     = @(
            (Open-OutputPump $script:Proc.StandardOutput),
            (Open-OutputPump $script:Proc.StandardError)
        )
    } catch {
        Clear-TempSourceFile
        $ProgressBar.Visible   = $false
        $BtnRun.Enabled        = $true
        $BtnRun.Text           = "Optimize Comics"
        $StatusLabel.ForeColor = $ClrRed
        $StatusLabel.Text      = "Could not start the optimizer: $_"
        return
    }

    $script:PollTimer          = [System.Windows.Forms.Timer]::new()
    $script:PollTimer.Interval = 250
    $script:PollTimer.Add_Tick({
        if ($null -eq $script:Proc) { Close-PollTimer; return }

        $elapsed = [datetime]::Now - $script:StartTime
        $StatusTime.Text = "Elapsed: $([math]::Floor($elapsed.TotalMinutes))m$($elapsed.Seconds.ToString('00'))s"

        Receive-ProcessOutput

        # Finished only when the process has exited AND both output streams are drained.
        $drained = -not ($script:Pumps | Where-Object { $null -ne $_.Task })
        if ($script:Proc.HasExited -and $drained) { Complete-Run }
    })
    $script:PollTimer.Start()
})

# -------------------------------------------------------------------------
# Assemble form (reverse dock order for correct Top stacking)
# -------------------------------------------------------------------------
$Form.Controls.Add($TxtLog)
$Form.Controls.Add($Sep)
$Form.Controls.Add($PanelLogHeader)
$Form.Controls.Add($ProgressBar)
$Form.Controls.Add($PanelButtons)
$Form.Controls.Add($PanelOpts)
$Form.Controls.Add($PanelFolder)
$Form.Controls.Add($PanelTop)
$Form.Controls.Add($StatusStrip)

# -------------------------------------------------------------------------
# Startup: dependency check
# -------------------------------------------------------------------------
$Form.Add_Shown({
    $missing = @()
    if (-not (Find-SevenZip))                                                          { $missing += "7-Zip"       }
    if (-not (Test-Path -LiteralPath (Join-Path $ScriptDir "cjpegli.exe") -PathType Leaf)) { $missing += "cjpegli.exe" }

    if ($missing.Count -gt 0) {
        Add-LogLine "!! Missing dependencies: $($missing -join ', ')"
        Add-LogLine "   Run Install.bat to set up ComicDiet before using the GUI."
        Add-LogLine ""
        $StatusLabel.ForeColor = $ClrYellow
        $StatusLabel.Text      = "Run Install.bat first"
    } else {
        Add-LogLine ">> Ready. Drag a folder anywhere onto this window, or use Browse."
        Add-LogLine ""
        $StatusLabel.ForeColor = $ClrSubtext0
        $StatusLabel.Text      = "Ready"
    }

    # Pre-populate from -Source parameter (e.g. launched via Explorer context menu)
    if ($Source -and (Test-Path -LiteralPath $Source)) {
        Sync-Selection @($Source)
        Add-LogLine ">> Source pre-loaded: $Source"
        Add-LogLine ""
    }
})

# -------------------------------------------------------------------------
# Close guard
# -------------------------------------------------------------------------
$Form.Add_FormClosing({
    param($s, $e)
    if ($null -ne $script:Proc -and -not $script:Proc.HasExited) {
        $r = [System.Windows.Forms.MessageBox]::Show(
            "Optimization is still running. Close anyway?",
            "ComicDiet",
            [System.Windows.Forms.MessageBoxButtons]::YesNo,
            [System.Windows.Forms.MessageBoxIcon]::Warning
        )
        if ($r -eq "No") {
            $e.Cancel = $true
            return
        }
        # Kill the whole tree so no cjpegli/7z workers keep running after the window is gone.
        try { $script:Proc.Kill($true) } catch { Write-Verbose "Kill failed: $_" }
    }
    Close-PollTimer
    Clear-TempSourceFile
})

[System.Windows.Forms.Application]::Run($Form)
