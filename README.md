# ComicDiet

Batch-shrinks comic archives (`.cbr` `.cbz` `.cb7` `.cbt`) by re-encoding their images with [Google Jpegli](https://github.com/libjxl/libjxl). Output is always `.cbz`. Windows 10/11 only.

## Install

```
git clone https://github.com/slmzayat/ComicDiet.git
```

Double-click **`Install.bat`** in the cloned folder. Setup is safe to re-run and:

- installs PowerShell 7 and 7-Zip via winget if missing,
- downloads `cjpegli.exe` and verifies it against GitHub's published SHA-256 digest (libjxl dropped it from Windows builds after v0.11.x, so setup picks the newest release that still has it),
- optionally adds a folder right-click entry and a Desktop shortcut.

## Use

Double-click **`ComicDiet.bat`**, drag in a folder or archives, and click **Optimize Comics**. Results go to an `Optimized Comics` folder inside each source folder, mirroring its subfolders. **Cancel** stops cleanly and keeps every original. By default, originals are moved to the Recycle Bin after a successful conversion; tick **Keep originals** to preserve them. Each output is integrity-checked (`7z t` plus a file-count comparison) before its original is queued for recycling. Originals are always kept where a recycle would really be a permanent delete: network shares, removable drives, and drives whose Recycle Bin is turned off or too small for the file. Existing `Optimized Comics` folders are never processed again.

## What it does to images

- JPEG and opaque PNG are re-encoded with `-d 1.0` (Butteraugli distance 1.0, below what the eye can detect at normal viewing) and `--chroma_subsampling=444` (no color-resolution loss). A result is kept only if it is smaller than the original; PNGs become JPEGs.
- PNGs with transparency and WebP images are left untouched.
- Junk files (`Thumbs.db`, `.DS_Store`, `__MACOSX`, ...) are removed and common release-group tags like `(Digital)` or `[Empire]` are stripped from filenames.

## Lifetime savings

Every converted archive is added to a history file at `%LOCALAPPDATA%\ComicDiet\history.jsonl` as soon as it finishes, so interrupted runs still count. The GUI shows the running total in the status bar (hover for details) and the CLI prints it in its summary. The file lives outside the repo, so updates and re-clones keep it. The uninstaller keeps it unless you tell it to delete it.

## CLI

```
pwsh -File scripts\ComicDiet-CLI.ps1 -Source "C:\Comics\Unread"
```

| Flag | Description |
|---|---|
| `-Source` | Folder(s) and/or archive file(s). Required. |
| `-SourceListFile` | Text file with one path per line, instead of `-Source`. |
| `-DryRun` | Show the output filenames without processing anything. |
| `-KeepOriginals` | Do not recycle the originals. |
| `-PathTo7z` | Path to `7z.exe`. Default: auto-detected. |
| `-PathToCjpegli` | Path to `cjpegli.exe`. Default: `scripts\cjpegli.exe`. |
| `-TempRoot` | Working folder (needs about 2x the largest archive free). Default: `scripts\Temp`. |
| `-CancelFile` | Path of a file whose appearance stops the run cleanly (used by the GUI's **Cancel**). |
| `-Compact` | Quiet output: no banners, and a summary that only lists failures and what happened to the originals. |
| `-EmitSummary` | End with one machine-readable `@@SUMMARY@@ {json}` line. |

Exit code is `0` if every archive succeeded, `1` if any failed and `2` if cancelled. Failures are logged to `ComicDiet_Errors.log` in the output folder.

## Uninstall

Run `scripts\Uninstall.bat` (or the `Uninstall.lnk` setup creates).

---

MIT license. Third-party credits: [docs/CREDITS.md](docs/CREDITS.md).
