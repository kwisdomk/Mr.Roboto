# Changelog

## Unreleased

### Added

- Added `flock` locking (`state/roboto.lock`), atomic fallback directory lock, and active-PID resume checks in `roboto.sh`.
- Added JS runtime detection (`deno`, `node`, `bun`, `quickjs`), `SIGTERM` and EOF handling, and ANSI-stripped `yt-dlp` error logging in `roboto.sh`.
- Added offline mock test suite in `tests/test_roboto.sh`.

### Changed

- Removed unused GPU detection and `--no-part` in `roboto.sh` so partial `.part` files resume cleanly.

### Fixed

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
