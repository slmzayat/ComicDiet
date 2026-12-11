# Changelog

All notable changes to this project are documented here.
The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.2.0] - 2026-12-11

### Added
- **Cancel** button in the GUI (and `-CancelFile` in the CLI): stops after the current step, removes partial output and temp files, and keeps every original. Exit code `2`.
- `-TempRoot` to put the working files on another drive, and a free-space check before each archive.
- `-Compact` and `-EmitSummary` CLI switches: a quiet log, plus one `@@SUMMARY@@ {json}` line the GUI reads instead of scraping the text summary.
- GUI header: a one-line description, a **GitHub** link and a **Changelog** link (opens the local `CHANGELOG.md` in Notepad). The version shows in the window title.
- `scripts\cjpegli.sha256`: pinned hashes of known-good `cjpegli.exe` builds.

### Changed
- **Output mirrors the source layout**: archives in subfolders land in the matching subfolder of `Optimized Comics`, and each source gets its own `Optimized Comics` next to it. Same-named issues in different series no longer become `_1`, `_2`.
- Quieter GUI: the log no longer repeats the logo, banner, source details or summary box (the terminal output is unchanged). The old subtitle and helper line give way to the one-line description, "Keep originals" has a shorter label, durations read "13s", and the lifetime figure shows just the total (count in the tooltip).
- The path box and log use Cascadia Mono (Consolas if missing) at 10 pt, regular weight.
- Filename cleanup also strips any `(<name>-Empire)` tag and `(Fan Made)`.
- Setup fails closed: `cjpegli.exe` is installed only if GitHub's digest or the pinned list vouches for it, and it warns when an existing exe is not pinned.
- Setup no longer changes your PowerShell execution policy (it could loosen `AllSigned`/`Restricted`, and the launchers bypass it per process anyway).
- 7-Zip is run with a proper argument list, and repacked archives store non-ASCII names as UTF-8.
- The icon is rebuilt with proper 16-256 px sizes (same artwork; 1 MB to 36 KB), and unused code (a native icon fallback, `Test-ExitCode`) is removed.

### Fixed
- A genuine page named `*_opt.jpg` could be deleted from an archive, and `x.jpg` + `x.png` in one archive could race on a shared temp file. Temp files now have a unique, tool-specific name.
- Originals are no longer recycled unless the new `.cbz` passes `7z t` and contains the expected number of files.
- Output is written to `name.cbz.part` and renamed only when verified; leftover `.part` files and `scripts\Temp` folders from killed runs (older than 24h) are cleaned up at startup.
- Originals are kept and reported wherever a "recycle" would really be a permanent delete: network shares, removable drives, and drives whose Recycle Bin is turned off or smaller than the file. The uninstaller refuses those deletes too.
- The GUI could start a second run while one was active, including through accessibility and automation tools that can press a disabled button. The second run orphaned the first, which then ignored Cancel and recycled its originals. The selection is now locked during a run and a second start is refused.
- Archives inside an older `Optimized Comics` folder (left by a run on a subfolder) were optimized again and recycled.
- A failure after an output was finalized could delete that verified `.cbz`; only `.part` files are cleaned up now.
- An unreadable subfolder, or an error log that cannot be written, no longer aborts the whole run.
- `-DryRun` shows the same `_1` suffixes a real run will use.
- Setup verifies `cjpegli.exe` before moving it into place, so an interrupted setup cannot leave an unverified exe.
- On scaled displays (125-200%) newer PowerShell 7 builds opened the window at its unscaled pixel size with oversized text. Windows now scales it, as before.
- The GUI no longer leaves a PowerShell or Windows Terminal window open next to it. `ComicDiet.bat` and the folder right-click entry start it without a console, and a startup error shows a dialog instead. Re-run `Install.bat` to update an existing right-click entry.
- Totals no longer count failed archives as "original size", which inflated "Space Reclaimed".
- Uninstall could fail to recycle the ComicDiet folder because the shortcut's working directory was inside it.
- Window icon lookup now uses `-LiteralPath` (install folders with `[brackets]`).
- Pasted paths wrapped in quotes (Explorer's "Copy as path") are accepted.
- Header links overlapping, and the Source caption painting over the path box border.

## [1.1.0] - 2026-12-11

### Added
- Lifetime savings history, stored per user in `%LOCALAPPDATA%\ComicDiet\history.jsonl`. The GUI status bar and the CLI summary show the running total.
- GUI: **Open output folder** button after a run, drag-over highlight, and a one-line result such as "Done: 12 converted, 3.4 GB saved (52.6%)".
- CLI exit code: `0` when every archive succeeded, `1` if any failed.
- Setup verifies the `cjpegli.exe` download against GitHub's published SHA-256 digest.

### Changed
- **Keep originals is now unchecked by default**: originals are moved to the Recycle Bin after a successful conversion. Tick the box to keep them.
- Setup uses the newest libjxl release that still ships `cjpegli.exe`, and installs PowerShell 7 and continues without a second run.
- 7-Zip is found via the registry or PATH instead of one hardcoded path.
- GUI wording and layout: clearer labels, aligned controls, readable disabled buttons, wrapped log lines.
- The GUI runs the optimizer as a child process it can stop, so closing the window ends the run.
- `Uninstall.lnk` is no longer tracked in git; setup creates it.

### Fixed
- Setup failing with "Missing dependencies: cjpegli.exe" because newer libjxl releases dropped it from the Windows build.
- Archives and folders with `[brackets]` in their names being mishandled.
- A half-written `.cbz` being left behind when an archive failed.

## [1.0.0] - 2026-05-27

- Initial release: CLI engine, drag-and-drop GUI, installer and uninstaller.

[1.2.0]: https://github.com/slmzayat/ComicDiet/compare/v1.1.0...v1.2.0
[1.1.0]: https://github.com/slmzayat/ComicDiet/compare/v1.0.0...v1.1.0
[1.0.0]: https://github.com/slmzayat/ComicDiet/releases/tag/v1.0.0
