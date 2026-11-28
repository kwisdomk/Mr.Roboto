#!/usr/bin/env bash
# Mr. Roboto - Linux media downloader (bash)
# Requires: bash, python3, curl or wget, tar.
set -euo pipefail

VERSION="2.1.0-beta.1"
SCRIPT_DIR="${MR_ROBOTO_HOME:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"

case "$(uname -m)" in
    x86_64)        ARCH="x64";   YTDLP_SUFFIX="linux";         FFMPEG_SUFFIX="linux64"    ;;
    aarch64|arm64) ARCH="arm64"; YTDLP_SUFFIX="linux_aarch64"; FFMPEG_SUFFIX="linuxarm64" ;;
    *)
        printf '%s\n' "[ERROR] Unsupported CPU architecture: $(uname -m) (supported: x86_64, aarch64)." >&2
        exit 1
        ;;
esac

BIN_DIR="$SCRIPT_DIR/bin/$ARCH"
LOG_DIR="$SCRIPT_DIR/logs"
STATE_DIR="$SCRIPT_DIR/state"
ARCHIVE_DIR="$STATE_DIR/archives"
CACHE_DIR="$SCRIPT_DIR/cache"
STATE_FILE="$STATE_DIR/session.json"
HISTORY_FILE="$STATE_DIR/download_history.json"
LOCK_FILE="$STATE_DIR/roboto.lock"

YTDLP_URL="https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp_${YTDLP_SUFFIX}"
FFMPEG_URL="https://github.com/BtbN/FFmpeg-Builds/releases/download/latest/ffmpeg-master-latest-${FFMPEG_SUFFIX}-gpl.tar.xz"

if [[ -t 1 ]]; then
    R=$'\033[0;31m' G=$'\033[0;32m' Y=$'\033[1;33m'
    C=$'\033[0;36m' W=$'\033[1;37m' D=$'\033[2;37m' N=$'\033[0m'
else
    R='' G='' Y='' C='' W='' D='' N=''
fi

LOG_FILE=""
DOWNLOAD_DIR=""
HEADLESS_MODE=false
CURRENT_OUT_FILE=""
CURRENT_TMP_FILE=""
CURRENT_TMP_DIR=""
FALLBACK_LOCK_DIR=""
JS_RUNTIME_SPEC=""

cleanup() {
    if [[ -n "$CURRENT_OUT_FILE" && -f "$CURRENT_OUT_FILE" ]]; then
        rm -f "$CURRENT_OUT_FILE"
    fi
    if [[ -n "$CURRENT_TMP_FILE" && -f "$CURRENT_TMP_FILE" ]]; then
        rm -f "$CURRENT_TMP_FILE"
    fi
    if [[ -n "$CURRENT_TMP_DIR" && -d "$CURRENT_TMP_DIR" ]]; then
        rm -rf "$CURRENT_TMP_DIR"
    fi
    if [[ -n "$FALLBACK_LOCK_DIR" && -d "$FALLBACK_LOCK_DIR" ]]; then
        rm -rf "$FALLBACK_LOCK_DIR"
    fi
}

on_sigint() {
    printf '\n\n  %s\n' "${Y}[!] Interrupted (Ctrl+C).${N}"
    printf '  %s\n\n' "${D}In-progress download state preserved. Run again to resume.${N}"
    log WARN "Interrupted via SIGINT; state preserved."
    exit 130
}

on_sigterm() {
    log WARN "Interrupted via SIGTERM; state preserved."
    exit 143
}

trap cleanup EXIT
trap on_sigint INT
trap on_sigterm TERM

# =============================================================================
# Logging and locking
# =============================================================================

log() {
    [[ -n "$LOG_FILE" ]] || return 0
    printf '[%s] [%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" "$2" >> "$LOG_FILE"
}

init_logging() {
    local ts
    ts=$(date '+%Y%m%d_%H%M%S')
    LOG_FILE="$LOG_DIR/session_${ts}.log"
    find "$LOG_DIR" -name 'session_*.log' -mtime +30 -delete 2>/dev/null || true
    log INFO "=== Mr. Roboto v${VERSION} (bash) ==="
    log INFO "Session started: $(date '+%Y-%m-%d %H:%M:%S')"
    log INFO "OS: $(uname -srm)"
}

acquire_lock() {
    mkdir -p "$STATE_DIR"
    if command -v flock &>/dev/null; then
        # Open append-only so checking the lock never truncates an active PID.
        exec 9>>"$LOCK_FILE"
        if ! flock -n 9; then
            local other_pid
            other_pid=$(cat "$LOCK_FILE" 2>/dev/null || true)
            printf '%s\n' "${R}[ERROR] Another Mr. Roboto instance is already running${other_pid:+ (PID $other_pid)}.${N}" >&2
            exit 1
        fi
        printf '%s\n' "$$" > "$LOCK_FILE"
    else
        local lock_dir="${LOCK_FILE}.d"
        if ! mkdir "$lock_dir" 2>/dev/null; then
            local other_pid
            other_pid=$(cat "$lock_dir/pid" 2>/dev/null || true)
            if [[ -z "$other_pid" ]]; then
                sleep 0.1
                other_pid=$(cat "$lock_dir/pid" 2>/dev/null || true)
            fi
            if [[ "$other_pid" =~ ^[1-9][0-9]*$ ]] && kill -0 "$other_pid" 2>/dev/null; then
                printf '%s\n' "${R}[ERROR] Another Mr. Roboto instance is already running (PID $other_pid).${N}" >&2
                exit 1
            fi
            rm -rf "$lock_dir"
            if ! mkdir "$lock_dir" 2>/dev/null; then
                printf '%s\n' "${R}[ERROR] Another Mr. Roboto instance is already running.${N}" >&2
                exit 1
            fi
        fi
        FALLBACK_LOCK_DIR="$lock_dir"
        printf '%s\n' "$$" > "$lock_dir/pid.tmp.$$"
        mv -f "$lock_dir/pid.tmp.$$" "$lock_dir/pid"
    fi
}

init_env() {
    local d
    for d in "$BIN_DIR" "$LOG_DIR" "$STATE_DIR" "$ARCHIVE_DIR" "$CACHE_DIR" "$SCRIPT_DIR/downloads"; do
        mkdir -p "$d"
    done
    acquire_lock
    find "$CACHE_DIR" -maxdepth 1 -name 'ytdlp_out.*' -mmin +60 -delete 2>/dev/null || true
    init_logging
    log INFO "Environment ready. Arch: $ARCH"
}

# =============================================================================
# Dependencies
# =============================================================================

find_binary() {
    if [[ -x "$BIN_DIR/$1" ]]; then
        printf '%s' "$BIN_DIR/$1"
    elif command -v "$1" &>/dev/null; then
        command -v "$1"
    else
        return 1
    fi
}

_download_file() {
    local url="$1" dest="$2"
    if command -v curl &>/dev/null; then
        curl -fsSL --progress-bar "$url" -o "$dest"
    elif command -v wget &>/dev/null; then
        wget -q --show-progress "$url" -O "$dest"
    else
        printf '%s\n' "${R}[ERROR] Neither curl nor wget found.${N}" >&2
        return 1
    fi
}

install_ytdlp() {
    printf '  %s\n' "${Y}Downloading yt-dlp...${N}"
    log INFO "Downloading yt-dlp: $YTDLP_URL"
    local tmp="$CACHE_DIR/yt-dlp.tmp.$$"
    CURRENT_TMP_FILE="$tmp"
    _download_file "$YTDLP_URL" "$tmp"
    chmod +x "$tmp"
    mv -f "$tmp" "$BIN_DIR/yt-dlp"
    CURRENT_TMP_FILE=""
    log INFO "yt-dlp installed: $BIN_DIR/yt-dlp"
    printf '  %s\n' "${G}[OK] yt-dlp installed${N}"
}

install_ffmpeg() {
    printf '  %s\n' "${Y}Downloading FFmpeg (large file, please wait)...${N}"
    log INFO "Downloading FFmpeg: $FFMPEG_URL"
    local archive="$CACHE_DIR/ffmpeg.tar.xz.$$"
    local extract="$CACHE_DIR/ffmpeg_extract.$$"
    CURRENT_TMP_FILE="$archive"
    CURRENT_TMP_DIR="$extract"

    _download_file "$FFMPEG_URL" "$archive"

    printf '  %s\n' "${Y}Extracting FFmpeg...${N}"
    rm -rf "$extract"
    mkdir -p "$extract"
    tar -xJf "$archive" -C "$extract"

    local ffmpeg_path bin_dir=""
    ffmpeg_path=$(find "$extract" -name 'ffmpeg' -type f | head -1)
    if [[ -n "$ffmpeg_path" ]]; then
        bin_dir=$(dirname "$ffmpeg_path")
    fi
    if [[ -z "$bin_dir" ]]; then
        log ERROR "ffmpeg binary not found in downloaded archive."
        printf '%s\n' "${R}[ERROR] ffmpeg not found in downloaded archive.${N}" >&2
        rm -f "$archive"; CURRENT_TMP_FILE=""
        rm -rf "$extract"; CURRENT_TMP_DIR=""
        return 1
    fi

    local b
    for b in ffmpeg ffprobe; do
        if [[ -f "$bin_dir/$b" ]]; then
            cp "$bin_dir/$b" "$BIN_DIR/$b.tmp.$$"
            chmod +x "$BIN_DIR/$b.tmp.$$"
            mv -f "$BIN_DIR/$b.tmp.$$" "$BIN_DIR/$b"
            log INFO "$b installed: $BIN_DIR/$b"
        fi
    done

    rm -f "$archive"; CURRENT_TMP_FILE=""
    rm -rf "$extract"; CURRENT_TMP_DIR=""
    printf '  %s\n' "${G}[OK] FFmpeg installed${N}"
}

detect_js_runtime() {
    if [[ -n "${MR_ROBOTO_JS_RUNTIME:-}" ]]; then
        [[ "$MR_ROBOTO_JS_RUNTIME" == "none" ]] && return 1
        printf '%s' "$MR_ROBOTO_JS_RUNTIME"
        return 0
    fi

    local bin=""
    if bin=$(command -v deno 2>/dev/null); then
        printf 'deno:%s' "$bin"; return 0
    elif [[ -x "$HOME/.deno/bin/deno" ]]; then
        printf 'deno:%s' "$HOME/.deno/bin/deno"; return 0
    elif bin=$(command -v node 2>/dev/null || command -v nodejs 2>/dev/null); then
        printf 'node:%s' "$bin"; return 0
    elif bin=$(command -v bun 2>/dev/null); then
        printf 'bun:%s' "$bin"; return 0
    elif [[ -x "$HOME/.bun/bin/bun" ]]; then
        printf 'bun:%s' "$HOME/.bun/bin/bun"; return 0
    elif bin=$(command -v qjs 2>/dev/null); then
        printf 'quickjs:%s' "$bin"; return 0
    fi
    return 1
}

check_deps() {
    printf '  Checking dependencies...\n'
    log INFO "Checking dependencies..."

    if ! command -v python3 &>/dev/null; then
        log ERROR "python3 not found."
        printf '%s\n' "${R}[ERROR] python3 is required. Install python3 (e.g. 'sudo pacman -S python' or 'sudo apt install python3') and retry.${N}" >&2
        exit 1
    fi

    local ytdlp_bin ffmpeg_bin
    ytdlp_bin=$(find_binary yt-dlp || true)
    if [[ -z "$ytdlp_bin" ]]; then
        install_ytdlp
    else
        log INFO "yt-dlp: $ytdlp_bin"
    fi

    ffmpeg_bin=$(find_binary ffmpeg || true)
    if [[ -z "$ffmpeg_bin" ]]; then
        install_ffmpeg
    else
        log INFO "ffmpeg: $ffmpeg_bin"
    fi

    JS_RUNTIME_SPEC=$(detect_js_runtime || true)
    if [[ -n "$JS_RUNTIME_SPEC" ]]; then
        log INFO "JS runtime: $JS_RUNTIME_SPEC"
    else
        log WARN "No JS runtime (deno/node/bun/qjs) found. Some YouTube formats may be missing."
        printf '\n  %s\n' "${Y}[WARN] No JS runtime (deno/node/bun) detected.${N}"
        printf '  %s\n'   "${D}Some YouTube formats may be missing without it.${N}"
        printf '  %s\n\n' "${C}Install: sudo pacman -S deno  (or: curl -fsSL https://deno.land/install.sh | sh)${N}"
    fi

    printf '  %s\n' "${G}[OK] Dependencies ready${N}"
    log INFO "All dependencies ready."
}

# =============================================================================
# Banner and menu
# =============================================================================

_box_line() {
    local color="$1" text="$2"
    printf '%s  |  %-53s  |%s\n' "$color" "$text" "$N"
}

show_banner() {
    local ytdlp ffmpeg ytver ffver
    ytdlp=$(find_binary yt-dlp || true)
    ffmpeg=$(find_binary ffmpeg || true)
    if [[ -n "$ytdlp" ]]; then ytver=$("$ytdlp" --version 2>/dev/null || printf '?'); else ytver="not installed"; fi
    if [[ -n "$ffmpeg" ]]; then ffver=$("$ffmpeg" -version 2>/dev/null | awk 'NR==1{print $3}' || true); ffver="${ffver:-?}"; else ffver="not installed"; fi

    printf '\n'
    printf '%s\n' "${C}  +=========================================================+${N}"
    _box_line "$C" "Mr. Roboto v${VERSION}"
    _box_line "$C" "Portable media downloader"
    printf '%s\n' "${C}  +=========================================================+${N}"
    printf '\n'
    printf '%s\n' "${Y}  System info${N}"
    printf '%s\n' "${D}  ---------------------------------------------------------${N}"
    printf '  %-10s: %s\n' "Arch"   "$ARCH"
    printf '  %-10s: %s\n' "yt-dlp" "$ytver"
    printf '  %-10s: %s\n' "FFmpeg" "$ffver"
    printf '%s\n' "${D}  ---------------------------------------------------------${N}"
    printf '  %s\n\n' "${G}Ready to download.${N}"
}

show_menu() {
    printf '\n'
    printf '%s\n' "${D}  +---------------------------------------------------------+${N}"
    _box_line "$C" "Mr. Roboto"
    printf '%s\n' "${D}  +---------------------------------------------------------+${N}"
    _box_line "$D" "Video"
    _box_line ""   "[1] ultra   4K MKV      (up to 2160p)"
    _box_line "$G" "[2] high    1080p MP4   (default)"
    _box_line "$Y" "[3] mobile  720p MP4    (smaller file)"
    printf '%s\n' "${D}  +---------------------------------------------------------+${N}"
    _box_line "$D" "Audio only"
    _box_line ""   "[4] flac    FLAC audio  (re-encoded to FLAC)"
    _box_line "$C" "[5] opus    Opus audio  (native stream, smallest)"
    _box_line ""   "[6] mp3     MP3 320k    (broad compatibility)"
    printf '%s\n' "${D}  +---------------------------------------------------------+${N}"
    _box_line "$C" "[7] Download history"
    _box_line "$R" "[Q] Quit"
    printf '%s\n' "${D}  +---------------------------------------------------------+${N}"
    printf '\n'
}

# =============================================================================
# Validation and resume state
# =============================================================================

is_valid_profile() {
    case "$1" in
        ultra|high|mobile|audio-flac|audio-opus|audio-mp3) return 0 ;;
        *) return 1 ;;
    esac
}

validate_url() {
    local url="$1"
    [[ -n "$url" ]] || return 1
    [[ "$url" =~ ^https?://[^[:space:]]+$ ]] || return 1
    local lower="${url,,}"
    [[ "$lower" == *file://* || "$lower" == *javascript:* ]] && return 1
    # Reject smuggled data: URIs (e.g. /data:text/html) without blocking words like metadata:.
    [[ "$lower" =~ (^|[^a-z0-9])data: ]] && return 1
    return 0
}

is_pure_playlist_url() {
    local url="$1"
    # True for playlist URLs with a list= query param and no specific video target.
    [[ "$url" =~ [\?\&]list= ]] || return 1
    [[ "$url" =~ [\?\&]v= ]] && return 1
    [[ "$url" == *youtu.be/* || "$url" == */shorts/* || "$url" == */live/* ]] && return 1
    return 0
}

save_state() {
    local url="$1" profile="$2" dir="$3" playlist_mode="${4:-}" ts
    ts=$(date '+%Y-%m-%dT%H:%M:%S%z')
    python3 - "$url" "$profile" "$dir" "$playlist_mode" "$ts" "$$" "$STATE_FILE" <<'PYEOF'
import json, os, sys

url, profile, dir_, pl_mode, ts, pid, path = sys.argv[1:8]
data = {
    "url": url,
    "profile": profile,
    "downloadDir": dir_,
    "playlistMode": pl_mode,
    "status": "in_progress",
    "timestamp": ts,
    "pid": int(pid),
}
tmp = f"{path}.tmp.{os.getpid()}"
with open(tmp, "w", encoding="utf-8") as f:
    json.dump(data, f)
os.replace(tmp, path)
PYEOF
    log DEBUG "State saved."
}

clear_state() {
    rm -f "$STATE_FILE"
}

_json_field() {
    local file="$1" field="$2"
    python3 - "$file" "$field" <<'PYEOF' 2>/dev/null || true
import json, sys
try:
    with open(sys.argv[1], encoding="utf-8") as f:
        d = json.load(f)
    v = d.get(sys.argv[2], "")
    print("" if v is None else v)
except Exception:
    pass
PYEOF
}

check_resume() {
    [[ -f "$STATE_FILE" ]] || return 0
    local status
    status=$(_json_field "$STATE_FILE" status)
    [[ "$status" == "in_progress" ]] || { clear_state; return 0; }

    # Discard state older than 2 hours before checking PID (avoids recycled PIDs blocking cleanup).
    local ts stale
    ts=$(_json_field "$STATE_FILE" timestamp)
    stale=$(python3 - "$ts" <<'PYEOF' 2>/dev/null || printf 'no'
import sys
from datetime import datetime, timezone, timedelta
try:
    ts = datetime.fromisoformat(sys.argv[1])
    if ts.tzinfo is None:
        ts = ts.replace(tzinfo=timezone.utc)
    print("yes" if (datetime.now(timezone.utc) - ts) > timedelta(hours=2) else "no")
except Exception:
    print("no")
PYEOF
)
    [[ "$stale" == "yes" ]] && { clear_state; return 0; }

    local state_pid
    state_pid=$(_json_field "$STATE_FILE" pid)
    if [[ "$state_pid" =~ ^[1-9][0-9]*$ && "$state_pid" != "$$" ]] && kill -0 "$state_pid" 2>/dev/null; then
        log WARN "State belongs to active PID $state_pid; skipping resume prompt."
        return 0
    fi

    local url profile dir playlist_mode
    url=$(_json_field "$STATE_FILE" url)
    profile=$(_json_field "$STATE_FILE" profile)
    dir=$(_json_field "$STATE_FILE" downloadDir)
    playlist_mode=$(_json_field "$STATE_FILE" playlistMode)

    if ! validate_url "$url" || ! is_valid_profile "$profile"; then
        clear_state
        return 0
    fi

    printf '\n  %s\n' "${Y}Interrupted download detected:${N}"
    printf '    %-12s: %s\n' "URL"     "$url"
    printf '    %-12s: %s\n' "Profile" "$profile"
    local ans
    read -r -p "  Resume this download? [Y/N]: " ans || { printf '\n'; return 0; }
    if [[ "$ans" =~ ^[Yy] ]]; then
        if [[ -n "$dir" ]]; then
            DOWNLOAD_DIR="$dir"
            log INFO "Restored download dir from state: $DOWNLOAD_DIR"
        else
            select_download_location "$profile"
        fi
        start_download "$url" "$profile" "$DOWNLOAD_DIR" "$playlist_mode" || true
    else
        clear_state
    fi
}

# =============================================================================
# Download history
# =============================================================================

save_history() {
    local title="$1" url="$2" profile="$3" dir="$4" status="${5:-completed}"
    local now
    now=$(date '+%Y-%m-%d %H:%M:%S')
    python3 - "$HISTORY_FILE" "$title" "$url" "$profile" "$dir" "$now" "$status" <<'PYEOF'
import json, os, sys

path, title, url, profile, dir_, ts, status = sys.argv[1:8]
rec = {
    "title": title,
    "url": url,
    "profile": profile,
    "path": dir_,
    "time": ts,
    "status": status,
}
h = []
if os.path.exists(path):
    try:
        with open(path, encoding="utf-8") as fp:
            h = json.load(fp)
        if not isinstance(h, list):
            h = [h]
    except Exception:
        h = []
h.append(rec)
tmp = f"{path}.tmp.{os.getpid()}"
with open(tmp, "w", encoding="utf-8") as fp:
    json.dump(h, fp, indent=2)
os.replace(tmp, path)
PYEOF
}

show_history() {
    if [[ ! -f "$HISTORY_FILE" ]]; then
        printf '\n  %s\n\n' "${Y}No downloads yet.${N}"
        return
    fi
    printf '\n%s\n\n' "${C}=== Previous downloads ===${N}"
    python3 - "$HISTORY_FILE" <<'PYEOF'
import json, sys
try:
    with open(sys.argv[1], encoding="utf-8") as f:
        h = json.load(f)
    if not isinstance(h, list):
        h = [h]
    for item in reversed(h[-20:]):
        status = item.get("status", "completed")
        meta = f"{item.get('time', '')} | {item.get('profile', '')}"
        if status and status != "completed":
            meta += f" | {status}"
        print(f"  \033[36m• {item.get('title', 'Unknown')}\033[0m")
        print(f"    {meta}")
        print(f"    \033[2;37m{item.get('url', '')}\033[0m\n")
except Exception as e:
    print(f"  Error reading history: {e}")
PYEOF
}

# =============================================================================
# Download location
# =============================================================================

select_download_location() {
    local profile="$1" custom_dir="${2:-}" label default_dir xdg_result

    if [[ "$profile" == audio-* ]]; then
        label="Music"
        xdg_result=$(command -v xdg-user-dir &>/dev/null && xdg-user-dir MUSIC 2>/dev/null || true)
        default_dir="${xdg_result:-$HOME/Music}"
    else
        label="Videos"
        xdg_result=$(command -v xdg-user-dir &>/dev/null && xdg-user-dir VIDEOS 2>/dev/null || true)
        default_dir="${xdg_result:-$HOME/Videos}"
    fi

    if $HEADLESS_MODE; then
        [[ -n "$custom_dir" ]] && default_dir="$custom_dir"
        log INFO "Headless mode: using download location: $default_dir"
    else
        printf '\n'
        printf '  %s\n' "${D}Default save location (${label}): ${default_dir}${N}"
        printf '  %s\n' "${D}Press Enter to accept, or type a custom path:${N}"
        local custom
        read -r -p "  Path: " custom || custom=""
        if [[ -n "$custom" ]]; then
            custom="${custom#\"}" ; custom="${custom%\"}"
            custom="${custom#\'}" ; custom="${custom%\'}"
            [[ "$custom" == "~" ]] && custom="$HOME"
            # shellcheck disable=SC2088
            [[ "$custom" == "~/"* ]] && custom="$HOME/${custom:2}"
            default_dir="$custom"
        fi
    fi

    if ! mkdir -p "$default_dir" 2>/dev/null; then
        log WARN "Could not create '$default_dir'; falling back to $SCRIPT_DIR/downloads"
        default_dir="$SCRIPT_DIR/downloads"
        mkdir -p "$default_dir"
    fi

    DOWNLOAD_DIR="$default_dir"
    log INFO "Download location set: $DOWNLOAD_DIR"
}

# =============================================================================
# Browser cookies and output parsing
# =============================================================================

get_cookie_browser() {
    if [[ -n "${MR_ROBOTO_COOKIE_BROWSER:-}" ]]; then
        [[ "$MR_ROBOTO_COOKIE_BROWSER" == "none" ]] && return 1
        printf '%s' "$MR_ROBOTO_COOKIE_BROWSER"
        return 0
    fi

    if [[ -n "${MR_ROBOTO_BRAVE_PROFILE:-}" ]]; then
        printf '%s' "brave:${MR_ROBOTO_BRAVE_PROFILE}"
        return 0
    fi

    local spec
    spec=$(python3 - "$HOME" <<'PYEOF' 2>/dev/null || true
import os, sys

home = sys.argv[1]
browsers = [
    ("firefox", "cookies.sqlite", [
        os.path.join(home, ".mozilla", "firefox"),
        os.path.join(home, "snap", "firefox", "common", ".mozilla", "firefox"),
        os.path.join(home, ".var", "app", "org.mozilla.firefox", ".mozilla", "firefox"),
    ]),
    ("brave", "cookies", [
        os.path.join(home, ".config", "BraveSoftware", "Brave-Browser"),
        os.path.join(home, "snap", "brave", "current", ".config", "BraveSoftware", "Brave-Browser"),
        os.path.join(home, ".var", "app", "com.brave.Browser", "config", "BraveSoftware", "Brave-Browser"),
    ]),
    ("chrome", "cookies", [
        os.path.join(home, ".config", "google-chrome"),
        os.path.join(home, ".var", "app", "com.google.Chrome", "config", "google-chrome"),
    ]),
    ("chromium", "cookies", [
        os.path.join(home, ".config", "chromium"),
        os.path.join(home, "snap", "chromium", "current", ".config", "chromium"),
        os.path.join(home, ".var", "app", "org.chromium.Chromium", "config", "chromium"),
    ]),
    ("vivaldi", "cookies", [
        os.path.join(home, ".config", "vivaldi"),
        os.path.join(home, ".var", "app", "com.vivaldi.Vivaldi", "config", "vivaldi"),
    ]),
    ("opera", "cookies", [
        os.path.join(home, ".config", "opera"),
        os.path.join(home, "snap", "opera", "current", ".config", "opera"),
        os.path.join(home, ".var", "app", "com.opera.Opera", "config", "opera"),
    ]),
]

best = None  # (mtime, -order_idx, browser, profile_dir)
order_idx = 0
for browser, target_name, roots in browsers:
    for root in roots:
        if not os.path.isdir(root):
            continue
        base_depth = root.rstrip(os.sep).count(os.sep)
        for cur_dir, dirs, files in os.walk(root):
            depth = cur_dir.rstrip(os.sep).count(os.sep) - base_depth
            if depth >= 2:
                dirs[:] = []
            elif depth == 1:
                if target_name == "cookies":
                    dirs[:] = [d for d in dirs if d == "Network"]
                else:
                    dirs[:] = []
            for fn in files:
                if fn.lower() != target_name:
                    continue
                fpath = os.path.join(cur_dir, fn)
                if not os.path.isfile(fpath):
                    continue
                try:
                    mtime = os.stat(fpath).st_mtime
                except OSError:
                    continue
                prof = cur_dir
                if target_name == "cookies" and os.path.basename(prof) == "Network":
                    prof = os.path.dirname(prof)
                cand = (mtime, -order_idx, browser, prof)
                if best is None or cand > best:
                    best = cand
    order_idx += 1

if best is not None:
    print(f"{best[2]}:{best[3]}")
PYEOF
)
    [[ -n "$spec" ]] || return 1
    printf '%s' "$spec"
}

# Parses yt-dlp output once and prints 11 tab-separated summary fields:
#   newly_completed \t archive_skips \t error_count \t unavailable_errors \t
#   other_errors \t zero_items \t interrupted \t non_retryable \t auth_failure \t bot_check \t title
inspect_ytdlp_output() {
    local out_file="$1" fallback_url="$2" audio_only_flag="${3:-0}"
    python3 - "$out_file" "$fallback_url" "$audio_only_flag" <<'PYEOF'
import os, re, sys

out_file, fallback_url, audio_flag = sys.argv[1:4]
audio_only = (audio_flag == "1")
ANSI_RE = re.compile(r"\x1b\[[0-9;?]*[ -/]*[@-~]")

try:
    with open(out_file, "r", encoding="utf-8", errors="replace") as f:
        raw = f.read()
except OSError:
    print(f"0\t0\t0\t0\t0\t0\t0\t0\t0\t0\t{fallback_url}")
    sys.exit(0)

raw = ANSI_RE.sub("", raw)
lines = [ln.strip() for ln in raw.replace("\r", "\n").splitlines() if ln.strip()]
text = "\n".join(lines)

FMT_ID_RE = re.compile(r"\.f(?:[0-9]+(?:-[0-9A-Za-z_-]+)?|(?:hls|dash)[_-][0-9A-Za-z_-]+)$")
FMT_DEST_RE = re.compile(r"\.f(?:[0-9]+(?:-[0-9A-Za-z_-]+)?|(?:hls|dash)[_-][0-9A-Za-z_-]+)\.[^.]+$")

def clean_title(path_str):
    base = os.path.basename(path_str.strip().strip('"'))
    stem, _ = os.path.splitext(base)
    stem = FMT_ID_RE.sub("", stem)
    return stem or fallback_url

BOT_CHECK_RE = re.compile(r"sign in to confirm|confirm you.?re not a bot", re.I)
UNAVAIL_ITEM_RE = re.compile(
    r"video unavailable|this video has been removed|has been removed|does not exist|"
    r"private video|members-only|join this channel|not available in your country|"
    r"copyright|blocked.*content|premiere|live event will begin",
    re.I,
)

playlist_title = None
single_title = None
newly_completed = set()
archive_skips = 0
error_lines = []
unavailable_errors = 0
other_errors = 0
bot_check = 0
pending_single = None

for ln in lines:
    if ln.startswith("ERROR:"):
        pending_single = None
        error_lines.append(ln)
        if BOT_CHECK_RE.search(ln):
            bot_check = 1
            other_errors += 1
        elif UNAVAIL_ITEM_RE.search(ln):
            unavailable_errors += 1
        else:
            other_errors += 1
        continue

    m = re.search(r"\[download\]\s+Downloading playlist:\s+(.+)$", ln)
    if m:
        playlist_title = m.group(1).strip()
        continue

    if "has already been recorded in the archive" in ln:
        archive_skips += 1
        continue

    m = re.search(r'\[Merger\]\s+Merging formats into\s+"(.+)"', ln)
    if m:
        pending_single = None
        t = clean_title(m.group(1))
        newly_completed.add(t)
        single_title = t
        continue

    m = re.search(r"\[ExtractAudio\]\s+Destination:\s+(.+)$", ln)
    if m:
        pending_single = None
        t = clean_title(m.group(1))
        newly_completed.add(t)
        single_title = t
        continue

    m = re.search(r"\[ExtractAudio\]\s+Not converting audio\s+(.+?);", ln)
    if m:
        pending_single = None
        t = clean_title(m.group(1))
        newly_completed.add(t)
        single_title = t
        continue

    m = re.search(r"\[download\]\s+(.+?)\s+has already been downloaded$", ln)
    if m:
        pending_single = None
        t = clean_title(m.group(1))
        newly_completed.add(t)
        single_title = t
        continue

    m = re.search(r"\[download\]\s+Destination:\s+(.+)$", ln)
    if m:
        dest = m.group(1).strip()
        if not single_title:
            single_title = clean_title(dest)
        if not audio_only and not FMT_DEST_RE.search(dest):
            pending_single = dest
        else:
            pending_single = None
        continue

    if pending_single and re.match(r"^\[download\]\s+100(?:\.0)?%\s+of\b", ln):
        newly_completed.add(clean_title(pending_single))
        pending_single = None

error_count = len(error_lines)
error_text = "\n".join(error_lines) if error_lines else text
zero_items = 1 if "Downloading 0 items" in text else 0
interrupted = 1 if any(
    re.search(r"^(?:ERROR:\s*)?interrupted by user\b", ln, re.I) for ln in lines
) else 0
non_retryable = 1 if re.search(
    r"unsupported url|incomplete .*id|looks truncated|no video formats found|"
    r"video unavailable|this video has been removed|does not exist",
    error_text, re.I
) else 0
auth_failure = 1 if re.search(
    r"sign in to confirm|confirm you.?re not a bot|requires authentication|private video|age[- ]restricted|"
    r"http error 401|http error 403|login required",
    error_text, re.I
) else 0

title = f"Playlist: {playlist_title}" if playlist_title else (single_title or fallback_url)
title = title.replace("\t", " ").replace("\n", " ")

print(
    f"{len(newly_completed)}\t{archive_skips}\t{error_count}\t{unavailable_errors}\t"
    f"{other_errors}\t{zero_items}\t{interrupted}\t{non_retryable}\t{auth_failure}\t{bot_check}\t{title}"
)
PYEOF
}

log_ytdlp_errors() {
    local out_file="$1"
    [[ -f "$out_file" ]] || return 0
    local line
    while IFS= read -r line; do
        [[ -n "$line" ]] && log ERROR "yt-dlp: $line"
    done < <(python3 - "$out_file" <<'PYEOF'
import re, sys
ANSI_RE = re.compile(r"\x1b\[[0-9;?]*[ -/]*[@-~]")
with open(sys.argv[1], "r", encoding="utf-8", errors="replace") as f:
    raw = ANSI_RE.sub("", f.read())
lines = [ln.strip() for ln in raw.replace("\r", "\n").splitlines() if ln.strip()]
errs = [ln for ln in lines if ln.startswith("ERROR:")]
if not errs:
    errs = [ln for ln in lines if "No supported JavaScript runtime" not in ln][-10:]
for ln in errs[:50]:
    print(ln)
PYEOF
)
}

playlist_archive_path() {
    local url="$1" profile="$2" dir="$3" hash
    hash=$(python3 - "$url" "$profile" "$dir" <<'PYEOF'
import hashlib, os, sys
from urllib.parse import parse_qs, parse_qsl, urlencode, urlparse, urlunparse

url, profile, dir_ = sys.argv[1:4]
norm_dir = os.path.realpath(dir_)

parsed = urlparse(url)
host = (parsed.hostname or "").lower()
for prefix in ("www.", "m."):
    if host.startswith(prefix):
        host = host[len(prefix):]

qs = parse_qs(parsed.query)
if host in ("youtube.com", "music.youtube.com", "youtu.be") and qs.get("list") and qs["list"][0]:
    norm_url = f"youtube:list:{qs['list'][0]}"
else:
    drop = {"si", "feature", "fbclid", "index", "t"}
    pairs = [
        (k, v)
        for k, v in parse_qsl(parsed.query, keep_blank_values=True)
        if k.lower() not in drop and not k.lower().startswith("utm_")
    ]
    pairs.sort()
    netloc = host
    if parsed.port:
        netloc = f"{host}:{parsed.port}"
    norm_url = urlunparse((
        parsed.scheme.lower(),
        netloc,
        parsed.path.rstrip("/"),
        "",
        urlencode(pairs),
        "",
    ))

key = "\n".join((norm_url, profile, norm_dir)).encode("utf-8")
print(hashlib.sha256(key).hexdigest()[:16])
PYEOF
)
    printf '%s/playlist_%s.txt' "$ARCHIVE_DIR" "$hash"
}

# =============================================================================
# Download runner
# =============================================================================

start_download() {
    local url="$1" profile="$2" dir="$3" saved_playlist_mode="${4:-}"

    if ! is_valid_profile "$profile"; then
        log ERROR "Unknown profile: $profile"
        printf '%s\n' "${R}[ERROR] Unknown profile: $profile${N}" >&2
        return 1
    fi

    local ytdlp ffmpeg ffmpeg_dir
    ytdlp=$(find_binary yt-dlp || true)
    ffmpeg=$(find_binary ffmpeg || true)
    if [[ -z "$ytdlp" || -z "$ffmpeg" ]]; then
        log ERROR "Missing dependency (yt-dlp='${ytdlp:-missing}', ffmpeg='${ffmpeg:-missing}')."
        printf '%s\n' "${R}[ERROR] Required binaries (yt-dlp/ffmpeg) not found.${N}" >&2
        return 1
    fi
    ffmpeg_dir=$(dirname "$ffmpeg")

    local fmt container="" audio_only=false audio_fmt="" audio_q=""
    case "$profile" in
        ultra)      fmt="bestvideo[height<=2160]+bestaudio/best"; container="mkv" ;;
        high)       fmt="bestvideo[height<=1080]+bestaudio/best"; container="mp4" ;;
        mobile)     fmt="bestvideo[height<=720]+bestaudio/best";  container="mp4" ;;
        audio-flac) fmt="bestaudio";                     audio_only=true; audio_fmt="flac"; audio_q="0"    ;;
        audio-opus) fmt="bestaudio[ext=webm]/bestaudio"; audio_only=true; audio_fmt="opus"; audio_q="0"    ;;
        audio-mp3)  fmt="bestaudio";                     audio_only=true; audio_fmt="mp3";  audio_q="320K" ;;
    esac

    # Determine playlist mode. Pure /playlist?list= URLs cannot be downloaded as a single video.
    local playlist_flag="--no-playlist"
    if [[ "$saved_playlist_mode" == "yes" ]]; then
        playlist_flag="--yes-playlist"
    elif [[ "$saved_playlist_mode" == "no" ]]; then
        playlist_flag="--no-playlist"
    elif is_pure_playlist_url "$url"; then
        playlist_flag="--yes-playlist"
        log INFO "Pure playlist URL detected; downloading playlist."
        if ! $HEADLESS_MODE; then
            printf '\n  %s\n' "${C}Playlist URL detected - downloading playlist.${N}"
        fi
    elif [[ "$url" =~ [\?\&]list= ]]; then
        if $HEADLESS_MODE; then
            if [[ "${MR_ROBOTO_PLAYLIST:-}" == "yes" ]]; then
                playlist_flag="--yes-playlist"
                log INFO "Headless mode: full playlist enabled via MR_ROBOTO_PLAYLIST=yes."
            else
                log INFO "Headless mode: playlist param detected, defaulting to single video."
            fi
        else
            printf '\n  %s\n' "${Y}Playlist parameter detected in URL.${N}"
            printf '  [1] Single video (default)\n'
            printf '  [2] Full playlist\n\n'
            local pl_choice
            read -r -p "  Choice [1]: " pl_choice || pl_choice="1"
            if [[ "$pl_choice" == "2" ]]; then
                playlist_flag="--yes-playlist"
                log INFO "Playlist mode enabled."
            else
                log INFO "Single video mode selected."
            fi
        fi
    fi

    local is_playlist=false pl_state="no"
    if [[ "$playlist_flag" == "--yes-playlist" ]]; then
        is_playlist=true
        pl_state="yes"
    fi

    log INFO "Download started - URL: $url  Profile: $profile  Playlist: $pl_state"
    save_state "$url" "$profile" "$dir" "$pl_state"

    local -a core=(
        --format "$fmt"
        --ffmpeg-location "$ffmpeg_dir"
        --continue
        "$playlist_flag"
        --embed-thumbnail
        --embed-metadata
        --output "$dir/%(title)s.%(ext)s"
    )

    if [[ -n "$JS_RUNTIME_SPEC" ]]; then
        core+=(--js-runtimes "$JS_RUNTIME_SPEC")
    fi

    if $is_playlist; then
        local archive_file
        archive_file=$(playlist_archive_path "$url" "$profile" "$dir")
        core+=(--download-archive "$archive_file")
        log INFO "Playlist archive: $archive_file"
    fi

    local audio_only_flag=0
    if $audio_only; then
        audio_only_flag=1
        core+=(--extract-audio --audio-format "$audio_fmt" --audio-quality "$audio_q")
        log INFO "Audio-only mode: $audio_fmt @ $audio_q"
    else
        core+=(--merge-output-format "$container")
    fi

    local cookie_browser=""
    local cookie_browser_checked=false

    local attempt=1 max=3 success=false use_cookies=false
    local out_file
    out_file=$(mktemp "${CACHE_DIR}/ytdlp_out.XXXXXX")
    CURRENT_OUT_FILE="$out_file"

    while [[ $attempt -le $max ]] && ! $success; do
        printf '\n  %s\n' "${G}- Downloading (attempt ${attempt}/${max})...${N}"
        printf '    %-12s: %s\n' "Profile" "$profile"
        printf '    %-12s: %s\n\n' "Output" "$dir"

        local -a run_args=("${core[@]}")
        if $use_cookies && [[ -n "$cookie_browser" ]]; then
            run_args+=(--cookies-from-browser "$cookie_browser")
            log INFO "Using browser cookies: $cookie_browser"
        else
            run_args+=(--no-cookies)
        fi
        run_args+=(-- "$url")

        : > "$out_file"
        set +e
        "$ytdlp" "${run_args[@]}" 9>&- 2>&1 | tee "$out_file"
        local exit_code=${PIPESTATUS[0]}
        set -e

        local newly_completed archive_skips error_count unavailable_errors other_errors
        local zero_items interrupted non_retryable auth_failure bot_check title
        IFS=$'\t' read -r newly_completed archive_skips error_count unavailable_errors other_errors \
            zero_items interrupted non_retryable auth_failure bot_check title \
            < <(inspect_ytdlp_output "$out_file" "$url" "$audio_only_flag")
        local total_completed=$((newly_completed + archive_skips))

        if [[ $exit_code -eq 0 ]]; then
            if [[ "$zero_items" -eq 1 && "$total_completed" -eq 0 ]]; then
                log_ytdlp_errors "$out_file"
                log WARN "yt-dlp exited 0 with 0 items downloaded."
                printf '\n  %s\n' "${R}Download failed - no media found at that URL.${N}"
                printf '  %s\n'   "${D}Check that the URL is valid and not backslash-escaped.${N}"
                clear_state
                rm -f "$out_file"; CURRENT_OUT_FILE=""
                return 1
            fi
            log INFO "Download completed: $title"
            printf '\n  %s\n' "${G}Download complete!${N}"
            save_history "$title" "$url" "$profile" "$dir" "completed"
            clear_state
            success=true
        elif [[ $exit_code -eq 130 || "$interrupted" -eq 1 ]]; then
            printf '\n  %s\n' "${Y}Download interrupted by user.${N}"
            printf '  %s\n'   "${D}State preserved - run again to resume.${N}"
            log WARN "Download interrupted by user; state preserved."
            rm -f "$out_file"; CURRENT_OUT_FILE=""
            return 130
        elif $is_playlist && [[ "$total_completed" -gt 0 && "$other_errors" -eq 0 && "$bot_check" -eq 0 && "$unavailable_errors" -gt 0 ]]; then
            log_ytdlp_errors "$out_file"
            log WARN "Playlist finished with unavailable items (${newly_completed} downloaded, ${archive_skips} archived, ${unavailable_errors} unavailable)."
            local summary="${newly_completed} downloaded"
            if [[ "$archive_skips" -gt 0 ]]; then
                summary+=", ${archive_skips} archived"
            fi
            summary+=", ${unavailable_errors} unavailable/skipped"
            printf '\n  %s\n' "${Y}Playlist finished: ${summary}.${N}"
            printf '  %s\n'   "${D}Check logs/ for details on skipped items.${N}"
            save_history "$title" "$url" "$profile" "$dir" "partial"
            clear_state
            success=true
        elif [[ "$non_retryable" -eq 1 && "$auth_failure" -eq 0 && "$total_completed" -eq 0 ]]; then
            log_ytdlp_errors "$out_file"
            log ERROR "Non-retryable failure for $url"
            printf '\n  %s\n' "${R}Download failed - URL is invalid, unsupported, or unavailable.${N}"
            printf '  %s\n'   "${D}Check logs/ for details.${N}"
            clear_state
            rm -f "$out_file"; CURRENT_OUT_FILE=""
            return 1
        else
            log WARN "yt-dlp exited with code $exit_code (attempt ${attempt}/${max})."
            log_ytdlp_errors "$out_file"

            if [[ "$auth_failure" -eq 1 ]]; then
                if ! $cookie_browser_checked; then
                    cookie_browser=$(get_cookie_browser) || true
                    cookie_browser_checked=true
                fi
                if $use_cookies; then
                    printf '\n  %s\n' "${R}Download failed even with browser cookies.${N}"
                    printf '  %s\n'   "${D}Make sure you are signed in to the site in $cookie_browser.${N}"
                    log ERROR "Auth failure persisted with cookies ($cookie_browser)."
                    clear_state
                    rm -f "$out_file"; CURRENT_OUT_FILE=""
                    return 1
                elif [[ -z "$cookie_browser" ]]; then
                    printf '\n  %s\n' "${R}Download failed (sign-in required). No supported browser found for cookies.${N}"
                    printf '  %s\n'   "${Y}Install Firefox or Brave/Chrome and sign in to enable cookie fallback.${N}"
                    log ERROR "Auth failure; no browser available for cookie fallback."
                    clear_state
                    rm -f "$out_file"; CURRENT_OUT_FILE=""
                    return 1
                elif $HEADLESS_MODE; then
                    if [[ "${MR_ROBOTO_COOKIES:-}" == "yes" ]]; then
                        use_cookies=true
                        [[ $attempt -eq $max ]] && max=$((max + 1))
                        log INFO "Headless cookie fallback enabled (MR_ROBOTO_COOKIES=yes): $cookie_browser"
                    else
                        printf '\n  %s\n' "${R}Sign-in required. Headless mode skips cookie retry unless MR_ROBOTO_COOKIES=yes.${N}"
                        log ERROR "Auth failure in headless mode; cookie fallback disabled."
                        clear_state
                        rm -f "$out_file"; CURRENT_OUT_FILE=""
                        return 1
                    fi
                else
                    printf '\n  %s\n' "${Y}Download failed. Sign-in required.${N}"
                    local try_auth
                    read -r -p "  Retry with $cookie_browser cookies? [Y/N]: " try_auth || try_auth="N"
                    if [[ "$try_auth" =~ ^[Yy] ]]; then
                        use_cookies=true
                        [[ $attempt -eq $max ]] && max=$((max + 1))
                        log INFO "Cookie fallback enabled: $cookie_browser"
                    else
                        printf '  %s\n' "${R}Download failed. Check logs/ for details.${N}"
                        clear_state
                        rm -f "$out_file"; CURRENT_OUT_FILE=""
                        return 1
                    fi
                fi
            elif [[ $attempt -lt $max ]]; then
                local retry_delay="${MR_ROBOTO_RETRY_DELAY:-5}"
                [[ "$retry_delay" =~ ^[0-9]+$ ]] || retry_delay=5
                printf '\n  %s\n' "${Y}Retrying in ${retry_delay} seconds...${N}"
                if (( retry_delay > 0 )); then
                    sleep "$retry_delay"
                fi
            else
                printf '\n  %s\n' "${R}Download failed after $max attempts.${N}"
                printf '  %s\n'   "${D}State preserved - run again to resume. Check logs/ for details.${N}"
                log ERROR "Download failed after $max attempts; state preserved for resume."
                rm -f "$out_file"; CURRENT_OUT_FILE=""
                return 1
            fi
        fi

        attempt=$((attempt + 1))
    done

    rm -f "$out_file"
    CURRENT_OUT_FILE=""
    if $success; then
        return 0
    fi
    log ERROR "Download ended without success for: $url"
    return 1
}

# =============================================================================
# Interactive mode and entry point
# =============================================================================

start_interactive() {
    check_resume

    while true; do
        show_menu
        local choice
        read -r -p "  Choice: " choice || break

        local profile=""
        case "${choice^^}" in
            1|U) profile="ultra"      ;;
            2|H) profile="high"       ;;
            3|M) profile="mobile"     ;;
            4|F) profile="audio-flac" ;;
            5|O) profile="audio-opus" ;;
            6|P) profile="audio-mp3"  ;;
            7)   show_history; continue ;;
            Q)   printf '  %s\n\n' "${C}Goodbye.${N}"; return 0 ;;
            *)   printf '  %s\n' "${R}Invalid choice - try again.${N}"; continue ;;
        esac

        printf '\n'
        local raw_url
        read -r -p "  Enter media URL: " raw_url || break
        local url="$raw_url"
        url="${url#"${url%%[![:space:]]*}"}"
        url="${url%"${url##*[![:space:]]}"}"

        if ! validate_url "$url"; then
            printf '  %s\n' "${R}Invalid URL. Must start with http:// or https://${N}"
            continue
        fi

        select_download_location "$profile"
        start_download "$url" "$profile" "$DOWNLOAD_DIR" || true

        printf '\n'
        local again
        read -r -p "  Download another? [Y/N]: " again || break
        [[ "${again^^}" == "Y" ]] || { printf '  %s\n\n' "${C}Goodbye.${N}"; break; }
    done
}

main() {
    if [[ $# -gt 0 ]]; then
        HEADLESS_MODE=true
        local url="$1" profile="${2:-high}" custom_dir="${3:-}"
        if ! validate_url "$url"; then
            printf '%s\n' "${R}[ERROR] Invalid URL: $url${N}" >&2
            exit 1
        fi
        if ! is_valid_profile "$profile"; then
            printf '%s\n' "${R}[ERROR] Unknown profile: $profile (valid: ultra, high, mobile, audio-flac, audio-opus, audio-mp3)${N}" >&2
            exit 1
        fi
        init_env
        check_deps
        show_banner
        select_download_location "$profile" "$custom_dir"
        local rc=0
        start_download "$url" "$profile" "$DOWNLOAD_DIR" || rc=$?
        log INFO "Session ended."
        exit "$rc"
    fi

    init_env
    check_deps
    show_banner
    start_interactive
    log INFO "Session ended."
}

main "$@"
