-# Issue Log

Track bugs, review findings, and reliability issues discovered in Mr. Roboto along with their severities.

## Severity Levels

- **Critical** - Data loss, security vulnerability, or complete breakage of core functionality.
- **High** - Core download, resume, or locking failure, or silent incorrect output in common usage.
- **Medium** - Edge-case bug, temp-file/resource leak, race condition, or degraded UX/performance.
- **Low** - Minor polish, documentation/formatting cleanup, or low-impact edge case.

## Open

| ID | Date | Severity | Area | Issue | Status |
| :--- | :--- | :--- | :--- | :--- | :--- |
| ISS-023 | 2026-12-18 | Low | `roboto.sh` (`open_in_file_manager`) | `--open` lacks native Android file-manager integration on Termux (relies on TUI file managers or `MR_ROBOTO_FILE_MANAGER`). | Open |

## Resolved

| ID | Date | Severity | Area | Issue | Resolution |
| :--- | :--- | :--- | :--- | :--- | :--- |
| ISS-001 | 2026-12-06 | High | `roboto.sh` (`check_deps`, `detect_js_runtime`) | Missing JS runtime caused `[WARN] No JS runtime` in every session, risking missing YouTube formats and CDN throttling. | Added local `bin/<arch>/deno` detection and automatic portable Deno bootstrap (`install_deno`) with graceful offline fallback and `MR_ROBOTO_JS_RUNTIME=none` handling. Verified in `tests/test_roboto.sh` and live `--update` (`deno 2.9.8`). |
| ISS-002 | 2026-12-06 | High | `roboto.sh` (`start_download`) | Bundled `yt-dlp` stayed pinned at `2026.10.26` with no updater, and downloads lacked socket/retry timeouts (observed 35-minute stall on `youtu.be/rEQjDu_obOg`). | Added `-u`/`--update` CLI flag and menu `[9]` updater (updated `bin/x64/yt-dlp` to `2026.12.06`) plus `--socket-timeout 30 --retries 5 --fragment-retries 5`. |
| ISS-003 | 2026-12-06 | Medium | `roboto.sh` (`on_sigint`, `log_ytdlp_errors`) | Interrupting a stalled download deleted `CURRENT_OUT_FILE` without logging `yt-dlp` warnings/progress, and `\r` progress ticks drowned out diagnostics. | Logged deduplicated `yt-dlp` warnings and final progress snapshot on `SIGINT`/`SIGTERM`/`SIGHUP` and `exit_code=130` before cleanup. Verified in `tests/test_roboto.sh`. |
| ISS-004 | 2026-12-06 | Medium | `roboto.sh` (`install_ytdlp`, `install_ffmpeg`) | Invoking `install_ytdlp` under `||` suppressed `set -e`, causing failed downloads to continue and print a false `[OK] yt-dlp installed`. | Added explicit return checks and temp cleanup on download/extraction failures in `install_ytdlp` and `install_ffmpeg`, plus offline regression tests. |
| ISS-005 | 2026-12-06 | Medium | `roboto.sh` (`check_resume`) | Resumed downloads ignored `--open` (`OPEN_AFTER_DOWNLOAD`) and treated `start_download` exit code `3` (EOF/`Q` at cookie prompt) as `0` instead of exiting cleanly. | Propagated exit code `3` in `check_resume` and invoked `open_in_file_manager` when `$OPEN_AFTER_DOWNLOAD` is set on resumed completion. Verified in `tests/test_roboto.sh` (test #38). |
| ISS-006 | 2026-12-06 | Medium | `roboto.sh` (`update_tools`) | `--update` / menu `[9]` re-downloaded the full ~38 MB Deno archive even when `bin/<arch>/deno` was already on the latest version. | Added `_latest_deno_version()` redirect tag check in `update_tools` to skip downloading when `bin/<arch>/deno` matches latest. Verified in `tests/test_roboto.sh` (test #36). |
| ISS-007 | 2026-12-06 | Medium | `roboto.sh` (`install_deno`, `cleanup`, `init_env`) | Interrupting `install_deno` during extraction could leave `bin/<arch>/deno.tmp.<pid>` behind, and `init_env` only pruned `ytdlp_out.*`/`ytdlp_pipe.*` from `cache/`. | Tracked binary temp files via `CURRENT_BIN_TMP` in `cleanup()` (`install_deno`, `install_ffmpeg`) and expanded `init_env()` stale-cache pruning to installer temp files. |
| ISS-008 | 2026-12-06 | Medium | `roboto.sh` (`terminate_active_children`) | Sending `SIGTERM` to `tee` immediately after `wait "$ypid"` could race with FIFO EOF flushing and truncate the final `yt-dlp` line before interrupt logging read it. | Added a short EOF drain grace loop (up to ~300ms) for `tee` before falling back to `kill -TERM "$tpid"`. Verified in `tests/test_roboto.sh` (test #37). |
| ISS-009 | 2026-12-06 | Low | `roboto.sh` (`log_ytdlp_errors`) | On signal interrupt (`level=WARN`), an earlier playlist `ERROR:` line could be dropped if more than 10 status lines followed it. | Preserved up to 20 earlier `WARNING:`/`ERROR:` lines chronologically ahead of the 10-line tail in `log_ytdlp_errors`. Verified in `tests/test_roboto.sh` (test #37). |
| ISS-010 | 2026-12-06 | Low | `CHANGELOG.md` | Extra blank line between bullet items under `### Fixed`. | Removed the stray blank line in `CHANGELOG.md`. |
| ISS-011 | 2026-12-06 | High | `roboto.sh` (`install_ytdlp`, `install_deno`, `install_ffmpeg`) | A failed binary replacement could report `[OK]` and make `--update` exit 0 while leaving temporary files behind. | Checked `chmod`/`mv` (and `cp` in `install_ffmpeg`) explicitly under `||`/`if`, cleaned up temp files and archives on failure, returned `1`, and printed clear warnings in `update_tools`. Verified in `tests/test_roboto.sh` (test #39). |
| ISS-012 | 2026-12-06 | Medium | `roboto.sh` (`select_download_location`, `open_location_menu`, `check_resume`) | Menu `[8]` resolved a relative history path against the current working directory and could open a different directory on a later run. | Canonicalized `DOWNLOAD_DIR` to an absolute path in `select_download_location` and rejected non-absolute paths in `open_location_menu` and `check_resume`. Verified in `tests/test_roboto.sh` (test #40). |
| ISS-013 | 2026-12-06 | Medium | `roboto.sh` (`start_download`) | FIFO creation failure did not stop the runner, allowing a run to report completion without captured output. | Checked `mktemp`, `mkfifo`/`os.mkfifo`, and `[[ -p "$pipe_file" ]]` explicitly before launching `tee` or `yt-dlp`, cleaning up temp artifacts and returning `1` on failure. Verified in `tests/test_roboto.sh` (test #41). |
| ISS-019 | 2026-12-18 | High | `roboto.sh` (`_termux_existing_media_dir`, `select_download_location`) | Storage detection checked directory existence (`-d`) without write permissions (`-w`), allowing existing unwritable directories to pass `mkdir -p`. | Added `-w` write-permission checks to Termux storage candidates and to `select_download_location` fallback (`! mkdir -p ... || [[ ! -w ... ]]`). Verified in `tests/test_roboto.sh` (test #47). |
| ISS-020 | 2026-12-18 | Medium | `roboto.sh` (`check_deps`) | Standalone `--update` on Termux failed unnecessarily when `ffmpeg` was not installed. | Skipped `yt-dlp`/`ffmpeg` checks in `check_deps` for standalone `--update` on Termux (`$UPDATE_TOOLS && ! $HEADLESS_MODE`). Verified in `tests/test_roboto.sh` (test #47). |
| ISS-021 | 2026-12-18 | Medium | `roboto.sh` (`check_deps`) | Combining `--update` with a download URL on Termux returned early before JS runtime detection and skipped the `yt-dlp` check. | Checked both `yt-dlp` and `ffmpeg` on Termux downloads (including `--update <url>`) and let Termux fall through to `detect_js_runtime`. Verified in `tests/test_roboto.sh` (test #47). |
| ISS-022 | 2026-12-18 | Low | `tests/test_roboto.sh` | Test #42 referenced undefined mock scenario `audio_opus_ok` instead of `audio_opus_noconv`. | Updated test #42 to use `audio_opus_noconv`. Verified in `tests/test_roboto.sh` (197 passed). |
