# Mr. Roboto

Mr. Roboto is a portable media downloader built around [yt-dlp](https://github.com/yt-dlp/yt-dlp) and [FFmpeg](https://ffmpeg.org/).

## Platform status

- Windows: stable (`roboto.bat` / `roboto.ps1`)
- Linux: beta (`roboto.sh`)

For troubleshooting, profiles, and bug reports, see [HELP.md](HELP.md).

## Features

- Downloads `yt-dlp` and FFmpeg automatically on first run if missing (plus Deno on Linux when no JS runtime is installed).
- Interactive terminal menu and direct CLI mode (`--help`, `--version`, `--update`, `--open` on Linux).
- Post-download and menu option on Linux to open saved downloads in your file manager or switch directly to the download location in a terminal shell.
- Video (`ultra`, `high`, `mobile`) and audio (`audio-flac`, `audio-opus`, `audio-mp3`) profiles.
- Resume support for interrupted downloads, plus per-playlist archives on Linux.
- Browser cookie fallback when a site requires sign-in (Edge on Windows; Firefox/Chrome/Chromium/Brave/Vivaldi/Opera on Linux).
- Lockfile on Linux so two runs do not write to the same downloads or state at once.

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

Headless mode defaults to `high` and your XDG `Videos` (or `Music` for audio profiles) folder if omitted. Pass `--open` (`-o`) to open the save location in your file manager after completion. See [HELP.md](HELP.md#linux-environment-variables) for optional flags (`MR_ROBOTO_PLAYLIST`, `MR_ROBOTO_COOKIES`, `MR_ROBOTO_COOKIE_BROWSER`, `MR_ROBOTO_FILE_MANAGER`).
