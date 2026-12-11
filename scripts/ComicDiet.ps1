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

# The launchers start the GUI without a console window, so a startup error must surface
# as a dialog instead of vanishing.
trap {
    [System.Windows.Forms.MessageBox]::Show("ComicDiet could not start:`n`n$_", 'ComicDiet', 'OK', 'Error') | Out-Null
    exit 1
}

# PowerShell 7 runs DPI-aware, but this window is laid out in fixed 96-DPI pixels, so on a
# scaled display it opened tiny with oversized text. Let Windows scale it instead. Must run
# before the first window is created. GDI-scaled keeps text crisp; plain unaware is the fallback.
try {
    Add-Type -Namespace ComicDiet -Name Dpi -MemberDefinition '[DllImport("user32.dll")] public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr dpiContext);'
    if ([ComicDiet.Dpi]::SetThreadDpiAwarenessContext([IntPtr]-5) -eq [IntPtr]::Zero) {
        [void][ComicDiet.Dpi]::SetThreadDpiAwarenessContext([IntPtr]-1)
    }
} catch { Write-Verbose "DPI scaling unavailable: $_" }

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
$script:IsRunning     = $false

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
# Cascadia Mono (Consolas if it is not installed), regular weight, for the path box and log.
$FontMono  = [System.Drawing.Font]::new($monoFace, 10, [System.Drawing.FontStyle]::Regular)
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
    if ($script:IsRunning) { return }   # the selection is locked while a run is in progress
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
        # Only touch the box when the text really changes, so typing is not disturbed.
        # Caret at the end: no blue select-all, and the file name (the useful part) stays visible.
        if ($TxtSource.Text -ne $script:SelectedItems[0]) {
            $TxtSource.Text           = $script:SelectedItems[0]
            $TxtSource.SelectionStart = $TxtSource.TextLength
            $TxtSource.SelectionLength = 0
        }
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
$Form.Text            = "ComicDiet $ComicDietVersion"
$Form.Size            = [System.Drawing.Size]::new(800, 560)
$Form.MinimumSize     = [System.Drawing.Size]::new(660, 440)
$Form.StartPosition   = "CenterScreen"
$Form.BackColor       = $ClrBase
$Form.ForeColor       = $ClrText
$Form.Font            = $FontUI
$Form.FormBorderStyle = "Sizable"
$Form.KeyPreview      = $true
$Form.AllowDrop       = $true   # whole window is a drop target

# -- Window icon (ships in the repo; a missing or bad file just leaves the default) --
try {
    $Form.Icon = [System.Drawing.Icon]::new((Join-Path $PSScriptRoot "ComicDiet.ico"))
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
    $StatusLifetime.Text        = "Lifetime saved: $(Format-ByteSize $s.SavedBytes)"
    $StatusLifetime.ToolTipText = "$($s.Archives) $(if ($s.Archives -eq 1) { 'comic' } else { 'comics' }) since $($s.Since): $(Format-ByteSize $s.OriginalBytes) became $(Format-ByteSize $s.OptimizedBytes).`nHistory file: $(Get-HistoryPath)"
}

$StatusStrip.Items.AddRange(@($StatusLabel, $StatusLifetime, $StatusTime))

# -------------------------------------------------------------------------
# Title row
# -------------------------------------------------------------------------
$PanelTop           = [System.Windows.Forms.Panel]::new()
$PanelTop.Dock      = "Top"
$PanelTop.Height    = 68
$PanelTop.BackColor = $ClrBase

$LblTitle           = [System.Windows.Forms.Label]::new()
$LblTitle.Text      = "ComicDiet"
$LblTitle.Font      = [System.Drawing.Font]::new("Segoe UI", 18, [System.Drawing.FontStyle]::Bold)
$LblTitle.ForeColor = $ClrMauve
$LblTitle.AutoSize  = $true
$LblTitle.Location  = [System.Drawing.Point]::new(16 - 5, 8)   # -5: bold 18pt text has a built-in left bearing

$LblDesc            = [System.Windows.Forms.Label]::new()
$LblDesc.Text       = "Shrinks comic archives. Same look, smaller files."
$LblDesc.Font       = $FontSmall
$LblDesc.ForeColor  = $ClrSubtext0
$LblDesc.AutoSize   = $true
$LblDesc.Location   = [System.Drawing.Point]::new(16 - 3, 46)

function Open-External([string]$Target) {
    try {
        [System.Diagnostics.Process]::Start([System.Diagnostics.ProcessStartInfo]@{ FileName = $Target; UseShellExecute = $true }) | Out-Null
    } catch {
        $StatusLabel.ForeColor = $ClrYellow
        $StatusLabel.Text      = "Could not open: $Target"
    }
}

function Get-HeaderLink([string]$Text) {
    $l = [System.Windows.Forms.LinkLabel]::new()
    $l.Text                = $Text
    $l.Font                = $FontSmall
    $l.AutoSize            = $true
    $l.LinkBehavior        = "HoverUnderline"
    $l.LinkColor           = $ClrLavender
    $l.ActiveLinkColor     = $ClrMauve
    $l.VisitedLinkColor    = $ClrLavender
    $l.BackColor           = $ClrBase
    $l.Cursor              = "Hand"
    return $l
}

# Project page (opens in the default browser) and the changelog that ships with the app.
$LnkGitHub = Get-HeaderLink "GitHub"
$Tips.SetToolTip($LnkGitHub, "https://github.com/slmzayat/ComicDiet")
$LnkGitHub.Add_LinkClicked({ Open-External "https://github.com/slmzayat/ComicDiet" })

$ChangelogPath = Join-Path (Split-Path -Path $ScriptDir -Parent) "CHANGELOG.md"
$LnkChangelog  = Get-HeaderLink "Changelog"
$Tips.SetToolTip($LnkChangelog, $ChangelogPath)
# Notepad, not the shell default: a fresh Windows has no app registered for .md.
$LnkChangelog.Add_LinkClicked({
    if (Test-Path -LiteralPath $ChangelogPath -PathType Leaf) {
        Start-Process -FilePath notepad.exe -ArgumentList "`"$ChangelogPath`""
    } else {
        $StatusLabel.ForeColor = $ClrYellow
        $StatusLabel.Text      = "CHANGELOG.md not found."
    }
})
$LnkChangelog.Visible = (Test-Path -LiteralPath $ChangelogPath -PathType Leaf)

# Same 16px right margin as Browse and Optimize; baseline-aligned with the description.
# PreferredWidth, not Width: an AutoSize label has not measured itself yet when this first runs.
function Sync-HeaderLayout {
    $right = $PanelTop.ClientSize.Width - 16
    if ($LnkChangelog.Visible) {
        $LnkChangelog.Location = [System.Drawing.Point]::new($right - $LnkChangelog.PreferredWidth, 46)
        $right = $LnkChangelog.Left - 14
    }
    $LnkGitHub.Location = [System.Drawing.Point]::new($right - $LnkGitHub.PreferredWidth, 46)
}
$PanelTop.Add_Resize({ Sync-HeaderLayout })

$PanelTop.Controls.AddRange(@($LblTitle, $LblDesc, $LnkGitHub, $LnkChangelog))
Sync-HeaderLayout

# -------------------------------------------------------------------------
# Source folder row
# Layout: [Label] / [Textbox ................] [Browse] / [Helper text]
# The entire form accepts drag-and-drop; folder path lands in TxtSource.
# -------------------------------------------------------------------------
$PanelFolder           = [System.Windows.Forms.Panel]::new()
$PanelFolder.Dock      = "Top"
$PanelFolder.Height    = 62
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

$Tips.SetToolTip($TxtSource, "Optimized archives are saved to an 'Optimized Comics' subfolder inside the source.")

# Folder picker (option A: Browse stays folder-only; files via drag-and-drop)
$BtnBrowse.Add_Click({
    if ($script:IsRunning) { return }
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
    if ($script:IsRunning) { return }
    # "Copy as path" in Explorer wraps the path in quotes; accept that.
    $val = $TxtSource.Text.Trim().Trim('"')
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

# First added = frontmost: the box must sit above the caption, whose bounds overlap its top border.
$PanelFolder.Controls.AddRange(@($TxtSource, $BtnBrowse, $LblSourceCaption))

# -------------------------------------------------------------------------
# Options row  (checkboxes grouped left)
# -------------------------------------------------------------------------
$PanelOpts           = [System.Windows.Forms.Panel]::new()
$PanelOpts.Dock      = "Top"
$PanelOpts.Height    = 32
$PanelOpts.BackColor = $ClrBase
$PanelOpts.Padding   = [System.Windows.Forms.Padding]::new(16, 4, 16, 4)

$ChkKeepOriginals            = [System.Windows.Forms.CheckBox]::new()
$ChkKeepOriginals.Text       = "Keep originals"
$ChkKeepOriginals.ForeColor  = $ClrText
$ChkKeepOriginals.AutoSize   = $true
$ChkKeepOriginals.Location   = [System.Drawing.Point]::new(16, 7)
$ChkKeepOriginals.Checked    = $false  # default: originals go to the Recycle Bin after a successful conversion
$ChkKeepOriginals.Cursor     = "Hand"
$Tips.SetToolTip($ChkKeepOriginals, "Leave the original archives where they are. Unticked, each original is moved to the Recycle Bin after it converts successfully.")

# Disabled during a run. WinForms would draw the label embossed (white shadow), which
# looks broken on a dark surface, so repaint it flat in the palette's disabled color.
$ChkKeepOriginals.Add_Paint({
    param($s, $e)
    if ($s.Enabled) { return }
    $glyph = [System.Windows.Forms.CheckBoxRenderer]::GetGlyphSize($e.Graphics, [System.Windows.Forms.VisualStyles.CheckBoxState]::UncheckedDisabled)
    $rect  = [System.Drawing.Rectangle]::new($glyph.Width, 0, $s.Width - $glyph.Width, $s.Height)
    $brush = [System.Drawing.SolidBrush]::new($s.BackColor)
    try { $e.Graphics.FillRectangle($brush, $rect) } finally { $brush.Dispose() }
    $flags = [System.Windows.Forms.TextFormatFlags]::VerticalCenter -bor [System.Windows.Forms.TextFormatFlags]::SingleLine
    [System.Windows.Forms.TextRenderer]::DrawText($e.Graphics, $s.Text, $s.Font, $rect, $ClrOverlay1, $flags)
})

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

# Shown only while a run is active; asks the CLI to stop cleanly.
$BtnCancel              = [System.Windows.Forms.Button]::new()
$BtnCancel.Text         = "Cancel"
$BtnCancel.Font         = $FontUI
$BtnCancel.BackColor    = $ClrSurface0
$BtnCancel.ForeColor    = $ClrText
$BtnCancel.FlatStyle    = "Flat"
$BtnCancel.FlatAppearance.BorderColor = $ClrRed
$BtnCancel.Height       = 32
$BtnCancel.Width        = 90
$BtnCancel.Location     = [System.Drawing.Point]::new(526, 6)
$BtnCancel.Cursor       = "Hand"
$BtnCancel.Visible      = $false
Initialize-FlatButton -Button $BtnCancel -Hover $ClrSurface1 -Pressed $ClrOverlay0
$Tips.SetToolTip($BtnCancel, "Stop after the current step. Nothing is deleted and no half-written files are left.")

# Right-align to match Browse button's right edge
$PanelButtons.Add_Resize({
    $BtnRun.Left    = $PanelButtons.Width - 16 - $BtnRun.Width
    $BtnCancel.Left = $BtnRun.Left - 8 - $BtnCancel.Width
})

$PanelButtons.Controls.AddRange(@($BtnOpen, $BtnCancel, $BtnRun))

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
$BtnCancel.Add_Click({ Request-Cancel })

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
$TxtLog.Font        = $FontMono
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
    if ($script:IsRunning) { return }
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
    $accepts  = (-not $script:IsRunning) -and $e.Data.GetDataPresent([System.Windows.Forms.DataFormats]::FileDrop)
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

    # The CLI ends with one structured line (-EmitSummary); the status bar and the
    # Open button use it instead of scraping the human-readable summary.
    if ($line.StartsWith('@@SUMMARY@@ ')) {
        try {
            $script:RunStats = $line.Substring(12) | ConvertFrom-Json -AsHashtable
            if ($script:RunStats.outputDir) { $script:OutputDir = [string]$script:RunStats.outputDir }
        } catch {
            Write-Verbose "Unreadable summary line: $_"
        }
        return
    }

    # Matches the CLI's -Compact output (the only mode the GUI runs).
    $color = $ClrText
    if     ($line -match "OK\s+SUCCESS")                     { $color = $ClrGreen    }
    elseif ($line -match "XX\s+FAILED")                      { $color = $ClrRed      }
    elseif ($line -match ">>\s+EXTRACTING")                  { $color = $ClrPeach    }
    elseif ($line -match "\*\*\s+OPTIMIZING")                { $color = $ClrSky      }
    elseif ($line -match "##\s+REPACKING")                   { $color = $ClrLavender }
    elseif ($line -match "::\s+SANITIZING")                  { $color = $ClrSubtext0 }
    elseif ($line -match "^=+$")                             { $color = $ClrMauve    }
    elseif ($line -match "~~\s+INFO")                        { $color = $ClrTeal     }
    elseif ($line -match "XX\s|FAILED ARCHIVES|error")       { $color = $ClrRed      }
    elseif ($line -match "~~\s|!!|^\[[!*]\]")                { $color = $ClrYellow   }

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
    foreach ($f in $script:TempSourceFile, $script:CancelFile) {
        if ($f -and (Test-Path -LiteralPath $f)) {
            Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue
        }
    }
    $script:TempSourceFile = $null
    $script:CancelFile     = $null
}

# Locks the inputs while a run is active so the selection cannot change under it
# and a second run cannot be started.
function Show-RunningState([bool]$On) {
    $script:IsRunning        = $On
    $TxtSource.ReadOnly      = $On
    $BtnBrowse.Enabled       = -not $On
    $ChkKeepOriginals.Enabled = -not $On
    $BtnCancel.Visible       = $On
    $BtnCancel.Enabled       = $On
    $ProgressBar.Visible     = $On
}

# Asks the CLI to stop at its next checkpoint (it cleans up after itself); the poll
# timer force-kills it if it has not exited after a grace period.
function Request-Cancel {
    if ($null -eq $script:Proc -or $script:CancelRequested) { return }
    $script:CancelRequested = $true
    $script:CancelAt        = [datetime]::Now
    $BtnCancel.Enabled      = $false
    $StatusLabel.ForeColor  = $ClrYellow
    $StatusLabel.Text       = "Cancelling... finishing the current step. Nothing is deleted."
    try {
        New-Item -ItemType File -Path $script:CancelFile -Force | Out-Null
    } catch {
        Write-Verbose "Could not create cancel file: $_"
        try { $script:Proc.Kill($true) } catch { Write-Verbose "Kill failed: $_" }
    }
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

    Show-RunningState $false
    $BtnRun.Enabled      = ($script:SelectedItems.Count -gt 0)
    $BtnRun.Text         = "Optimize Comics"
    $BtnOpen.Visible     = [bool]($script:OutputDir -and (Test-Path -LiteralPath $script:OutputDir -PathType Container))

    if ($null -ne $script:StartTime) {
        $total = [datetime]::Now - $script:StartTime
        $StatusTime.Text = "Finished in $(Format-Duration $total)"
    }

    Show-SavingsTotal

    # One-line result built from the CLI's own summary. Falls back to a plain
    # message when the summary never printed (for example the run was killed).
    $rs = $script:RunStats
    $detail = ''
    if ($rs.ContainsKey('succeeded') -and $rs.ContainsKey('savedBytes')) {
        $savedBytes = [double]$rs.savedBytes
        $detail = if ($savedBytes -gt 0) {
            "$($rs.succeeded) converted, $(Format-ByteSize $savedBytes) saved ($($rs.percent)%)"
        } else {
            "$($rs.succeeded) converted, no space saved"
        }
    }

    if ($script:CancelRequested -or $exitCode -eq 2) {
        $StatusLabel.ForeColor = $ClrYellow
        $StatusLabel.Text      = if ($detail) { "Cancelled. $detail. All originals were kept." } else { "Cancelled. All originals were kept." }
    } elseif ($exitCode -eq 0) {
        $StatusLabel.ForeColor = $ClrGreen
        $StatusLabel.Text      = if ($detail) { "Done: $detail" } else { "Done." }
    } else {
        $StatusLabel.ForeColor = $ClrRed
        $failed = if ($rs.ContainsKey('failed')) { "$($rs.failed) failed" } else { "errors (exit code $exitCode)" }
        $StatusLabel.Text      = if ($detail) { "Finished with $failed; $detail. See the log." } else { "Finished with $failed. See the log." }
    }
}

$BtnRun.Add_Click({
    # A disabled button can still be "clicked" through UI Automation (accessibility and
    # automation tools). A second start would orphan the running CLI, so refuse it here.
    if ($script:IsRunning -or $null -ne $script:Proc) { return }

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

    $script:CancelFile      = Join-Path ([System.IO.Path]::GetTempPath()) "ComicDiet_Cancel_$([guid]::NewGuid()).flag"
    $script:CancelRequested = $false

    $psi = [System.Diagnostics.ProcessStartInfo]::new($pwshExe)
    foreach ($arg in "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $CliScript,
                     "-SourceListFile", $script:TempSourceFile, "-EmitSummary", "-Compact", "-CancelFile", $script:CancelFile) {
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
    Show-RunningState $true
    $StatusLabel.ForeColor = $ClrSky
    $StatusLabel.Text      = "Optimizing..."
    $StatusTime.Text       = ""
    $BtnOpen.Visible       = $false
    $script:OutputDir      = $null
    $script:RunStats       = @{}
    $TxtLog.Clear()

    try {
        $script:StartTime = [datetime]::Now
        $script:Proc      = [System.Diagnostics.Process]::Start($psi)
        $script:Pumps     = @(
            (Open-OutputPump $script:Proc.StandardOutput),
            (Open-OutputPump $script:Proc.StandardError)
        )
    } catch {
        Clear-TempSourceFile
        Show-RunningState $false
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
        $StatusTime.Text = "Elapsed: $(Format-Duration $elapsed)"

        Receive-ProcessOutput

        # Grace period over: the CLI did not stop by itself, so end it.
        if ($script:CancelRequested -and -not $script:Proc.HasExited -and
            ([datetime]::Now - $script:CancelAt).TotalSeconds -gt 30) {
            try { $script:Proc.Kill($true) } catch { Write-Verbose "Kill failed: $_" }
        }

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
    Sync-HeaderLayout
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
        # Ask the CLI to stop and clean up; kill the whole tree if it has not exited in a few
        # seconds so no cjpegli/7z workers keep running after the window is gone.
        try {
            if ($script:CancelFile) { New-Item -ItemType File -Path $script:CancelFile -Force | Out-Null }
            if (-not $script:Proc.WaitForExit(8000)) { $script:Proc.Kill($true) }
        } catch { Write-Verbose "Stop failed: $_" }
    }
    Close-PollTimer
    Clear-TempSourceFile
})

[System.Windows.Forms.Application]::Run($Form)
