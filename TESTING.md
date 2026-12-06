# Testing

## Automated tests (Linux)

Run the mock test suite (no network needed):

```bash
./tests/test_roboto.sh
```

This checks syntax, CLI flags (`--help`, `--version`, `--update`, `--open`), URL and profile validation, history titles and paths, playlist flags and archives, partial playlist completion, audio-only profiles, cookie retry limits, active browser profile detection, JS runtime detection and portable Deno bootstrap/fallback, `yt-dlp` error and interrupt context logging, interactive failure and quit/back/EOF handling, resume, locking (including lock FD isolation for detached file managers), file manager / shell location switching, XDG fallback, and `SIGINT`/`SIGTERM` cleanup (including stubborn children).

## Windows manual checklist

### 1. Smoke test
- [ ] Run `roboto.bat`.
- [ ] Check that it initializes and shows the menu without errors.

### 2. Dependency bootstrap
- [ ] Rename or remove `bin/`.
- [ ] Run `roboto.bat`.
- [ ] Check that `yt-dlp` and FFmpeg download into `bin/x64/` or `bin/x86/`.

### 3. Direct mode
- [ ] Run `.\roboto.ps1 -Url "https://youtube.com/watch?v=..." -Profile mobile`.
- [ ] Check that the save-location prompt works and the download completes.

### 4. Resume / interrupt
- [ ] Start a download in interactive mode and press `Ctrl+C` midway.
- [ ] Restart `roboto.bat` and check that it detects and resumes the session.

### 5. Browser-cookie retry
- [ ] Try downloading a sign-in-restricted video.
- [ ] Check that the script catches the auth failure and retries with Microsoft Edge cookies.

## Linux manual checklist (beta)

- [ ] `./tests/test_roboto.sh` passes
- [ ] Fresh clone with `chmod +x roboto.sh` launches cleanly
- [ ] `yt-dlp` and FFmpeg download into `bin/<arch>/` when missing
- [ ] Public video URL downloads in interactive mode and writes the video title to `state/download_history.json`
- [ ] `./roboto.sh --help`, `./roboto.sh --version`, and `./roboto.sh --update` run cleanly and exit `0`
- [ ] Direct mode works: `./roboto.sh "<url>" high` (and `--open` opens the saved location)
- [ ] Post-download `[O]`/`[L]` and menu `[8]` open the file manager or switch into a terminal shell at the saved location
- [ ] A second concurrent `./roboto.sh` run is blocked by `state/roboto.lock` (while a launched file manager does not keep the lock held)
- [ ] `Ctrl+C` keeps resume state and removes temporary `cache/ytdlp_out.*` files
- [ ] Resume restores the saved output directory and playlist mode
- [ ] Failed downloads write `yt-dlp` errors to `logs/`

## PR merge requirements

- [ ] Windows test: required for changes to `roboto.ps1` or `roboto.bat`.
- [ ] Linux test: required for changes to `roboto.sh` (`./tests/test_roboto.sh` + manual smoke check).
- [ ] Documentation accuracy: docs match actual behavior without bloat or duplication.
