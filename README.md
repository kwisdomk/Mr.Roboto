# Mr. Roboto

Mr. Roboto is a portable media downloader built around [yt-dlp](https://github.com/yt-dlp/yt-dlp) and [FFmpeg](https://ffmpeg.org/).

## Platform status

- Windows: stable (`roboto.bat` / `roboto.ps1`)
- Linux: beta (`roboto.sh`)
- Android (Termux): beta (`roboto.sh`)

For troubleshooting, profiles, and bug reports, see [HELP.md](HELP.md).

## Features

- Downloads `yt-dlp` and FFmpeg automatically on desktop Linux/Windows if missing (plus Deno on desktop Linux when no JS runtime is installed); on Android/Termux uses native `pkg` packages (`python`, `ffmpeg`, `nodejs`) and a dedicated Python virtual environment for `yt-dlp` + `yt-dlp-ejs`.
- Interactive terminal menu and direct CLI mode (`--help`, `--version`, `--update`, `--open` on Linux/Termux).
- Post-download and menu option on Linux/Termux to open saved downloads in your file manager or switch directly to the download location in a terminal shell.
- Video (`ultra`, `high`, `mobile` — target MKV/MP4 when merging separate streams; already-muxed single streams keep their native container) and audio (`audio-flac`, `audio-opus`, `audio-mp3`) profiles.
- Resume support for interrupted downloads, plus per-playlist archives on Linux/Termux.
- Anonymous downloads by default on Linux and Termux, with an optional [private cookie file](HELP.md#using-a-cookie-file-on-linux-or-termux). Desktop browser fallback is available on Windows (Edge) and Linux (Firefox, Chrome, Chromium, Brave, Vivaldi, or Opera).
- Lockfile on Linux/Termux so two runs do not write to the same downloads or state at once.

## Directory structure

- `roboto.bat` - Windows launcher
- `roboto.ps1` - Windows PowerShell script
- `roboto.sh` - Linux bash script
- `tests/test_roboto.sh` - automated mock tests for `roboto.sh`
- `bin/` - auto-downloaded `yt-dlp`, FFmpeg, and Deno binaries
- `downloads/` - fallback save directory
- `logs/` - session logs (including `yt-dlp` errors)
- `state/` - resume state, download history, lockfile, and playlist archives
- `cache/` - temporary download and extraction files

## Quick start

### Windows

Double-click `roboto.bat` (or run `.\roboto.bat` in a terminal) and follow the prompts. Using `roboto.bat` sets the PowerShell execution policy for that run.

Direct mode:

```powershell
.\roboto.ps1 -Url "https://youtube.com/watch?v=..." -Profile high
```

*Direct mode on Windows still asks to confirm the save location.*

### Linux (beta)

Requires: `bash`, `python3`, `curl` or `wget`, and `tar`.

```bash
chmod +x roboto.sh
./roboto.sh
```

Direct (headless) mode:

```bash
./roboto.sh [--open] [--update] "https://youtube.com/watch?v=..." [profile] [output_dir]
./roboto.sh --update
./roboto.sh --help
```

Headless mode defaults to `high` and your XDG `Videos` (or `Music` for audio profiles) folder if omitted. Pass `--open` (`-o`) to open the save location in your file manager after completion. See [HELP.md](HELP.md#linux-and-termux-environment-variables) for optional settings, including `MR_ROBOTO_COOKIE_FILE` and desktop browser cookie fallback.

### Android / Termux (beta)

`roboto.sh` detects Termux automatically, skips incompatible desktop Linux binaries, and never overwrites Termux system packages.

1. Install native Termux packages and grant Android shared storage access:

```bash
pkg update && pkg upgrade -y
pkg install -y python ffmpeg nodejs
termux-setup-storage
```

2. Run Mr. Roboto:

```bash
chmod +x roboto.sh
./roboto.sh
```

On first interactive run (if `yt-dlp` is not yet installed), Mr. Roboto asks for confirmation to create a dedicated Python virtual environment (`~/.venvs/roboto` by default) and install `yt-dlp[default]` (which includes `yt-dlp-ejs`). You can also set it up manually:

```bash
python3 -m venv ~/.venvs/roboto
~/.venvs/roboto/bin/pip install -U "yt-dlp[default]"
```

**Automatic resolution:** `roboto.sh` automatically resolves `yt-dlp` from `MR_ROBOTO_VENV`, `~/.venvs/roboto`, or project-local `.venv` (no manual `source .../activate` needed), and resolves `python3`, `ffmpeg`, and `node` from Termux's `PATH`.

**Updating on Termux:**
- `./roboto.sh --update` (or menu `[9]`) upgrades `yt-dlp[default]` inside the dedicated Python venv.
- `pkg upgrade` updates native Termux packages (`python`, `ffmpeg`, `nodejs`).

**Android storage & platform differences:**
- Video profiles default to writable `~/storage/movies` (or `~/storage/shared/Videos`); audio profiles default to `~/storage/music` (or `~/storage/shared/Music`). If missing, interactive mode asks whether to create the folder or default to `~/storage/downloads` (headless defaults to `~/storage/downloads`; unwritable/unconfigured storage falls back to `downloads/`).
- For media that requires sign-in, Termux supports an optional `MR_ROBOTO_COOKIE_FILE` kept in private Termux storage. Intermittent YouTube verification can still stop a download.
- `--open` relies on a TUI file manager (e.g. `yazi`, `ranger`, `lf`, `mc`) or `MR_ROBOTO_FILE_MANAGER`.
- See [HELP.md](HELP.md#android--termux) for optional `curl_cffi` setup and Reddit post extraction limitations.
