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
- Android (Termux): requires `termux-setup-storage` for shared Android storage. Checks writable `~/storage/movies` / `~/storage/shared/Videos` (video) and `~/storage/music` / `~/storage/shared/Music` (audio). If missing, interactive mode prompts to create the folder or default to `~/storage/downloads` (headless defaults to `~/storage/downloads`). If shared storage is unavailable or unwritable, falls back to `downloads/`.

## Linux environment variables

- `MR_ROBOTO_PLAYLIST=yes` - in headless mode, download the full playlist when a video URL also has `list=`. (Pure `/playlist?list=...` URLs always download the playlist.)
- `MR_ROBOTO_COOKIES=yes` - let headless mode retry with browser cookies on sign-in errors (desktop Linux).
- `MR_ROBOTO_COOKIE_BROWSER=<browser>` - pick a specific browser for `--cookies-from-browser` (e.g. `firefox`, `brave:/path/to/profile`, or `none`).
- `MR_ROBOTO_BRAVE_PROFILE=<path>` - override the auto-detected Brave profile path (useful for Snap/Flatpak or multiple profiles).
- `MR_ROBOTO_JS_RUNTIME=<runtime>` - override JS runtime passed to `yt-dlp --js-runtimes` (e.g. `deno:/path/to/deno`, `node:/usr/bin/node`, or `none` to disable JS runtime detection and auto-download).
- `MR_ROBOTO_FILE_MANAGER=<cmd>` - override the file manager used by `[O]`, `[8]`, and `--open` (e.g. `dolphin`, `yazi`, `ranger`).
- `MR_ROBOTO_HOME=<dir>` - override the directory used for `bin/`, `state/`, `logs/`, and `cache/`.
- `MR_ROBOTO_VENV=<dir>` - override the dedicated Python virtual environment path on Termux (default lookup order: `MR_ROBOTO_VENV`, `~/.venvs/roboto`, `<repo>/.venv`).
- `MR_ROBOTO_INSTALL_IMPERSONATE=yes` - opt-in flag for `./roboto.sh --update` on Termux to install optional `cffi` + `curl_cffi` pinned against downgrading `yt-dlp`.

## Android / Termux

### Dependency architecture and automatic resolution

- **Native Termux packages (`pkg`):** `python`, `ffmpeg`, `nodejs` (`pkg install python ffmpeg nodejs`; update with `pkg upgrade`).
- **Dedicated Python venv (`pip`):** `yt-dlp` and `yt-dlp-ejs` installed via `yt-dlp[default]`.
- `roboto.sh` automatically resolves `yt-dlp` from `MR_ROBOTO_VENV`, `~/.venvs/roboto`, or `<repo>/.venv` without activating the venv, and never downloads incompatible desktop Linux binaries into `bin/`.
- `./roboto.sh --update` (or menu `[9]`) upgrades `yt-dlp[default]` inside the resolved venv when present. If no venv exists, interactive runs prompt for confirmation before creating one; non-interactive runs print the manual setup command without modifying disk.

### Optional impersonation support (`cffi` / `curl_cffi`)

`cffi` and `curl_cffi` are optional and not required for normal downloads. To install them on Termux without risking a `yt-dlp` downgrade, run:

```bash
MR_ROBOTO_INSTALL_IMPERSONATE=yes ./roboto.sh --update
```

`roboto.sh` writes a temporary `pip` constraints file pinning `yt-dlp==<installed-version>` and passes `--upgrade-strategy only-if-needed`. If `curl_cffi` is incompatible with your installed `yt-dlp` or Android ABI, the optional install aborts cleanly and preserves your working `yt-dlp`.

### Reddit direct media vs. post extraction

- **Direct media URLs** (such as `https://v.redd.it/<id>/HLSPlaylist.m3u8` or `DASH_*.mp4`) work and automatically include the stable Reddit media ID in the saved filename (`%(title)s [<id>].%(ext)s`) to prevent filename collisions.
- **Reddit post URLs** (`reddit.com/r/.../comments/...`) frequently require authenticated browser sessions or are blocked upstream; because desktop browser cookie extraction is unavailable on Android/Termux, post-page extraction may fail. Prefer direct `v.redd.it` media URLs on Android when available.

### Platform differences (Android/Termux vs. Desktop)

| Capability | Desktop Linux / Windows | Android / Termux |
| :--- | :--- | :--- |
| `yt-dlp` / FFmpeg / JS runtime | Auto-downloaded into `bin/` | Native `pkg` (`python`, `ffmpeg`, `nodejs`) + dedicated Python venv (`yt-dlp[default]`) |
| Browser cookie fallback | Supported (Edge / Firefox / Chromium family) | Not available (no desktop browser cookie access) |
| `--open` / file manager | Native GUI file manager / D-Bus / TUI | TUI file manager (`yazi`, `ranger`, `lf`, `mc`) or `MR_ROBOTO_FILE_MANAGER` |
| Default save directory | XDG `Videos`/`Music` or Windows `Videos`/`Music` | Android shared storage via `termux-setup-storage` (`~/storage/movies`, `music`, `downloads`) |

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

### Sign-in, bot-detection, and HTTP 403 errors

- **Explicit sign-in / bot verification** (e.g. YouTube `LOGIN_REQUIRED` / *"Sign in to confirm you're not a bot"*): Some sites intermittently request authentication on anonymous downloads. On desktop, Mr. Roboto can fall back to browser cookies (Edge on Windows; auto-detected Firefox, Brave, Chrome, Chromium, Vivaldi, or Opera on Linux). On Android/Termux, desktop browser cookie extraction is unavailable — if a YouTube bot check appears intermittently, wait and retry later, or verify `yt-dlp` and Node.js are up to date (`./roboto.sh --update` and `pkg upgrade`).
- **Generic HTTP 403 Forbidden:** Treated separately from sign-in failures. Mr. Roboto retries up to 3 times and preserves `state/session.json` for resume; persistent 403 errors are commonly caused by an outdated `yt-dlp`, missing JS runtime, or upstream CDN/site blocks.

### YouTube JavaScript runtime warning

`yt-dlp` uses a JavaScript runtime to solve YouTube stream challenges (avoiding missing formats and bandwidth throttling).

- **Desktop Linux:** `roboto.sh` uses `bin/<arch>/deno` or an installed `deno`, `node`, `bun`, or `quickjs` runtime automatically, and downloads portable `Deno` into `bin/<arch>/deno` on first run if none is found (unless `MR_ROBOTO_JS_RUNTIME=none`). Run `./roboto.sh --update` (or menu `[9]`) to update bundled `yt-dlp` and `Deno`.
- **Android / Termux:** Install Node.js natively with `pkg install nodejs` (and ensure `yt-dlp-ejs` is installed via `yt-dlp[default]` in your venv).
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
