# Changelog

## Unreleased

### Added

- Added `-h`/`--help`, `-V`/`--version`, `-u`/`--update`, `-o`/`--open`, and `--` CLI option handling in `roboto.sh`.
- Added automatic portable Deno JS runtime bootstrap (`bin/<arch>/deno`) and interactive menu `[9]` (`Update tools`) in `roboto.sh`, with graceful offline fallback when Deno cannot be downloaded.
- Added file manager and file location switching in `roboto.sh`: post-download `[O]` (open in file manager, revealing the downloaded file via D-Bus `FileManager1` / `xdg-open` / TUI fallback) and `[L]` (open terminal shell at save location), main menu `[8]`, and `MR_ROBOTO_FILE_MANAGER` override.
- Added `flock` locking (`state/roboto.lock`), atomic fallback directory lock, and active-PID resume checks in `roboto.sh`.
- Added JS runtime detection (`bin/<arch>/deno`, `deno`, `node`, `bun`, `quickjs`), `SIGTERM`, `SIGHUP`, and EOF handling, `--socket-timeout 30` stall protection, and ANSI-stripped `yt-dlp` error/interrupt context logging (with progress-line deduplication) in `roboto.sh`.
- Added offline mock test suite in `tests/test_roboto.sh`.

### Changed

- Removed unused GPU detection, unused `W`/`error_count` variables, and `--no-part` in `roboto.sh` so partial `.part` files resume cleanly.
- Updated download history output in `roboto.sh` to show saved folder locations and respect TTY color detection.

### Fixed

- Fixed exit and interrupt reliability in `roboto.sh`: `yt-dlp` now runs in its own process group over a FIFO so `Ctrl+C` / `SIGTERM` / `SIGHUP` terminate even stalled or `SIGINT`-ignoring downloads immediately; interactive prompts now honor `q`/`quit`/`exit`, `b`/`back`, and `Ctrl+D` without creating `./q` folders or wiping resume state; and FD 9 (`state/roboto.lock`) is closed on child processes.
- Fixed XDG media folder fallback when `xdg-user-dir` returns `$HOME` instead of a subdirectory.
- Fixed pure `/playlist?list=...` handling, normalized per-playlist `--download-archive` keys, and handled playlists with only unavailable items as partial completion while still retrying transient and bot-check errors.
- Fixed audio-only and single-stream completion counting so unfinished or failing downloads are not double-counted or marked complete.
- Fixed cookie browser detection to select the most recently active profile across Firefox, Brave, Chrome, Chromium, Vivaldi, and Opera (including Snap and Flatpak roots).
- Fixed `state/download_history.json` to record actual video or playlist titles instead of the output folder name.

## v2.1.0-beta.1

### Added

- Added Linux beta support through `roboto.sh`.
- Added Linux beta documentation.
- Added help guide.
- Added Linux beta testing checklist.

### Changed

- Updated Linux beta banner wording.
- Kept Windows as the stable supported platform.

### Notes

Linux support is beta. Users should report issues with the command used, full terminal output, and latest log file where possible.
