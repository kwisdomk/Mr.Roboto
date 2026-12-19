# Mr. Roboto help

## Profiles

- `ultra` - up to 4K (2160p) video, MKV container when streams are merged
- `high` - up to 1080p video, MP4 container when streams are merged (default)
- `mobile` - up to 720p video, MP4 container when streams are merged
- `audio-flac` - audio extracted and converted to FLAC
- `audio-opus` - native Opus audio stream (smallest), or transcoded to Opus
- `audio-mp3` - audio extracted to 320 kbps MP3

*Note on video containers:* `--merge-output-format` applies only when `yt-dlp` merges separate video and audio streams. Already-muxed single-stream downloads (such as Wikimedia Commons `.ogv` files) retain their native container without lossy re-encoding.

*Note on filenames and duplicates:* Standard site URLs save as `%(title)s.%(ext)s`. Direct media/manifest URLs (`v.redd.it`, `i.redd.it`, `.mp4`, `.m3u8`, `.mpd`, `.ogv`, etc.) append a stable `[<id>]` suffix to prevent collisions across generic basenames (`HLSPlaylist`, `DASH_720`, `index`, `video`). Endpoints that redirect to opaque server filenames (such as UUID CDN URLs) inherit the server's filename because no page metadata is available. Re-running a URL whose output already exists (or whose playlist items are all archived) reports `Already downloaded` rather than `Download complete!`.

## Save locations

- Windows: defaults to your `Videos` (or `Music` for audio profiles) folder; falls back to `downloads/`.
- Linux: defaults to your XDG `VIDEOS` / `MUSIC` directory (`~/Videos` or `~/Music`); falls back to `downloads/`.
- Android (Termux): requires `termux-setup-storage` for shared Android storage. Checks writable `~/storage/movies` / `~/storage/shared/Videos` (video) and `~/storage/music` / `~/storage/shared/Music` (audio). If missing, interactive mode prompts to create the folder or default to `~/storage/downloads` (headless defaults to `~/storage/downloads`). If shared storage is unavailable or unwritable, falls back to `downloads/`.

## Linux and Termux environment variables

- `MR_ROBOTO_PLAYLIST=yes` - in headless mode, download the full playlist when a video URL also has `list=`. (Pure `/playlist?list=...` URLs always download the playlist.)
- `MR_ROBOTO_COOKIE_FILE=<path>` - use a private Netscape-format cookie file for media that requires sign-in on Linux or Termux.
- `MR_ROBOTO_COOKIES=yes` - allow headless desktop Linux to retry with browser cookies on an explicit sign-in error.
- `MR_ROBOTO_COOKIE_BROWSER=<browser>` - choose a desktop Linux browser for `--cookies-from-browser` (e.g. `firefox`, `brave:/path/to/profile`, or `none`).
- `MR_ROBOTO_BRAVE_PROFILE=<path>` - override the auto-detected Brave profile path on desktop Linux.
- `MR_ROBOTO_JS_RUNTIME=<runtime>` - override JS runtime passed to `yt-dlp --js-runtimes` (e.g. `deno:/path/to/deno`, `node:/usr/bin/node`, or `none` to disable JS runtime detection and auto-download).
- `MR_ROBOTO_FILE_MANAGER=<cmd>` - override the file manager used by `[O]`, `[8]`, and `--open` (e.g. `dolphin`, `yazi`, `ranger`).
- `MR_ROBOTO_HOME=<dir>` - override the directory used for `bin/`, `state/`, `logs/`, and `cache/`.
- `MR_ROBOTO_VENV=<dir>` - override the dedicated Python virtual environment path on Termux (default lookup order: `MR_ROBOTO_VENV`, `~/.venvs/roboto`, `<repo>/.venv`).
- `MR_ROBOTO_INSTALL_IMPERSONATE=yes` - opt-in flag for `./roboto.sh --update` on Termux to install optional `cffi` + `curl_cffi` pinned against downgrading `yt-dlp`.

### Using a cookie file on Linux or Termux

Use an existing Netscape-format cookie file for a session authorized to access the media. Keep it outside the repository and, on Android, in Termux's private home directory. Mr. Roboto requires a readable regular file owned by your user with owner-only permissions. See [yt-dlp's cookie file FAQ](https://github.com/yt-dlp/yt-dlp/wiki/FAQ#how-do-i-pass-cookies-to-yt-dlp) and [YouTube account cookie guidance](https://github.com/yt-dlp/yt-dlp/wiki/Extractors#exporting-youtube-cookies).

```bash
chmod 600 "$HOME/.config/mr-roboto/cookies.txt"
MR_ROBOTO_COOKIE_FILE="$HOME/.config/mr-roboto/cookies.txt" ./roboto.sh "<media-url>" high
```

The variable opts the run into file-based authentication from the first attempt. Mr. Roboto passes a private temporary copy to yt-dlp, skips yt-dlp configuration files in this mode, and deletes the copy at the end of the attempt. Set the variable again when resuming with the same file. Keep cookie files out of commits and issue reports.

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
- **Reddit post URLs** (`reddit.com/r/.../comments/...`) can fail during extraction even when the direct `v.redd.it` media URL works.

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

### Download errors on Linux and Termux

- **Sign-in required** (`LOGIN_REQUIRED`, an age-confirmation request, or another explicit authentication error). Use `MR_ROBOTO_COOKIE_FILE` for an account that can access the media. Desktop Linux also offers one browser-cookie retry with interactive consent or `MR_ROBOTO_COOKIES=yes` in direct mode.
- **Bot verification** (for example, YouTube asks you to confirm you are human). Mr. Roboto stops retrying and retains resumable state. Check the URL on the site and try again later. Intermittent verification has occurred in both native Termux and SSH sessions.
- **HTTP 403 Forbidden.** The server refused the request. Check whether the URL is still accessible.
- **Rate limiting** (for example, HTTP 429). Wait before resuming. Mr. Roboto stops its retry loop for this failure.
- **JavaScript challenge failure.** Update yt-dlp and check the runtime details below.
- **Temporary network or server error** (for example, a read timeout or HTTP 503). Check your connection and try again later.

Mr. Roboto makes up to three download attempts for generic HTTP 403 and temporary network errors. These failures preserve the resume state, partial files, and playlist archives.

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
