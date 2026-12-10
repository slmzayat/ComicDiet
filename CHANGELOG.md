# Changelog

All notable changes to this project are documented here.
The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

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

[1.1.0]: https://github.com/slmzayat/ComicDiet/compare/v1.0.0...v1.1.0
[1.0.0]: https://github.com/slmzayat/ComicDiet/releases/tag/v1.0.0
