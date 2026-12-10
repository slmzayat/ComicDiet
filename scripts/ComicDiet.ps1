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
$ClrSurface1 = ConvertTo-Color "#45475a"   # hover / drag-over state
$ClrOverlay1 = ConvertTo-Color "#7f849c"   # disabled text (readable, clearly inactive)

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
# Flat button polish: hover/pressed colors plus a readable disabled state.
# WinForms paints disabled flat-button text in a fixed gray that is hard to
# read on dark surfaces, so the Paint handler repaints it in the palette.
# -------------------------------------------------------------------------
function Initialize-FlatButton([System.Windows.Forms.Button]$Button, $Hover, $Pressed) {
    $Button.FlatAppearance.MouseOverBackColor = $Hover
    $Button.FlatAppearance.MouseDownBackColor = $Pressed
    $Button.Add_Paint({
        param($s, $e)
        if ($s.Enabled) { return }
        $e.Graphics.Clear($s.BackColor)
        if ($s.FlatAppearance.BorderSize -gt 0) {
            $pen = [System.Drawing.Pen]::new($ClrOverlay0)
            try { $e.Graphics.DrawRectangle($pen, 0, 0, $s.Width - 1, $s.Height - 1) } finally { $pen.Dispose() }
        }
        $flags = [System.Windows.Forms.TextFormatFlags]::HorizontalCenter -bor
                 [System.Windows.Forms.TextFormatFlags]::VerticalCenter -bor
                 [System.Windows.Forms.TextFormatFlags]::SingleLine
        [System.Windows.Forms.TextRenderer]::DrawText($e.Graphics, $s.Text, $s.Font, $s.ClientRectangle, $ClrOverlay1, $flags)
    })
}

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

$StatusLifetime            = [System.Windows.Forms.ToolStripStatusLabel]::new()
$StatusLifetime.ForeColor  = $ClrLavender
$StatusLifetime.Font       = $FontSmall
$StatusLifetime.TextAlign  = "MiddleRight"
$StatusLifetime.Margin     = [System.Windows.Forms.Padding]::new(0, 3, 16, 2)
$StatusStrip.ShowItemToolTips = $true

function Show-SavingsTotal {
    # Reads the per-user history file (written by the CLI after every converted archive).
    try {
        $s = Get-SavingsTotal
    } catch {
        $StatusLifetime.Text = ""
        return
    }
    if ($s.Archives -eq 0) {
        $StatusLifetime.Text        = "Lifetime saved: nothing yet"
        $StatusLifetime.ToolTipText = "Savings are added here after each converted comic."
        return
    }
    $StatusLifetime.Text        = "Lifetime saved: $(Format-ByteSize $s.SavedBytes) across $($s.Archives) $(if ($s.Archives -eq 1) { 'comic' } else { 'comics' })"
    $StatusLifetime.ToolTipText = "Since $($s.Since): $(Format-ByteSize $s.OriginalBytes) became $(Format-ByteSize $s.OptimizedBytes).`nHistory file: $(Get-HistoryPath)"
}

$StatusStrip.Items.AddRange(@($StatusLabel, $StatusLifetime, $StatusTime))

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
$LblTitle.Location  = [System.Drawing.Point]::new(16 - 5, 8)   # -5: bold 18pt text has a built-in left bearing

$LblSub             = [System.Windows.Forms.Label]::new()
$LblSub.Text        = "Comic Archive Optimizer"
$LblSub.Font        = $FontUI
$LblSub.ForeColor   = $ClrSubtext0
$LblSub.AutoSize    = $true
$LblSub.Location    = [System.Drawing.Point]::new($LblTitle.Left + $LblTitle.PreferredWidth + 14, 21)   # baseline-aligned with the title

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
$LblSourceCaption.Text      = "Source"
$LblSourceCaption.Font      = $FontSmall
$LblSourceCaption.ForeColor = $ClrSubtext0
$LblSourceCaption.AutoSize  = $true
$LblSourceCaption.Location  = [System.Drawing.Point]::new(16 - 3, 6)   # -3: label text has a left bearing; this aligns the glyphs with the box edge

$TxtSource                  = [System.Windows.Forms.TextBox]::new()
$TxtSource.PlaceholderText  = "Drop folders or comic archives here, or click Browse..."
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
Initialize-FlatButton -Button $BtnBrowse -Hover $ClrSurface1 -Pressed $ClrOverlay0

$LblHelper                  = [System.Windows.Forms.Label]::new()
$LblHelper.Text             = "Optimized archives are saved to an 'Optimized Comics' subfolder inside the source."
$LblHelper.Font             = $FontSmall
$LblHelper.ForeColor        = $ClrSubtext0
$LblHelper.AutoSize         = $true
$LblHelper.Location         = [System.Drawing.Point]::new(16 - 3, 54)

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
# A single-line TextBox ignores a set Height (it follows the font), so the
# button is matched to the box instead of the other way round.
function Sync-BrowseLayout {
    $TxtSource.Width  = $PanelFolder.Width - 16 - 90 - 16 - 8
    $BtnBrowse.Left   = $PanelFolder.Width - 90 - 16
    $BtnBrowse.Height = $TxtSource.Height
    $BtnBrowse.Top    = $TxtSource.Top
}
$PanelFolder.Add_Resize({ Sync-BrowseLayout })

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
$ChkKeepOriginals.Text       = "Keep originals (otherwise moved to the Recycle Bin)"
$ChkKeepOriginals.ForeColor  = $ClrText
$ChkKeepOriginals.AutoSize   = $true
$ChkKeepOriginals.Location   = [System.Drawing.Point]::new(16, 7)
$ChkKeepOriginals.Checked    = $false  # default: originals go to the Recycle Bin after a successful conversion
$ChkKeepOriginals.Cursor     = "Hand"
$Tips.SetToolTip($ChkKeepOriginals, "Leave the original archives where they are. Unticked, each original is moved to the Recycle Bin after it converts successfully.")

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
Initialize-FlatButton -Button $BtnRun -Hover $ClrLavender -Pressed ([System.Windows.Forms.ControlPaint]::Dark($ClrMauve, 0.1))
# A disabled primary button must not keep the loud accent fill.
$BtnRun.Add_EnabledChanged({
    $BtnRun.BackColor = if ($BtnRun.Enabled) { $ClrMauve } else { $ClrSurface0 }
    $BtnRun.ForeColor = if ($BtnRun.Enabled) { $ClrBase }  else { $ClrOverlay1 }
})
$BtnRun.Enabled         = $false   # disabled until valid source path is set
$Tips.SetToolTip($BtnRun, "Start optimization  (Enter)")

# Secondary action, shown after a run: reveals the results in Explorer.
$BtnOpen                = [System.Windows.Forms.Button]::new()
$BtnOpen.Text           = "Open output folder"
$BtnOpen.Font           = $FontUI
$BtnOpen.BackColor      = $ClrSurface0
$BtnOpen.ForeColor      = $ClrText
$BtnOpen.FlatStyle      = "Flat"
$BtnOpen.FlatAppearance.BorderColor = $ClrSubtext0
$BtnOpen.Height         = 32
$BtnOpen.Width          = 150
$BtnOpen.Location       = [System.Drawing.Point]::new(16, 6)
$BtnOpen.Cursor         = "Hand"
$BtnOpen.Visible        = $false
Initialize-FlatButton -Button $BtnOpen -Hover $ClrSurface1 -Pressed $ClrOverlay0
$Tips.SetToolTip($BtnOpen, "Show the optimized archives in Explorer")
$BtnOpen.Add_Click({
    if ($script:OutputDir -and (Test-Path -LiteralPath $script:OutputDir -PathType Container)) {
        Invoke-Item -LiteralPath $script:OutputDir
    } else {
        $StatusLabel.ForeColor = $ClrYellow
        $StatusLabel.Text      = "The output folder no longer exists."
        $BtnOpen.Visible       = $false
    }
})

# Right-align to match Browse button's right edge
$PanelButtons.Add_Resize({ $BtnRun.Left = $PanelButtons.Width - 16 - $BtnRun.Width })

$PanelButtons.Controls.AddRange(@($BtnOpen, $BtnRun))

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
$LblLogHeader.Text        = "Log"
$LblLogHeader.Font        = $FontSmall
$LblLogHeader.ForeColor   = $ClrSubtext0
$LblLogHeader.AutoSize    = $true
$LblLogHeader.Location    = [System.Drawing.Point]::new(16 - 3, 7)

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
$BtnClear.Location        = [System.Drawing.Point]::new(688, 3)
$BtnClear.Cursor          = "Hand"
Initialize-FlatButton -Button $BtnClear -Hover $ClrSurface1 -Pressed $ClrOverlay0
$BtnClear.Enabled         = $false   # disabled until log has content
$BtnClear.Add_Click({ $TxtLog.Clear(); $BtnClear.Enabled = $false })

$PanelLogHeader.Add_Resize({ $BtnClear.Left = $PanelLogHeader.Width - 80 - 16 })   # same 16px right margin as Browse and Optimize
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
$TxtLog.WordWrap    = $true    # long SUCCESS lines must stay readable
$TxtLog.Padding     = [System.Windows.Forms.Padding]::new(8)

# -------------------------------------------------------------------------
# Drag-and-drop: entire Form is a drop target.
# TxtSource also accepts drops directly.
# -------------------------------------------------------------------------
function Show-DropHighlight([bool]$On) {
    $TxtSource.BackColor        = if ($On) { $ClrSurface1 } else { $ClrMantle }
    $LblSourceCaption.ForeColor = if ($On) { $ClrMauve }    else { $ClrSubtext0 }
    $LblSourceCaption.Text      = if ($On) { "Drop to select" } else { "Source" }
}

$DropAction = {
    param($s, $e)
    Show-DropHighlight $false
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
    $accepts  = $e.Data.GetDataPresent([System.Windows.Forms.DataFormats]::FileDrop)
    $e.Effect = if ($accepts) { [System.Windows.Forms.DragDropEffects]::Copy } else { [System.Windows.Forms.DragDropEffects]::None }
    Show-DropHighlight $accepts
}
$DragLeaveAction = { Show-DropHighlight $false }

$Form.Add_DragDrop($DropAction)
$Form.Add_DragEnter($DragEnterAction)
$Form.Add_DragLeave($DragLeaveAction)
$TxtSource.Add_DragDrop($DropAction)
$TxtSource.Add_DragEnter($DragEnterAction)
$TxtSource.Add_DragLeave($DragLeaveAction)

# -------------------------------------------------------------------------
# ANSI stripper and log colorizer
# -------------------------------------------------------------------------
$AnsiRx = [System.Text.RegularExpressions.Regex]::new('\x1B\[[0-9;]*m')

function Add-LogLine([string]$raw) {
    $line = $AnsiRx.Replace($raw, "").TrimEnd()
    if (-not $line) { return }

    # The CLI header prints " Output      : <folder>"; remember it for the Open button.
    if ($line -match '^\s*Output\s+:\s+(?<dir>.+)$') { $script:OutputDir = $Matches['dir'].Trim() }

    # Pick the batch-summary figures out of the CLI output for the status bar.
    if     ($line -match '^\s*Succeeded\s*:\s*(\d+)\s*$')                  { $script:RunStats.Succeeded = [int]$Matches[1] }
    elseif ($line -match '^\s*Failed\s*:\s*(\d+)\s*$')                     { $script:RunStats.Failed    = [int]$Matches[1] }
    elseif ($line -match '^\s*Space Reclaimed\s*:\s*(-?[\d.]+)\s*MB\s*$')  { $script:RunStats.SavedMb   = [double]::Parse($Matches[1], [cultureinfo]::InvariantCulture) }
    elseif ($line -match '^\s*Total Reduction\s*:\s*(-?[\d.]+)\s*%\s*$')   { $script:RunStats.Percent   = [double]::Parse($Matches[1], [cultureinfo]::InvariantCulture) }

    $color = $ClrText
    if     ($line -match "OK\s+SUCCESS")                     { $color = $ClrGreen  }
    elseif ($line -match "XX\s+FAILED")                      { $color = $ClrRed    }
    elseif ($line -match ">>\s+EXTRACTING")                  { $color = $ClrPeach }
    elseif ($line -match "\*\*\s+OPTIMIZING")                { $color = $ClrSky   }
    elseif ($line -match "##\s+REPACKING")                   { $color = $ClrLavender }
    elseif ($line -match "::\s+SANITIZING")                  { $color = $ClrSubtext0   }
    elseif ($line -match "^=+$")                             { $color = $ClrMauve   }
    elseif ($line -match "Space Reclaimed|Total Reduction|Lifetime Saved")  { $color = $ClrGreen  }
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
$script:OutputDir      = $null
$script:RunStats       = @{}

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
    $BtnOpen.Visible     = [bool]($script:OutputDir -and (Test-Path -LiteralPath $script:OutputDir -PathType Container))

    if ($null -ne $script:StartTime) {
        $total = [datetime]::Now - $script:StartTime
        $StatusTime.Text = "Finished in $([math]::Floor($total.TotalMinutes))m$($total.Seconds.ToString('00'))s"
    }

    Show-SavingsTotal

    # One-line result built from the CLI's own summary. Falls back to a plain
    # message when the summary never printed (for example the run was killed).
    $rs = $script:RunStats
    $detail = ''
    if ($rs.ContainsKey('Succeeded') -and $rs.ContainsKey('SavedMb')) {
        $savedBytes = $rs.SavedMb * 1MB
        $detail = if ($savedBytes -gt 0) {
            "$($rs.Succeeded) converted, $(Format-ByteSize $savedBytes) saved ($($rs.Percent)%)"
        } else {
            "$($rs.Succeeded) converted, no space saved"
        }
    }

    if ($exitCode -eq 0) {
        $StatusLabel.ForeColor = $ClrGreen
        $StatusLabel.Text      = if ($detail) { "Done: $detail" } else { "Done." }
    } else {
        $StatusLabel.ForeColor = $ClrRed
        $failed = if ($rs.ContainsKey('Failed')) { "$($rs.Failed) failed" } else { "errors (exit code $exitCode)" }
        $StatusLabel.Text      = if ($detail) { "Finished with $failed; $detail. See the log." } else { "Finished with $failed. See the log." }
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
    $BtnOpen.Visible       = $false
    $script:OutputDir      = $null
    $script:RunStats       = @{}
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
    Show-SavingsTotal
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
