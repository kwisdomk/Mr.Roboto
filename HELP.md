# Mr. Roboto help

## Profiles

- `ultra` - up to 4K (2160p) video, MKV container
- `high` - up to 1080p video, MP4 container (default)
- `mobile` - up to 720p video, MP4 container
- `audio-flac` - audio extracted and converted to FLAC
- `audio-opus` - native Opus audio stream (smallest)
- `audio-mp3` - audio extracted to 320 kbps MP3

## Save locations

- Windows: defaults to your `Videos` (or `Music` for audio profiles) folder; falls back to `downloads/`.
- Linux: defaults to your XDG `VIDEOS` / `MUSIC` directory (`~/Videos` or `~/Music`); falls back to `downloads/`.

## Linux environment variables

- `MR_ROBOTO_PLAYLIST=yes` - in headless mode, download the full playlist when a video URL also has `list=`. (Pure `/playlist?list=...` URLs always download the playlist.)
- `MR_ROBOTO_COOKIES=yes` - let headless mode retry with browser cookies on sign-in errors.
- `MR_ROBOTO_COOKIE_BROWSER=<browser>` - pick a specific browser for `--cookies-from-browser` (e.g. `firefox`, `brave:/path/to/profile`, or `none`).
- `MR_ROBOTO_BRAVE_PROFILE=<path>` - override the auto-detected Brave profile path (useful for Snap/Flatpak or multiple profiles).
- `MR_ROBOTO_JS_RUNTIME=<runtime>` - override JS runtime passed to `yt-dlp --js-runtimes` (e.g. `deno:/path/to/deno`, `node:/usr/bin/node`, or `none` to disable JS runtime detection and auto-download).
- `MR_ROBOTO_FILE_MANAGER=<cmd>` - override the file manager used by `[O]`, `[8]`, and `--open` (e.g. `dolphin`, `yazi`, `ranger`).
- `MR_ROBOTO_HOME=<dir>` - override the directory used for `bin/`, `state/`, `logs/`, and `cache/`.

## Common issues

### Windows execution policy warning

Run `.\roboto.bat` instead of `.\roboto.ps1`. The batch file bypasses the execution policy for that run only.

### Permission denied on Linux

```bash
chmod +x roboto.sh
./roboto.sh
```

### `python3` not found on Linux

`roboto.sh` uses `python3` for JSON state, history, and parsing `yt-dlp` output. Install it with your package manager (e.g. `sudo pacman -S python` on Arch, `sudo apt install python3` on Debian/Ubuntu).

### Another instance is already running (Linux)

`roboto.sh` keeps a `flock` lock at `state/roboto.lock` so two runs cannot overwrite the same files or corrupt `state/session.json`. Wait for the running PID to finish before starting another run. Note that `state/roboto.lock` remains on disk after exit (the kernel releases the lock automatically when the process closes). `./roboto.sh --help` and `--version` run without acquiring the lock.

### `yt-dlp` or FFmpeg failed to download

Check your network connection and run Mr. Roboto again. If it keeps failing, include the latest file from `logs/` when opening an issue.

### Sign-in or bot-detection errors

Some sites need a logged-in browser session. Mr. Roboto falls back to browser cookies on sign-in failures (Edge on Windows; on Linux it auto-selects the most recently active profile across Firefox, Brave, Chrome, Chromium, Vivaldi, and Opera, including Snap/Flatpak installs). Make sure you are signed in to the site in that browser.

### YouTube JavaScript runtime warning

`yt-dlp` uses a JavaScript runtime to solve YouTube stream challenges (avoiding missing formats and bandwidth throttling).

- **Linux:** `roboto.sh` uses `bin/<arch>/deno` or an installed `deno`, `node`, `bun`, or `quickjs` runtime automatically, and downloads portable `Deno` into `bin/<arch>/deno` on first run if none is found (unless `MR_ROBOTO_JS_RUNTIME=none`). Run `./roboto.sh --update` (or menu `[9]`) to update bundled `yt-dlp` and `Deno`.
- **Windows:** Install Deno manually (`winget install DenoLand.Deno`) and restart your terminal.

## Reporting issues

When opening an issue, include:

- Operating system (and Linux distro/version if applicable)
- CPU architecture (`x86_64`, `arm64`, etc.)
- Shell or PowerShell version
- Command run (and whether interactive or direct mode)
- Full terminal output
- Latest log file from `logs/`
- Contents of `state/session.json` (for resume issues)
