# ComicDiet

Shrinks comic archives (`.cbr` `.cbz` `.cb7` `.cbt`) by re-encoding their images with [Google Jpegli](https://github.com/libjxl/libjxl). Same look, smaller files. Output is always `.cbz`.

![ComicDiet window](docs/screenshot.png)

> [!NOTE]
> Windows 10/11 only.

## Install

```powershell
git clone https://github.com/slmzayat/ComicDiet.git
```

Run **`Install.bat`**. It installs PowerShell 7 and 7-Zip if missing, downloads a SHA-256-verified `cjpegli.exe`, and can add a right-click entry and a Desktop shortcut. Safe to re-run.

## Use

Run **`ComicDiet.bat`**, drop in a folder or archives, and click **Optimize Comics**.

- Results go to an `Optimized Comics` folder next to the source, mirroring subfolders.
- Each output is verified before its original is moved to the Recycle Bin. Tick **Keep originals** to skip that.
- Originals are always kept on network shares, removable drives, or where recycling would be a permanent delete.
- **Cancel** stops cleanly without touching originals.

## What happens to images

- JPEG and opaque PNG are re-encoded at Butteraugli distance 1.0 with full 4:4:4 color, and kept only if smaller. PNGs become JPEGs.
- Transparent PNG and WebP are left alone.
- Junk files (`Thumbs.db`, `__MACOSX`, ...) and release tags like `(Digital)` are removed.

Lifetime savings are tracked in `%LOCALAPPDATA%\ComicDiet\history.jsonl` and shown in the status bar.

## CLI

```powershell
pwsh -File scripts\ComicDiet-CLI.ps1 -Source "C:\Comics\Unread"
```

| Flag | Description |
|---|---|
| `-Source` | Folder(s) and/or archive(s). Required unless `-SourceListFile` is used. |
| `-SourceListFile` | Text file with one path per line. |
| `-DryRun` | Show output filenames without processing. |
| `-KeepOriginals` | Don't recycle originals. |
| `-Compact` | Quiet output. |
| `-EmitSummary` | End with a machine-readable `@@SUMMARY@@ {json}` line. |
| `-PathTo7z`, `-PathToCjpegli`, `-TempRoot`, `-CancelFile` | Overrides for tool paths, working folder and cancel signal. |

Exit codes: `0` success, `1` some failed (see `ComicDiet_Errors.log`), `2` cancelled.

## Uninstall

Run `scripts\Uninstall.bat`. Your savings history is kept unless you choose to delete it.

---

MIT license · [Credits](docs/CREDITS.md) · [Changelog](CHANGELOG.md)
