#!/usr/bin/env bash
# Mr. Roboto - Linux media downloader (bash)
# Requires: bash, python3, curl or wget, tar.
set -euo pipefail

VERSION="2.1.0-beta.1"
SCRIPT_DIR="${MR_ROBOTO_HOME:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"

IS_TERMUX=false
if [[ -n "${TERMUX_VERSION:-}" || "${PREFIX:-}" == */com.termux/* ]]; then
    IS_TERMUX=true
fi

case "$(uname -m)" in
    x86_64)        ARCH="x64";   YTDLP_SUFFIX="linux";         FFMPEG_SUFFIX="linux64";   DENO_SUFFIX="x86_64-unknown-linux-gnu"  ;;
    aarch64|arm64) ARCH="arm64"; YTDLP_SUFFIX="linux_aarch64"; FFMPEG_SUFFIX="linuxarm64"; DENO_SUFFIX="aarch64-unknown-linux-gnu" ;;
    armv7l|arm*)
        if $IS_TERMUX; then
            ARCH="arm"; YTDLP_SUFFIX=""; FFMPEG_SUFFIX=""; DENO_SUFFIX=""
        else
            printf '%s\n' "[ERROR] Unsupported CPU architecture: $(uname -m) (supported: x86_64, aarch64)." >&2
            exit 1
        fi
        ;;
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
DENO_URL="https://github.com/denoland/deno/releases/latest/download/deno-${DENO_SUFFIX}.zip"

if [[ -t 1 ]]; then
    R=$'\033[0;31m' G=$'\033[0;32m' Y=$'\033[1;33m'
    C=$'\033[0;36m' D=$'\033[2;37m' N=$'\033[0m'
else
    R='' G='' Y='' C='' D='' N=''
fi

LOG_FILE=""
DOWNLOAD_DIR=""
LAST_DOWNLOADED_FILE=""
HEADLESS_MODE=false
OPEN_AFTER_DOWNLOAD=false
UPDATE_TOOLS=false
IN_DOWNLOAD=false
CURRENT_OUT_FILE=""
CURRENT_PIPE_DIR=""
CURRENT_TMP_FILE=""
CURRENT_BIN_TMP=""
CURRENT_TMP_DIR=""
FALLBACK_LOCK_DIR=""
JS_RUNTIME_SPEC=""
YTDLP_PID=""
TEE_PID=""
YTDLP_IN_OWN_PGID=false

_child_alive() {
    local ypid="$1" pgid_mode="$2"
    if $pgid_mode; then
        kill -0 -- "-$ypid" 2>/dev/null || kill -0 "$ypid" 2>/dev/null
    else
        kill -0 "$ypid" 2>/dev/null
    fi
}

terminate_active_children() {
    local ypid="$YTDLP_PID" tpid="$TEE_PID" pgid_mode="$YTDLP_IN_OWN_PGID"
    YTDLP_PID=""
    TEE_PID=""
    YTDLP_IN_OWN_PGID=false

    if [[ -n "$ypid" ]]; then
        if $pgid_mode; then
            kill -TERM -- "-$ypid" 2>/dev/null || true
        fi
        kill -TERM "$ypid" 2>/dev/null || true

        local i=0
        while (( i < 10 )); do
            if ! _child_alive "$ypid" "$pgid_mode"; then
                break
            fi
            sleep 0.1 2>/dev/null || sleep 1
            i=$((i + 1))
        done

        if _child_alive "$ypid" "$pgid_mode"; then
            if $pgid_mode; then
                kill -KILL -- "-$ypid" 2>/dev/null || true
            fi
            kill -KILL "$ypid" 2>/dev/null || true
        fi
        wait "$ypid" 2>/dev/null || true
    fi

    if [[ -n "$tpid" ]]; then
        local j=0
        while (( j < 6 )) && kill -0 "$tpid" 2>/dev/null; do
            sleep 0.05 2>/dev/null || break
            j=$((j + 1))
        done
        if kill -0 "$tpid" 2>/dev/null; then
            kill -TERM "$tpid" 2>/dev/null || true
        fi
        wait "$tpid" 2>/dev/null || true
    fi
}

cleanup() {
    terminate_active_children
    if [[ -n "$CURRENT_OUT_FILE" && -f "$CURRENT_OUT_FILE" ]]; then
        rm -f "$CURRENT_OUT_FILE"
    fi
    if [[ -n "$CURRENT_PIPE_DIR" && -d "$CURRENT_PIPE_DIR" ]]; then
        rm -rf "$CURRENT_PIPE_DIR"
    fi
    if [[ -n "$CURRENT_TMP_FILE" && -f "$CURRENT_TMP_FILE" ]]; then
        rm -f "$CURRENT_TMP_FILE"
    fi
    if [[ -n "$CURRENT_BIN_TMP" && -f "$CURRENT_BIN_TMP" ]]; then
        rm -f "$CURRENT_BIN_TMP"
    fi
    if [[ -n "$CURRENT_TMP_DIR" && -d "$CURRENT_TMP_DIR" ]]; then
        rm -rf "$CURRENT_TMP_DIR"
    fi
    if [[ -n "$FALLBACK_LOCK_DIR" && -d "$FALLBACK_LOCK_DIR" ]]; then
        rm -rf "$FALLBACK_LOCK_DIR"
    fi
}

on_sigint() {
    trap '' INT
    terminate_active_children
    printf '\n\n  %s\n' "${Y}[!] Interrupted (Ctrl+C).${N}"
    if $IN_DOWNLOAD; then
        log_ytdlp_errors "$CURRENT_OUT_FILE" WARN
        printf '  %s\n\n' "${D}In-progress download state preserved. Run again to resume.${N}"
        log WARN "Interrupted via SIGINT; state preserved."
    else
        printf '\n'
        log INFO "Interrupted via SIGINT."
    fi
    exit 130
}

on_sigterm() {
    trap '' TERM
    terminate_active_children
    if $IN_DOWNLOAD; then
        log_ytdlp_errors "$CURRENT_OUT_FILE" WARN
        log WARN "Interrupted via SIGTERM; state preserved."
    else
        log INFO "Interrupted via SIGTERM."
    fi
    exit 143
}

on_sighup() {
    trap '' HUP
    terminate_active_children
    if $IN_DOWNLOAD; then
        log_ytdlp_errors "$CURRENT_OUT_FILE" WARN
        log WARN "Interrupted via SIGHUP; state preserved."
    else
        log INFO "Interrupted via SIGHUP."
    fi
    exit 129
}

trap cleanup EXIT
trap on_sigint INT
trap on_sigterm TERM
trap on_sighup HUP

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

release_lock() {
    if command -v flock &>/dev/null; then
        exec 9>&- 2>/dev/null || true
    fi
    if [[ -n "$FALLBACK_LOCK_DIR" && -d "$FALLBACK_LOCK_DIR" ]]; then
        rm -rf "$FALLBACK_LOCK_DIR"
        FALLBACK_LOCK_DIR=""
    fi
}

init_env() {
    local d
    for d in "$BIN_DIR" "$LOG_DIR" "$STATE_DIR" "$ARCHIVE_DIR" "$CACHE_DIR" "$SCRIPT_DIR/downloads"; do
        mkdir -p "$d"
    done
    acquire_lock
    find "$CACHE_DIR" -maxdepth 1 \( -name 'ytdlp_out.*' -o -name 'yt-dlp.tmp.*' -o -name 'deno.zip.*' -o -name 'ffmpeg.tar.xz.*' -o -name 'pip_constraints.*' \) -mmin +60 -delete 2>/dev/null || true
    find "$CACHE_DIR" -maxdepth 1 \( -name 'ytdlp_pipe.*' -o -name 'ffmpeg_extract.*' \) -mmin +60 -exec rm -rf {} + 2>/dev/null || true
    init_logging
    if $IS_TERMUX; then
        log INFO "Environment ready. Arch: $ARCH (Termux)"
    else
        log INFO "Environment ready. Arch: $ARCH"
    fi
}

# =============================================================================
# Dependencies
# =============================================================================

_resolve_termux_venv() {
    if [[ -n "${MR_ROBOTO_VENV:-}" ]]; then
        printf '%s' "$MR_ROBOTO_VENV"
        return 0
    fi
    local cand
    for cand in "$HOME/.venvs/roboto" "$SCRIPT_DIR/.venv"; do
        if [[ -x "$cand/bin/yt-dlp" ]]; then
            printf '%s' "$cand"
            return 0
        fi
    done
    for cand in "$HOME/.venvs/roboto" "$SCRIPT_DIR/.venv"; do
        if [[ -x "$cand/bin/python" || -x "$cand/bin/python3" || -x "$cand/bin/pip" ]]; then
            printf '%s' "$cand"
            return 0
        fi
    done
    printf '%s' "$HOME/.venvs/roboto"
}

find_binary() {
    if $IS_TERMUX; then
        local venv_dir
        venv_dir=$(_resolve_termux_venv)
        if [[ -x "$venv_dir/bin/$1" ]]; then
            printf '%s' "$venv_dir/bin/$1"
            return 0
        fi
        if command -v "$1" &>/dev/null; then
            command -v "$1"
            return 0
        fi
        return 1
    fi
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
        curl -fsSL --progress-bar "$url" -o "$dest" 9>&-
    elif command -v wget &>/dev/null; then
        wget -q --show-progress "$url" -O "$dest" 9>&-
    else
        printf '%s\n' "${R}[ERROR] Neither curl nor wget found.${N}" >&2
        return 1
    fi
}

install_ytdlp() {
    if $IS_TERMUX; then
        log ERROR "Refusing to download Linux yt-dlp binary on Termux."
        printf '%s\n' "${R}[ERROR] Bundled Linux yt-dlp binaries are incompatible with Termux. Use a dedicated Python venv (yt-dlp[default]).${N}" >&2
        return 1
    fi
    printf '  %s\n' "${Y}Downloading yt-dlp...${N}"
    log INFO "Downloading yt-dlp: $YTDLP_URL"
    local tmp="$CACHE_DIR/yt-dlp.tmp.$$"
    CURRENT_TMP_FILE="$tmp"
    if ! _download_file "$YTDLP_URL" "$tmp"; then
        log ERROR "Failed to download yt-dlp from $YTDLP_URL"
        rm -f "$tmp"
        CURRENT_TMP_FILE=""
        return 1
    fi
    if ! chmod +x "$tmp" || ! mv -f "$tmp" "$BIN_DIR/yt-dlp"; then
        log ERROR "Failed to replace yt-dlp binary at $BIN_DIR/yt-dlp"
        rm -f "$tmp"
        CURRENT_TMP_FILE=""
        return 1
    fi
    CURRENT_TMP_FILE=""
    log INFO "yt-dlp installed: $BIN_DIR/yt-dlp"
    printf '  %s\n' "${G}[OK] yt-dlp installed${N}"
    return 0
}

install_ffmpeg() {
    if $IS_TERMUX; then
        log ERROR "Refusing to download Linux FFmpeg binary on Termux."
        printf '%s\n' "${R}[ERROR] Bundled Linux FFmpeg binaries are incompatible with Termux. Install via: pkg install ffmpeg${N}" >&2
        return 1
    fi
    printf '  %s\n' "${Y}Downloading FFmpeg (large file, please wait)...${N}"
    log INFO "Downloading FFmpeg: $FFMPEG_URL"
    local archive="$CACHE_DIR/ffmpeg.tar.xz.$$"
    local extract="$CACHE_DIR/ffmpeg_extract.$$"
    CURRENT_TMP_FILE="$archive"
    CURRENT_TMP_DIR="$extract"

    if ! _download_file "$FFMPEG_URL" "$archive"; then
        log ERROR "Failed to download FFmpeg from $FFMPEG_URL"
        rm -f "$archive"; CURRENT_TMP_FILE=""
        rm -rf "$extract"; CURRENT_TMP_DIR=""
        return 1
    fi

    printf '  %s\n' "${Y}Extracting FFmpeg...${N}"
    rm -rf "$extract"
    mkdir -p "$extract"
    if ! tar -xJf "$archive" -C "$extract"; then
        log ERROR "Failed to extract FFmpeg archive."
        rm -f "$archive"; CURRENT_TMP_FILE=""
        rm -rf "$extract"; CURRENT_TMP_DIR=""
        return 1
    fi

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
            CURRENT_BIN_TMP="$BIN_DIR/$b.tmp.$$"
            if ! cp "$bin_dir/$b" "$CURRENT_BIN_TMP" || ! chmod +x "$CURRENT_BIN_TMP" || ! mv -f "$CURRENT_BIN_TMP" "$BIN_DIR/$b"; then
                log ERROR "Failed to replace $b binary at $BIN_DIR/$b"
                rm -f "$CURRENT_BIN_TMP" "$archive"
                rm -rf "$extract"
                CURRENT_BIN_TMP=""
                CURRENT_TMP_FILE=""
                CURRENT_TMP_DIR=""
                return 1
            fi
            CURRENT_BIN_TMP=""
            log INFO "$b installed: $BIN_DIR/$b"
        fi
    done

    rm -f "$archive"; CURRENT_TMP_FILE=""
    rm -rf "$extract"; CURRENT_TMP_DIR=""
    printf '  %s\n' "${G}[OK] FFmpeg installed${N}"
}

install_deno() {
    if $IS_TERMUX; then
        log WARN "Skipping Linux Deno binary download on Termux."
        return 1
    fi
    printf '  %s\n' "${Y}Downloading Deno JS runtime...${N}"
    log INFO "Downloading Deno: $DENO_URL"
    local archive="$CACHE_DIR/deno.zip.$$"
    local tmp_bin="$BIN_DIR/deno.tmp.$$"
    CURRENT_TMP_FILE="$archive"
    CURRENT_BIN_TMP="$tmp_bin"

    if ! _download_file "$DENO_URL" "$archive"; then
        log WARN "Failed to download Deno archive from $DENO_URL"
        rm -f "$archive" "$tmp_bin"
        CURRENT_TMP_FILE=""
        CURRENT_BIN_TMP=""
        return 1
    fi

    if ! python3 - "$archive" "$tmp_bin" <<'PYEOF' 2>/dev/null; then
import shutil, sys, zipfile

archive, out_path = sys.argv[1:3]
with zipfile.ZipFile(archive, "r") as zf:
    member = next((n for n in zf.namelist() if n == "deno" or n.endswith("/deno")), None)
    if not member:
        raise RuntimeError("deno binary not found in archive")
    with zf.open(member) as src, open(out_path, "wb") as dst:
        shutil.copyfileobj(src, dst, length=1024 * 1024)
PYEOF
        log WARN "Failed to extract Deno binary from downloaded archive."
        rm -f "$archive" "$tmp_bin"
        CURRENT_TMP_FILE=""
        CURRENT_BIN_TMP=""
        return 1
    fi

    if ! chmod +x "$tmp_bin" || ! mv -f "$tmp_bin" "$BIN_DIR/deno"; then
        log WARN "Failed to replace Deno binary at $BIN_DIR/deno"
        rm -f "$archive" "$tmp_bin"
        CURRENT_TMP_FILE=""
        CURRENT_BIN_TMP=""
        return 1
    fi
    rm -f "$archive"
    CURRENT_TMP_FILE=""
    CURRENT_BIN_TMP=""
    log INFO "Deno installed: $BIN_DIR/deno"
    printf '  %s\n' "${G}[OK] Deno installed${N}"
    return 0
}

_latest_deno_version() {
    local eff=""
    if command -v curl &>/dev/null; then
        eff=$(curl -fsSLI -o /dev/null -w '%{url_effective}' "https://github.com/denoland/deno/releases/latest" 9>&- 2>/dev/null || true)
    elif command -v wget &>/dev/null; then
        eff=$(wget --spider -S --max-redirect=5 "https://github.com/denoland/deno/releases/latest" 9>&- 2>&1 \
            | awk '/^[[:space:]]*[Ll]ocation:/{loc=$2} END{gsub(/\r/,"",loc); print loc}' || true)
    fi
    if [[ "$eff" =~ /releases/tag/v?([0-9]+\.[0-9]+\.[0-9]+[^/[:space:]]*) ]]; then
        printf '%s' "${BASH_REMATCH[1]}"
        return 0
    fi
    return 1
}

detect_js_runtime() {
    if [[ -n "${MR_ROBOTO_JS_RUNTIME:-}" ]]; then
        [[ "$MR_ROBOTO_JS_RUNTIME" == "none" ]] && return 1
        printf '%s' "$MR_ROBOTO_JS_RUNTIME"
        return 0
    fi

    local bin=""
    if ! $IS_TERMUX && [[ -x "$BIN_DIR/deno" ]]; then
        printf 'deno:%s' "$BIN_DIR/deno"; return 0
    elif bin=$(command -v deno 2>/dev/null); then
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

_termux_ytdlp_pkg_version() {
    local venv_dir="$1" py_bin="" ver=""
    if [[ -x "$venv_dir/bin/python" ]]; then
        py_bin="$venv_dir/bin/python"
    elif [[ -x "$venv_dir/bin/python3" ]]; then
        py_bin="$venv_dir/bin/python3"
    fi
    if [[ -n "$py_bin" ]]; then
        ver=$("$py_bin" -c 'import importlib.metadata as m; print(m.version("yt-dlp"))' 2>/dev/null || true)
    fi
    if [[ -z "$ver" && -x "$venv_dir/bin/yt-dlp" ]]; then
        ver=$("$venv_dir/bin/yt-dlp" --version 2>/dev/null || true)
        ver=$(python3 - "$ver" <<'PYEOF' 2>/dev/null || printf '%s' "$ver"
import re, sys
raw = sys.argv[1].strip()
m = re.match(r"^(\d+)\.(\d+)\.(\d+)(.*)$", raw)
if m:
    print(f"{int(m.group(1))}.{int(m.group(2))}.{int(m.group(3))}{m.group(4)}")
else:
    print(raw)
PYEOF
)
    fi
    printf '%s' "$ver"
}

_setup_termux_venv() {
    local venv_dir="$1"
    if [[ ! -x "$venv_dir/bin/pip" ]]; then
        printf '  %s\n' "${Y}Creating dedicated Python venv at ${venv_dir}...${N}"
        log INFO "Creating Termux Python venv: $venv_dir"
        if ! python3 -m venv "$venv_dir" 9>&-; then
            log ERROR "Failed to create Termux Python venv at $venv_dir"
            printf '%s\n' "${R}[ERROR] Failed to create Python venv at ${venv_dir}.${N}" >&2
            return 1
        fi
    fi
    printf '  %s\n' "${Y}Installing yt-dlp and yt-dlp-ejs into ${venv_dir}...${N}"
    log INFO "Installing yt-dlp[default] into Termux venv: $venv_dir"
    if ! "$venv_dir/bin/pip" install --upgrade --upgrade-strategy only-if-needed "yt-dlp[default]" 9>&-; then
        log ERROR "pip install yt-dlp[default] failed in $venv_dir"
        printf '%s\n' "${R}[ERROR] Failed to install yt-dlp[default] in ${venv_dir}.${N}" >&2
        return 1
    fi
    if [[ ! -x "$venv_dir/bin/yt-dlp" ]]; then
        log ERROR "yt-dlp binary not found after venv install: $venv_dir/bin/yt-dlp"
        printf '%s\n' "${R}[ERROR] yt-dlp was not found at ${venv_dir}/bin/yt-dlp after installation.${N}" >&2
        return 1
    fi
    local ver
    ver=$("$venv_dir/bin/yt-dlp" --version 2>/dev/null || printf '?')
    log INFO "Termux venv yt-dlp ready: $venv_dir/bin/yt-dlp ($ver)"
    printf '  %s\n' "${G}[OK] yt-dlp (${ver}) ready in ${venv_dir}${N}"
    return 0
}

_install_termux_optional_impersonate() {
    local venv_dir="$1"
    if [[ ! -x "$venv_dir/bin/pip" || ! -x "$venv_dir/bin/yt-dlp" ]]; then
        log WARN "Skipping optional impersonate install: venv yt-dlp/pip missing in $venv_dir"
        printf '  %s\n' "${Y}[WARN] Install yt-dlp in ${venv_dir} before installing optional curl_cffi.${N}"
        return 1
    fi
    local cur_pkg_ver cur_cli_ver constraint_file
    cur_pkg_ver=$(_termux_ytdlp_pkg_version "$venv_dir")
    cur_cli_ver=$("$venv_dir/bin/yt-dlp" --version 2>/dev/null || printf '?')
    if [[ -z "$cur_pkg_ver" ]]; then
        log WARN "Could not determine installed yt-dlp version; skipping optional curl_cffi install."
        printf '  %s\n' "${Y}[WARN] Could not pin yt-dlp version; skipping optional curl_cffi install.${N}"
        return 1
    fi
    constraint_file="$CACHE_DIR/pip_constraints.$$"
    CURRENT_TMP_FILE="$constraint_file"
    printf 'yt-dlp==%s\n' "$cur_pkg_ver" > "$constraint_file"

    printf '  %s\n' "${Y}Installing optional cffi + curl_cffi (pinned: yt-dlp==${cur_pkg_ver})...${N}"
    log INFO "Installing optional cffi/curl_cffi in $venv_dir with constraint yt-dlp==$cur_pkg_ver"
    local rc=0
    if ! "$venv_dir/bin/pip" install --upgrade-strategy only-if-needed -c "$constraint_file" cffi curl_cffi 9>&-; then
        rc=1
        log WARN "Optional cffi/curl_cffi install failed or incompatible with yt-dlp==$cur_pkg_ver; yt-dlp preserved."
        printf '  %s\n' "${Y}[WARN] Optional curl_cffi install failed or is incompatible with yt-dlp ${cur_cli_ver}; existing yt-dlp kept.${N}"
    else
        local after_ver
        after_ver=$("$venv_dir/bin/yt-dlp" --version 2>/dev/null || printf '?')
        log INFO "Optional cffi/curl_cffi installed in $venv_dir (yt-dlp: $cur_cli_ver -> $after_ver)"
        printf '  %s\n' "${G}[OK] Optional impersonation support (cffi/curl_cffi) installed (yt-dlp: ${after_ver})${N}"
    fi
    rm -f "$constraint_file"
    CURRENT_TMP_FILE=""
    return "$rc"
}

check_deps() {
    printf '  Checking dependencies...\n'
    log INFO "Checking dependencies..."

    if ! command -v python3 &>/dev/null; then
        log ERROR "python3 not found."
        if $IS_TERMUX; then
            printf '%s\n' "${R}[ERROR] python3 is required. Install native packages in Termux: pkg install python ffmpeg nodejs${N}" >&2
        else
            printf '%s\n' "${R}[ERROR] python3 is required. Install python3 (e.g. 'sudo pacman -S python' or 'sudo apt install python3') and retry.${N}" >&2
        fi
        exit 1
    fi

    local ytdlp_bin ffmpeg_bin
    if $IS_TERMUX; then
        if $UPDATE_TOOLS && ! $HEADLESS_MODE; then
            printf '  %s\n' "${G}[OK] Dependencies ready${N}"
            log INFO "Standalone --update on Termux; skipping binary checks."
            return 0
        fi

        local venv_dir missing_ffmpeg=false missing_ytdlp=false
        venv_dir=$(_resolve_termux_venv)

        ffmpeg_bin=$(find_binary ffmpeg || true)
        if [[ -z "$ffmpeg_bin" ]]; then
            missing_ffmpeg=true
        else
            log INFO "ffmpeg: $ffmpeg_bin"
        fi

        ytdlp_bin=$(find_binary yt-dlp || true)
        if [[ -z "$ytdlp_bin" ]]; then
            if ! $HEADLESS_MODE && [[ -t 0 && -t 1 ]] && ! $missing_ffmpeg; then
                printf '\n  %s\n' "${Y}yt-dlp was not found in ${venv_dir} or PATH.${N}"
                local venv_ans=""
                if read -r -p "  Create Python venv at ${venv_dir} and install yt-dlp + yt-dlp-ejs? [y/N]: " venv_ans; then
                    venv_ans=$(_trim "$venv_ans")
                    case "${venv_ans^^}" in
                        Y|YES)
                            if _setup_termux_venv "$venv_dir"; then
                                ytdlp_bin=$(find_binary yt-dlp || true)
                            fi
                            ;;
                    esac
                fi
            fi
            if [[ -z "$ytdlp_bin" ]]; then
                missing_ytdlp=true
            else
                log INFO "yt-dlp: $ytdlp_bin"
            fi
        else
            log INFO "yt-dlp: $ytdlp_bin"
        fi

        if $missing_ffmpeg || $missing_ytdlp; then
            printf '%s\n' "${D}Bundled Linux binaries are incompatible with Android/Termux.${N}" >&2
            if $missing_ffmpeg; then
                log ERROR "Missing required native Termux package: ffmpeg"
                printf '%s\n' "${R}[ERROR] Missing native Termux package: ffmpeg${N}" >&2
                printf '%s\n' "${C}Install native packages: pkg install python ffmpeg nodejs${N}" >&2
            fi
            if $missing_ytdlp; then
                log ERROR "Missing yt-dlp on Termux (venv: $venv_dir)"
                printf '%s\n' "${R}[ERROR] Missing yt-dlp (checked ${venv_dir} and PATH).${N}" >&2
                printf '%s\n' "${C}Set up dedicated venv: python3 -m venv \"${venv_dir}\" && \"${venv_dir}/bin/pip\" install -U \"yt-dlp[default]\"${N}" >&2
            fi
            exit 1
        fi
    else
        if ! $UPDATE_TOOLS; then
            ytdlp_bin=$(find_binary yt-dlp || true)
            if [[ -z "$ytdlp_bin" ]]; then
                install_ytdlp
            else
                log INFO "yt-dlp: $ytdlp_bin"
            fi
        fi

        ffmpeg_bin=$(find_binary ffmpeg || true)
        if [[ -z "$ffmpeg_bin" ]]; then
            install_ffmpeg
        else
            log INFO "ffmpeg: $ffmpeg_bin"
        fi
    fi

    if $UPDATE_TOOLS && ! $IS_TERMUX; then
        printf '  %s\n' "${G}[OK] Dependencies ready${N}"
        log INFO "Core dependencies ready; deferring yt-dlp/JS runtime to update_tools."
        return 0
    fi

    if [[ "${MR_ROBOTO_JS_RUNTIME:-}" == "none" ]]; then
        JS_RUNTIME_SPEC=""
        log INFO "JS runtime disabled via MR_ROBOTO_JS_RUNTIME=none."
    else
        JS_RUNTIME_SPEC=$(detect_js_runtime || true)
        if [[ -z "$JS_RUNTIME_SPEC" ]] && ! $IS_TERMUX; then
            if install_deno; then
                JS_RUNTIME_SPEC=$(detect_js_runtime || true)
            fi
        fi
        if [[ -n "$JS_RUNTIME_SPEC" ]]; then
            log INFO "JS runtime: $JS_RUNTIME_SPEC"
        else
            log WARN "No JS runtime (deno/node/bun/qjs) found. Some YouTube formats may be missing."
            printf '\n  %s\n' "${Y}[WARN] No JS runtime (deno/node/bun) detected.${N}"
            printf '  %s\n'   "${D}Some YouTube formats may be missing without it.${N}"
            if $IS_TERMUX; then
                printf '  %s\n\n' "${C}Install: pkg install nodejs  (or: pkg install deno)${N}"
            else
                printf '  %s\n\n' "${C}Install: sudo pacman -S deno  (or: curl -fsSL https://deno.land/install.sh | sh)${N}"
            fi
        fi
    fi

    printf '  %s\n' "${G}[OK] Dependencies ready${N}"
    log INFO "All dependencies ready."
}

update_tools() {
    if $IS_TERMUX; then
        local venv_dir rc=0
        venv_dir=$(_resolve_termux_venv)
        printf '\n  %s\n' "${C}Updating Termux Python environment (${venv_dir})...${N}"
        log INFO "Termux update_tools: venv=$venv_dir"

        if [[ -x "$venv_dir/bin/pip" ]]; then
            local old_ver="none" new_ver="?"
            [[ -x "$venv_dir/bin/yt-dlp" ]] && old_ver=$("$venv_dir/bin/yt-dlp" --version 2>/dev/null || printf '?')
            printf '  %s\n' "${Y}Upgrading yt-dlp and yt-dlp-ejs (current: ${old_ver})...${N}"
            if "$venv_dir/bin/pip" install --upgrade --upgrade-strategy only-if-needed "yt-dlp[default]" 9>&-; then
                [[ -x "$venv_dir/bin/yt-dlp" ]] && new_ver=$("$venv_dir/bin/yt-dlp" --version 2>/dev/null || printf '?')
                log INFO "Termux venv yt-dlp version: ${old_ver} -> ${new_ver}"
                printf '  %s\n' "${G}[OK] yt-dlp: ${new_ver}${N}"
            else
                log WARN "Termux venv yt-dlp upgrade failed; keeping ${old_ver}"
                printf '  %s\n' "${Y}[WARN] yt-dlp upgrade failed (keeping ${old_ver})${N}"
                rc=1
            fi
        elif ! $HEADLESS_MODE && [[ -t 0 && -t 1 ]]; then
            printf '  %s\n' "${Y}No dedicated Python venv found at ${venv_dir}.${N}"
            local setup_ans=""
            if read -r -p "  Create ${venv_dir} and install yt-dlp + yt-dlp-ejs? [y/N]: " setup_ans; then
                setup_ans=$(_trim "$setup_ans")
                case "${setup_ans^^}" in
                    Y|YES)
                        _setup_termux_venv "$venv_dir" || rc=1
                        ;;
                    *)
                        printf '  %s\n' "${D}Skipped venv creation. Manual setup:${N}"
                        printf '  %s\n' "${C}python3 -m venv \"${venv_dir}\" && \"${venv_dir}/bin/pip\" install -U \"yt-dlp[default]\"${N}"
                        ;;
                esac
            fi
        else
            log INFO "Termux venv not found at $venv_dir; skipping non-interactive creation."
            printf '  %s\n' "${Y}[INFO] Bundled Linux tool downloads are disabled on Termux.${N}"
            printf '  %s\n' "${D}No dedicated Python venv found at ${venv_dir}.${N}"
            printf '  %s\n' "${C}Create one: python3 -m venv \"${venv_dir}\" && \"${venv_dir}/bin/pip\" install -U \"yt-dlp[default]\"${N}"
        fi

        if [[ "${MR_ROBOTO_INSTALL_IMPERSONATE:-}" == "yes" ]] && [[ -x "$venv_dir/bin/pip" ]]; then
            _install_termux_optional_impersonate "$venv_dir" || rc=1
        fi

        printf '  %s\n' "${D}Native Termux packages (python, ffmpeg, nodejs) are managed via: ${C}pkg upgrade${N}"
        return "$rc"
    fi
    printf '\n  %s\n' "${C}Updating bundled tools...${N}"
    log INFO "Updating bundled tools..."
    local rc=0 yt_rc=0 old_ver="none" new_ver="?"

    if [[ -x "$BIN_DIR/yt-dlp" ]]; then
        old_ver=$("$BIN_DIR/yt-dlp" --version 2>/dev/null || printf '?')
        printf '  %s\n' "${Y}Checking yt-dlp (current: ${old_ver})...${N}"
        if ! "$BIN_DIR/yt-dlp" -U 9>&-; then
            log WARN "yt-dlp -U returned non-zero; falling back to direct release download."
            install_ytdlp || yt_rc=1
        fi
    else
        install_ytdlp || yt_rc=1
    fi

    if (( yt_rc != 0 )); then
        rc=1
        if [[ -x "$BIN_DIR/yt-dlp" ]]; then
            new_ver=$("$BIN_DIR/yt-dlp" --version 2>/dev/null || printf '?')
            log WARN "yt-dlp update failed; keeping ${new_ver}"
            printf '  %s\n' "${Y}[WARN] yt-dlp update failed (keeping ${new_ver})${N}"
        else
            printf '  %s\n' "${R}[ERROR] yt-dlp installation failed${N}" >&2
        fi
    elif [[ -x "$BIN_DIR/yt-dlp" ]]; then
        new_ver=$("$BIN_DIR/yt-dlp" --version 2>/dev/null || printf '?')
        log INFO "yt-dlp version: ${old_ver} -> ${new_ver}"
        printf '  %s\n' "${G}[OK] yt-dlp: ${new_ver}${N}"
    fi

    if [[ "${MR_ROBOTO_JS_RUNTIME:-}" != "none" ]]; then
        if [[ -x "$BIN_DIR/deno" ]]; then
            local cur_dver latest_dver
            cur_dver=$("$BIN_DIR/deno" --version 2>/dev/null | awk 'NR==1{print $2}' || true)
            latest_dver=$(_latest_deno_version || true)
            if [[ -n "$cur_dver" && -n "$latest_dver" && "$cur_dver" == "$latest_dver" ]]; then
                log INFO "Deno is already up to date (${cur_dver})."
                printf '  %s\n' "${G}[OK] Deno: ${cur_dver} (up to date)${N}"
            elif install_deno; then
                local dver
                dver=$("$BIN_DIR/deno" --version 2>/dev/null | awk 'NR==1{print $2}' || printf '?')
                log INFO "Deno version: ${cur_dver:-?} -> ${dver}"
            else
                log WARN "Deno update/install failed; keeping ${cur_dver:-?}"
                printf '  %s\n' "${Y}[WARN] Deno update failed (keeping ${cur_dver:-?})${N}"
                rc=1
            fi
        elif ! detect_js_runtime >/dev/null; then
            if install_deno; then
                local dver
                dver=$("$BIN_DIR/deno" --version 2>/dev/null | awk 'NR==1{print $2}' || printf '?')
                log INFO "Deno version: ${dver}"
            else
                log WARN "Deno update/install failed."
                printf '  %s\n' "${R}[ERROR] Deno installation failed${N}" >&2
                rc=1
            fi
        fi
        JS_RUNTIME_SPEC=$(detect_js_runtime || true)
    fi

    return "$rc"
}

# =============================================================================
# Banner and menu
# =============================================================================

_trim() {
    local s="$1"
    s="${s#"${s%%[![:space:]]*}"}"
    s="${s%"${s##*[![:space:]]}"}"
    printf '%s' "$s"
}

show_help() {
    cat <<EOF
Mr. Roboto v${VERSION} - Portable Linux media downloader (yt-dlp + FFmpeg)

Usage:
  ./roboto.sh                                 Interactive mode
  ./roboto.sh [OPTIONS] <url> [profile] [dir] Direct (headless) mode

Options:
  -h, --help      Show this help message and exit
  -V, --version   Show version and exit
  -u, --update    Update bundled yt-dlp/Deno (or Termux Python venv yt-dlp)
  -o, --open      Open download location in file manager after download
  --              End option parsing (treat remaining args as positional)

Profiles:
  ultra           Up to 4K (2160p) video, MKV when merged
  high            Up to 1080p video, MP4 when merged (default)
  mobile          Up to 720p video, MP4 when merged
  audio-flac      Audio extracted and converted to FLAC
  audio-opus      Native Opus audio stream (smallest)
  audio-mp3       Audio extracted to 320 kbps MP3

Interactive controls:
  [1]-[6]         Select video or audio profile
  [7]             Show download history (with saved paths)
  [8]             Open download location in file manager or terminal shell
  [9]             Update yt-dlp / Deno (or Termux Python venv)
  q / quit / exit Exit Mr. Roboto from menu or prompts (Ctrl+C to interrupt)
  b / back        Return to the main menu from a sub-prompt

Environment variables:
  MR_ROBOTO_PLAYLIST=yes         Download full playlist on watch?v=&list= in direct mode
  MR_ROBOTO_COOKIE_FILE=PATH     Use a private Netscape cookie file (Linux/Termux)
  MR_ROBOTO_COOKIES=yes          Allow desktop browser cookie retry on sign-in errors in direct mode
  MR_ROBOTO_COOKIE_BROWSER=SPEC  Override cookie browser (e.g. firefox, brave:/path, none)
  MR_ROBOTO_BRAVE_PROFILE=PATH   Override auto-detected Brave profile path
  MR_ROBOTO_JS_RUNTIME=SPEC      Override yt-dlp JS runtime (e.g. deno:/path, node:/path, none)
  MR_ROBOTO_FILE_MANAGER=CMD     Override file manager command (e.g. dolphin, yazi, ranger)
  MR_ROBOTO_HOME=DIR             Override directory for bin/, state/, logs/, and cache/
  MR_ROBOTO_VENV=DIR             Override Termux Python venv path (default: ~/.venvs/roboto or .venv)
  MR_ROBOTO_INSTALL_IMPERSONATE=yes  Opt-in cffi/curl_cffi install during Termux --update (pinned)

See HELP.md for troubleshooting and issue reporting.
EOF
}

_box_line() {
    local color="$1" text="$2"
    printf '%s  |  %-53s  |%s\n' "$color" "$text" "$N"
}

show_banner() {
    local ytdlp ffmpeg ytver ffver js_label
    ytdlp=$(find_binary yt-dlp || true)
    ffmpeg=$(find_binary ffmpeg || true)
    if [[ -n "$ytdlp" ]]; then ytver=$("$ytdlp" --version 2>/dev/null || printf '?'); else ytver="not installed"; fi
    if [[ -n "$ffmpeg" ]]; then ffver=$("$ffmpeg" -version 2>/dev/null | awk 'NR==1{print $3}' || true); ffver="${ffver:-?}"; else ffver="not installed"; fi
    if [[ -n "$JS_RUNTIME_SPEC" ]]; then
        js_label="${JS_RUNTIME_SPEC%%:*}"
    elif [[ "${MR_ROBOTO_JS_RUNTIME:-}" == "none" ]]; then
        js_label="disabled"
    else
        js_label="none"
    fi

    printf '\n'
    printf '%s\n' "${C}  +=========================================================+${N}"
    _box_line "$C" "Mr. Roboto v${VERSION}"
    _box_line "$C" "Portable media downloader"
    printf '%s\n' "${C}  +=========================================================+${N}"
    printf '\n'
    printf '%s\n' "${Y}  System info${N}"
    printf '%s\n' "${D}  ---------------------------------------------------------${N}"
    if $IS_TERMUX; then
        printf '  %-10s: %s\n' "Arch"       "$ARCH (Termux)"
    else
        printf '  %-10s: %s\n' "Arch"       "$ARCH"
    fi
    printf '  %-10s: %s\n' "yt-dlp"     "$ytver"
    printf '  %-10s: %s\n' "FFmpeg"     "$ffver"
    printf '  %-10s: %s\n' "JS runtime" "$js_label"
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
    _box_line "$C" "[8] Open file manager / location"
    if $IS_TERMUX; then
        _box_line "$C" "[9] Update tools (Termux venv)"
    else
        _box_line "$C" "[9] Update tools (yt-dlp / Deno)"
    fi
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
    python3 - "$url" "$profile" "$dir" "$playlist_mode" "$ts" "$$" "$STATE_FILE" <<'PYEOF' || return 1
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
    if [[ -n "$dir" ]]; then
        printf '    %-12s: %s\n' "Location" "$dir"
    fi

    local ans
    while true; do
        if ! read -r -p "  Resume this download? [Y/N/Q]: " ans; then
            printf '\n'
            return 3
        fi
        ans=$(_trim "$ans")
        case "${ans^^}" in
            Y|YES)
                if [[ -n "$dir" && "$dir" == /* ]]; then
                    if mkdir -p "$dir" 2>/dev/null; then
                        DOWNLOAD_DIR=$(cd "$dir" && pwd)
                        log INFO "Restored download dir from state: $DOWNLOAD_DIR"
                    else
                        log WARN "Saved download dir '$dir' unavailable; falling back to $SCRIPT_DIR/downloads"
                        DOWNLOAD_DIR="$SCRIPT_DIR/downloads"
                        mkdir -p "$DOWNLOAD_DIR"
                    fi
                else
                    local loc_rc=0
                    select_download_location "$profile" || loc_rc=$?
                    if [[ $loc_rc -eq 3 ]]; then
                        return 3
                    elif [[ $loc_rc -ne 0 ]]; then
                        return 0
                    fi
                fi
                local dl_rc=0
                start_download "$url" "$profile" "$DOWNLOAD_DIR" "$playlist_mode" || dl_rc=$?
                if [[ $dl_rc -eq 130 ]]; then
                    return 130
                elif [[ $dl_rc -eq 3 ]]; then
                    return 3
                elif [[ $dl_rc -eq 0 ]]; then
                    if $OPEN_AFTER_DOWNLOAD; then
                        open_in_file_manager "$DOWNLOAD_DIR" "$LAST_DOWNLOADED_FILE" || true
                    fi
                    post_download_actions || return $?
                fi
                return 0
                ;;
            N|NO)
                clear_state
                return 0
                ;;
            Q|QUIT|EXIT)
                log INFO "User exited at resume prompt; state preserved."
                return 3
                ;;
            *)
                printf '  %s\n' "${R}Enter Y to resume, N to discard, or Q to quit (keeps state).${N}"
                ;;
        esac
    done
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
tty = sys.stdout.isatty()
c_cyan = "\033[36m" if tty else ""
c_dim  = "\033[2;37m" if tty else ""
c_rst  = "\033[0m" if tty else ""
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
        print(f"  {c_cyan}• {item.get('title', 'Unknown')}{c_rst}")
        print(f"    {meta}")
        if item.get("path"):
            print(f"    Location: {item.get('path')}")
        print(f"    {c_dim}{item.get('url', '')}{c_rst}\n")
except Exception as e:
    print(f"  Error reading history: {e}")
PYEOF
}

# =============================================================================
# Download location and file manager / shell navigation
# =============================================================================

_xdg_media_dir() {
    local key="$1" fallback_name="$2" xdg_result=""
    if command -v xdg-user-dir &>/dev/null; then
        xdg_result=$(xdg-user-dir "$key" 2>/dev/null || true)
    fi
    xdg_result="${xdg_result%/}"
    if [[ -z "$xdg_result" || "$xdg_result" == "${HOME%/}" ]]; then
        printf '%s' "$HOME/$fallback_name"
    else
        printf '%s' "$xdg_result"
    fi
}

_termux_existing_media_dir() {
    local kind="$1"
    if [[ "$kind" == "Music" ]]; then
        if [[ -d "$HOME/storage/music" && -w "$HOME/storage/music" ]]; then
            printf '%s' "$HOME/storage/music"
            return 0
        elif [[ -d "$HOME/storage/shared/Music" && -w "$HOME/storage/shared/Music" ]]; then
            printf '%s' "$HOME/storage/shared/Music"
            return 0
        fi
    else
        if [[ -d "$HOME/storage/movies" && -w "$HOME/storage/movies" ]]; then
            printf '%s' "$HOME/storage/movies"
            return 0
        elif [[ -d "$HOME/storage/shared/Videos" && -w "$HOME/storage/shared/Videos" ]]; then
            printf '%s' "$HOME/storage/shared/Videos"
            return 0
        fi
    fi
    return 1
}

select_download_location() {
    local profile="$1" custom_dir="${2:-}" label default_dir

    if [[ "$profile" == audio-* ]]; then
        label="Music"
    else
        label="Videos"
    fi

    if $IS_TERMUX; then
        local termux_dl="$HOME/storage/downloads"
        local existing_dir=""
        existing_dir=$(_termux_existing_media_dir "$label" || true)

        if [[ -n "$existing_dir" ]]; then
            default_dir="$existing_dir"
        elif [[ -d "$termux_dl" && -w "$termux_dl" ]]; then
            local create_candidate=""
            if [[ -d "$HOME/storage/shared" && -w "$HOME/storage/shared" ]]; then
                create_candidate="$HOME/storage/shared/$label"
            fi

            if ! $HEADLESS_MODE && [[ -n "$create_candidate" ]]; then
                printf '\n'
                printf '  %s\n' "${Y}No ${label} folder found in Android storage.${N}"
                local mk_choice=""
                if ! read -r -p "  Create ${create_candidate}? [y/N] (Enter for Downloads): " mk_choice; then
                    printf '\n'
                    return 3
                fi
                mk_choice=$(_trim "$mk_choice")
                case "${mk_choice^^}" in
                    Y|YES)
                        default_dir="$create_candidate"
                        ;;
                    *)
                        label="Downloads"
                        default_dir="$termux_dl"
                        ;;
                esac
            else
                label="Downloads"
                default_dir="$termux_dl"
            fi
        else
            label="Local downloads"
            default_dir="$SCRIPT_DIR/downloads"
            log WARN "Termux shared storage not configured ($termux_dl missing); falling back to $default_dir"
            if ! $HEADLESS_MODE; then
                printf '\n  %s\n' "${Y}[TIP] Run 'termux-setup-storage' to save directly to Android storage.${N}"
            fi
        fi
    else
        if [[ "$profile" == audio-* ]]; then
            default_dir=$(_xdg_media_dir MUSIC Music)
        else
            default_dir=$(_xdg_media_dir VIDEOS Videos)
        fi
    fi

    if $HEADLESS_MODE; then
        [[ -n "$custom_dir" ]] && default_dir="$custom_dir"
        log INFO "Headless mode: using download location: $default_dir"
    else
        printf '\n'
        printf '  %s\n' "${D}Default save location (${label}): ${default_dir}${N}"
        printf '  %s\n' "${D}Press Enter to accept, type a custom path, 'b' for menu, or 'q' to quit:${N}"
        local custom
        if ! read -r -p "  Path: " custom; then
            printf '\n'
            return 3
        fi
        custom=$(_trim "$custom")
        case "${custom^^}" in
            B|BACK)       return 2 ;;
            Q|QUIT|EXIT)  return 3 ;;
        esac
        if [[ -n "$custom" ]]; then
            custom="${custom#\"}" ; custom="${custom%\"}"
            custom="${custom#\'}" ; custom="${custom%\'}"
            [[ "$custom" == "~" ]] && custom="$HOME"
            # shellcheck disable=SC2088
            [[ "$custom" == "~/"* ]] && custom="$HOME/${custom:2}"
            default_dir="$custom"
        fi
    fi

    if ! mkdir -p "$default_dir" 2>/dev/null || [[ ! -w "$default_dir" ]]; then
        log WARN "Directory '$default_dir' is not writable; falling back to $SCRIPT_DIR/downloads"
        default_dir="$SCRIPT_DIR/downloads"
        mkdir -p "$default_dir"
    fi

    local abs_dir=""
    if abs_dir=$(cd "$default_dir" 2>/dev/null && pwd); then
        default_dir="$abs_dir"
    fi

    DOWNLOAD_DIR="$default_dir"
    log INFO "Download location set: $DOWNLOAD_DIR"
}

_is_tui_file_manager() {
    local base
    base=$(basename "$1")
    case "$base" in
        yazi|ranger|lf|mc|nnn|vifm) return 0 ;;
        *) return 1 ;;
    esac
}

_run_foreground_tool() {
    # Temporarily ignore SIGINT in parent while an interactive child (TUI FM or shell) runs.
    trap '' INT
    local rc=0
    set +e
    "$@" 9>&-
    rc=$?
    set -e
    trap on_sigint INT
    return "$rc"
}

_open_with_dbus_select() {
    local abs_file="$1"
    [[ -n "${DBUS_SESSION_BUS_ADDRESS:-}" ]] || return 1
    command -v dbus-send &>/dev/null || return 1

    local file_uri
    file_uri=$(python3 - "$abs_file" <<'PYEOF' 2>/dev/null || true
from pathlib import Path
import sys
# Escape commas so dbus-send array:string does not split filenames containing commas.
print(Path(sys.argv[1]).resolve().as_uri().replace(",", "%2C"))
PYEOF
)
    [[ -n "$file_uri" ]] || return 1

    dbus-send --session --print-reply=literal --reply-timeout=1500 \
        --dest=org.freedesktop.FileManager1 \
        /org/freedesktop/FileManager1 \
        org.freedesktop.FileManager1.ShowItems \
        "array:string:${file_uri}" "string:" \
        9>&- </dev/null >/dev/null 2>&1
}

_launch_detached() {
    # Spawn GUI file manager completely detached with lock FD 9 closed.
    if command -v setsid &>/dev/null; then
        setsid "$@" 9>&- </dev/null >/dev/null 2>&1 &
    else
        "$@" 9>&- </dev/null >/dev/null 2>&1 &
    fi
    disown 2>/dev/null || true
}

open_in_file_manager() {
    local target_dir="$1" target_file="${2:-}"
    if [[ -z "$target_dir" || ! -d "$target_dir" ]]; then
        printf '  %s\n' "${R}Location does not exist: ${target_dir:-<none>}${N}" >&2
        return 1
    fi

    local abs_dir abs_file=""
    abs_dir=$(cd "$target_dir" && pwd)
    if [[ -n "$target_file" && -f "$target_file" ]]; then
        abs_file="$(cd "$(dirname "$target_file")" && pwd)/$(basename "$target_file")"
    fi

    # 1. Explicit override via MR_ROBOTO_FILE_MANAGER
    if [[ -n "${MR_ROBOTO_FILE_MANAGER:-}" ]]; then
        local fm_cmd="$MR_ROBOTO_FILE_MANAGER"
        if ! command -v "$fm_cmd" &>/dev/null && [[ ! -x "$fm_cmd" ]]; then
            printf '  %s\n' "${R}Configured file manager not found: $fm_cmd${N}" >&2
            return 1
        fi
        log INFO "Opening location with MR_ROBOTO_FILE_MANAGER ($fm_cmd): $abs_dir"
        if _is_tui_file_manager "$fm_cmd"; then
            printf '  %s\n' "${C}Opening $abs_dir in $(basename "$fm_cmd")...${N}"
            _run_foreground_tool "$fm_cmd" "$abs_dir" || true
        else
            _launch_detached "$fm_cmd" "$abs_dir"
            printf '  %s\n' "${G}[OK] Opened in $(basename "$fm_cmd"): ${abs_dir}${N}"
        fi
        return 0
    fi

    # 2. GUI desktop session (Wayland / X11)
    if [[ -n "${DISPLAY:-}" || -n "${WAYLAND_DISPLAY:-}" ]]; then
        if [[ -n "$abs_file" ]] && _open_with_dbus_select "$abs_file"; then
            log INFO "Selected file in file manager via D-Bus: $abs_file"
            printf '  %s\n' "${G}[OK] Revealed in file manager: ${abs_file}${N}"
            return 0
        fi
        if command -v xdg-open &>/dev/null; then
            _launch_detached xdg-open "$abs_dir"
            log INFO "Opened directory via xdg-open: $abs_dir"
            printf '  %s\n' "${G}[OK] Opened in file manager: ${abs_dir}${N}"
            return 0
        fi
        if command -v gio &>/dev/null; then
            _launch_detached gio open "$abs_dir"
            log INFO "Opened directory via gio open: $abs_dir"
            printf '  %s\n' "${G}[OK] Opened in file manager: ${abs_dir}${N}"
            return 0
        fi
        local gui_fm
        for gui_fm in dolphin nautilus thunar nemo pcmanfm pcmanfm-qt caja; do
            if command -v "$gui_fm" &>/dev/null; then
                if [[ "$gui_fm" == "dolphin" && -n "$abs_file" ]]; then
                    _launch_detached dolphin --select "$abs_file"
                    log INFO "Revealed file in dolphin: $abs_file"
                    printf '  %s\n' "${G}[OK] Revealed in dolphin: ${abs_file}${N}"
                else
                    _launch_detached "$gui_fm" "$abs_dir"
                    log INFO "Opened directory in $gui_fm: $abs_dir"
                    printf '  %s\n' "${G}[OK] Opened in ${gui_fm}: ${abs_dir}${N}"
                fi
                return 0
            fi
        done
    fi

    # 3. Terminal file manager fallback (SSH / TTY / headless desktop)
    local tui_fm
    for tui_fm in yazi ranger lf mc nnn vifm; do
        if command -v "$tui_fm" &>/dev/null; then
            log INFO "Opening directory in terminal file manager ($tui_fm): $abs_dir"
            printf '  %s\n' "${C}Opening ${abs_dir} in ${tui_fm}...${N}"
            _run_foreground_tool "$tui_fm" "$abs_dir" || true
            return 0
        fi
    done

    # 4. Fallback when no file manager is available
    log WARN "No GUI or terminal file manager found for: $abs_dir"
    printf '  %s\n' "${Y}No file manager detected.${N}"
    printf '  %s\n' "${D}Location: ${abs_dir}${N}"
    printf '  %s\n' "${D}Run: cd $(printf '%q' "$abs_dir")${N}"
    return 1
}

switch_to_location() {
    local target_dir="$1"
    if [[ -z "$target_dir" || ! -d "$target_dir" ]]; then
        printf '  %s\n' "${R}Location does not exist: ${target_dir:-<none>}${N}" >&2
        return 1
    fi

    local abs_dir user_shell
    abs_dir=$(cd "$target_dir" && pwd)
    user_shell="${SHELL:-/bin/bash}"
    if [[ ! -x "$user_shell" ]]; then
        user_shell=$(command -v bash 2>/dev/null || printf '/bin/sh')
    fi

    printf '\n  %s\n' "${C}Switching to: ${abs_dir}${N}"
    printf '  %s\n\n' "${D}Type 'exit' (or press Ctrl+D) to return to Mr. Roboto.${N}"
    log INFO "Opening subshell ($user_shell) at: $abs_dir"

    trap '' INT
    release_lock
    set +e
    (cd "$abs_dir" && exec "$user_shell") 9>&-
    set -e
    trap on_sigint INT
    acquire_lock

    printf '\n  %s\n' "${D}Returned to Mr. Roboto.${N}"
    return 0
}

_last_history_dir() {
    [[ -f "$HISTORY_FILE" ]] || return 0
    python3 - "$HISTORY_FILE" <<'PYEOF' 2>/dev/null || true
import json, sys
try:
    with open(sys.argv[1], encoding="utf-8") as f:
        h = json.load(f)
    if isinstance(h, list) and h:
        p = h[-1].get("path", "")
        if p:
            print(p)
except Exception:
    pass
PYEOF
}

open_location_menu() {
    local -a labels=() dirs=() files=()
    local seen="|"
    _add_loc() {
        local lbl="$1" d="$2" f="${3:-}"
        [[ -n "$d" ]] || return 0
        local norm="${d%/}"
        [[ -n "$norm" ]] || norm="/"
        if [[ "$seen" == *"|${norm}|"* ]]; then
            return 0
        fi
        seen+="${norm}|"
        labels+=("$lbl")
        dirs+=("$norm")
        files+=("$f")
    }

    if [[ -n "$DOWNLOAD_DIR" && -d "$DOWNLOAD_DIR" ]]; then
        _add_loc "Last download" "$DOWNLOAD_DIR" "$LAST_DOWNLOADED_FILE"
    else
        local hist_dir
        hist_dir=$(_last_history_dir)
        if [[ -n "$hist_dir" && "$hist_dir" == /* && -d "$hist_dir" ]]; then
            _add_loc "Last download" "$hist_dir" ""
        fi
    fi

    local vdir mdir
    if $IS_TERMUX; then
        vdir=$(_termux_existing_media_dir Videos || true)
        mdir=$(_termux_existing_media_dir Music || true)
        [[ -n "$vdir" && -d "$vdir" ]] && _add_loc "Videos" "$vdir"
        [[ -n "$mdir" && -d "$mdir" ]] && _add_loc "Music" "$mdir"
        [[ -d "$HOME/storage/downloads" ]] && _add_loc "Downloads" "$HOME/storage/downloads"
    else
        vdir=$(_xdg_media_dir VIDEOS Videos)
        mdir=$(_xdg_media_dir MUSIC Music)
        [[ -d "$vdir" ]] && _add_loc "Videos" "$vdir"
        [[ -d "$mdir" ]] && _add_loc "Music" "$mdir"
    fi
    [[ -d "$SCRIPT_DIR/downloads" ]] && _add_loc "Local downloads" "$SCRIPT_DIR/downloads"

    printf '\n%s\n\n' "${C}=== Open download location ===${N}"
    local i
    for (( i = 0; i < ${#dirs[@]}; i++ )); do
        printf '  [%d] %-16s %s\n' "$((i + 1))" "${labels[$i]}" "${D}${dirs[$i]}${N}"
    done
    printf '  [C] %-16s %s\n' "Custom path" "${D}Enter any folder path${N}"
    printf '  [B] %-16s\n' "Back to menu"
    printf '  [Q] %-16s\n\n' "Quit"

    local pick target_dir="" target_file=""
    local default_hint=""
    if (( ${#dirs[@]} > 0 )); then
        default_hint=" [1]"
    fi

    if ! read -r -p "  Location${default_hint}: " pick; then
        printf '\n'
        return 3
    fi
    pick=$(_trim "$pick")
    if [[ -z "$pick" && ${#dirs[@]} -gt 0 ]]; then
        pick="1"
    fi

    case "${pick^^}" in
        B|BACK)      return 0 ;;
        Q|QUIT|EXIT) return 3 ;;
        C|CUSTOM)
            local custom_path
            if ! read -r -p "  Folder path: " custom_path; then
                printf '\n'
                return 3
            fi
            custom_path=$(_trim "$custom_path")
            case "${custom_path^^}" in
                ""|B|BACK)   return 0 ;;
                Q|QUIT|EXIT) return 3 ;;
            esac
            custom_path="${custom_path#\"}" ; custom_path="${custom_path%\"}"
            custom_path="${custom_path#\'}" ; custom_path="${custom_path%\'}"
            [[ "$custom_path" == "~" ]] && custom_path="$HOME"
            # shellcheck disable=SC2088
            [[ "$custom_path" == "~/"* ]] && custom_path="$HOME/${custom_path:2}"
            target_dir="$custom_path"
            ;;
        *)
            if [[ "$pick" =~ ^[0-9]+$ ]] && (( pick >= 1 && pick <= ${#dirs[@]} )); then
                target_dir="${dirs[$((pick - 1))]}"
                target_file="${files[$((pick - 1))]}"
            else
                printf '  %s\n' "${R}Invalid choice.${N}"
                return 0
            fi
            ;;
    esac

    if [[ ! -d "$target_dir" ]]; then
        printf '  %s\n' "${R}Folder not found: $target_dir${N}"
        return 0
    fi

    printf '\n  %s\n' "${D}Selected: ${target_dir}${N}"
    printf '  [1] Open in file manager (default)\n'
    printf '  [2] Switch to location in terminal shell\n'
    printf '  [B] Back to menu\n\n'

    local mode
    if ! read -r -p "  Action [1]: " mode; then
        printf '\n'
        return 3
    fi
    mode=$(_trim "$mode")
    case "${mode^^}" in
        ""|1|O|OPEN|F|FM) open_in_file_manager "$target_dir" "$target_file" || true ;;
        2|L|LOC|S|SHELL|CD) switch_to_location "$target_dir" || true ;;
        B|BACK)           return 0 ;;
        Q|QUIT|EXIT)      return 3 ;;
        *)                printf '  %s\n' "${R}Invalid action.${N}" ;;
    esac
    return 0
}

post_download_actions() {
    # Returns 0 to download another, 3 to quit cleanly.
    printf '\n'
    printf '  %s\n' "${D}Saved in: ${DOWNLOAD_DIR}${N}"
    if [[ -n "$LAST_DOWNLOADED_FILE" && -f "$LAST_DOWNLOADED_FILE" ]]; then
        printf '  %s\n' "${D}File    : $(basename "$LAST_DOWNLOADED_FILE")${N}"
    fi
    printf '\n'
    printf '  [O] Open in file manager   [L] Switch to file location (shell)\n'
    printf '  [Y] Download another       [Q] Quit\n\n'

    local next
    while true; do
        if ! read -r -p "  Next [Y/O/L/Q]: " next; then
            printf '\n'
            return 3
        fi
        next=$(_trim "$next")
        case "${next^^}" in
            O|OPEN|F|FM)
                open_in_file_manager "$DOWNLOAD_DIR" "$LAST_DOWNLOADED_FILE" || true
                printf '\n'
                ;;
            L|LOC|CD|S|SHELL)
                switch_to_location "$DOWNLOAD_DIR" || true
                printf '\n'
                ;;
            Y|YES)
                return 0
                ;;
            ""|N|NO|Q|QUIT|EXIT)
                return 3
                ;;
            *)
                printf '  %s\n' "${R}Choose O (file manager), L (terminal shell), Y (another), or Q (quit).${N}"
                ;;
        esac
    done
}

# =============================================================================
# Browser cookies and output parsing
# =============================================================================

get_cookie_browser() {
    if $IS_TERMUX; then
        return 1
    fi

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

# yt-dlp writes its cookie jar on exit. Give it a private copy in the attempt's
# temporary directory so it cannot overwrite the user's file.
prepare_cookie_file() {
    python3 - "$1" "$2" <<'PYEOF' 2>/dev/null
import os, re, stat, sys

source, destination = sys.argv[1:3]
try:
    with open(source, encoding="utf-8", opener=lambda path, flags: os.open(path, flags | os.O_NONBLOCK)) as f:
        info = os.fstat(f.fileno())
        if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid()
                or not info.st_mode & stat.S_IRUSR or info.st_mode & 0o077):
            sys.exit(1)
        contents = f.read()
    header, _, records = contents.partition("\n")
    if header not in ("# Netscape HTTP Cookie File", "# HTTP Cookie File"):
        sys.exit(1)
    for line in records.split("\n"):
        if line.startswith("#HttpOnly_"):
            line = line[len("#HttpOnly_"):]
        if not line.strip() or line.startswith("#"):
            continue
        fields = line.split("\t")
        if len(fields) != 7:
            sys.exit(1)
        domain, subdomains, path, secure, expires, _, _ = fields
        if (not domain or subdomains != ("TRUE" if domain.startswith(".") else "FALSE")
                or not path.startswith("/") or secure not in ("TRUE", "FALSE")
                or (expires and not re.fullmatch(r"[0-9]+(?:\.[0-9]+)?", expires))
                or any(ord(char) < 32 for field in fields for char in field)):
            sys.exit(1)
except (OSError, UnicodeError):
    sys.exit(1)

try:
    with open(destination, "x", encoding="utf-8",
              opener=lambda path, flags: os.open(path, flags, 0o600)) as f:
        if os.fstat(f.fileno()).st_mode & 0o077:
            sys.exit(2)
        f.write(contents)
except OSError:
    sys.exit(2)
PYEOF
}

# Parses yt-dlp output once and prints 10 tab-separated summary fields:
#   newly_completed \t already_downloaded \t archive_skips \t unavailable_errors \t other_errors \t
#   zero_items \t interrupted \t failure \t title \t last_file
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
    print(f"0\t0\t0\t0\t0\t0\t0\tunknown\t{fallback_url}\t-")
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

JS_CHALLENGE = (r"\b(?:n|sig|signature|javascript|js) challenge (?:solving )?failed|"
                r"\b(?:nsig|signature) (?:extraction|solving) failed|no supported javascript runtime")
FORMAT_ERROR = r"no video formats found|requested format is not available"
FAILURE_PATTERNS = {
    "bot": r"confirm (?:that )?you(?:['’]re| are) not a bot|bot verification|\bcaptcha\b",
    "auth": (r"sign in to confirm (?:your )?age|sign in to (?:view|watch)|must (?:sign|log) in|"
             r"requires? authentication|authentication (?:is )?required|private video|age[- ]restricted|"
             r"http(?: error)? 401\b|\blogin[_ ](?:is )?required\b|sign[- ]in (?:is )?required"),
    "rate-limit": r"http(?: error)? 429\b|too many requests|rate limit(?:ed|ing)?\b",
    "network": (r"http(?: error)? (?:408|50[0234])\b|timed? out|\btimeout\b|"
                r"connection (?:reset|refused|aborted|closed)|remote end closed connection|"
                r"temporary failure in name resolution|name or service not known|network is unreachable"),
    "js-challenge": JS_CHALLENGE,
    "http-403": r"http(?: error)? 403\b",
    "permanent": (r"unsupported url|incomplete .*id|looks truncated|video unavailable|"
                  r"this video has been removed|does not exist|drm protect(?:ed|ion)|"
                  rf"unable to obtain file audio codec|{FORMAT_ERROR}"),
}
FAILURE_PATTERNS = {kind: re.compile(pattern, re.I) for kind, pattern in FAILURE_PATTERNS.items()}
UNAVAIL_ITEM_RE = re.compile(
    r"video unavailable|this video has been removed|has been removed|does not exist|"
    r"private video|members-only|join this channel|not available in your country|"
    r"copyright|blocked.*content|premiere|live event will begin",
    re.I,
)

playlist_title = None
single_title = None
last_file = None
newly_completed = set()
already_downloaded = set()
archive_skips = 0
failures = set()
js_warning = False
format_error = False
unavailable_errors = 0
other_errors = 0
pending_single = None

for ln in lines:
    if ln.startswith("ERROR:"):
        pending_single = None
        failure = next((kind for kind, pattern in FAILURE_PATTERNS.items() if pattern.search(ln)), "unknown")
        failures.add(failure)
        format_error = format_error or bool(re.search(FORMAT_ERROR, ln, re.I))
        if failure in ("permanent", "unknown") and UNAVAIL_ITEM_RE.search(ln):
            unavailable_errors += 1
        else:
            other_errors += 1
        continue

    if ln.startswith("WARNING:") and re.search(JS_CHALLENGE, ln, re.I):
        js_warning = True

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
        path_val = m.group(1).strip()
        t = clean_title(path_val)
        newly_completed.add(t)
        single_title = t
        last_file = path_val
        continue

    m = re.search(r"\[ExtractAudio\]\s+Destination:\s+(.+)$", ln)
    if m:
        pending_single = None
        path_val = m.group(1).strip().strip('"')
        t = clean_title(path_val)
        newly_completed.add(t)
        single_title = t
        last_file = path_val
        continue

    m = re.search(r"\[ExtractAudio\]\s+Not converting audio\s+(.+?);", ln)
    if m:
        pending_single = None
        path_val = m.group(1).strip().strip('"')
        t = clean_title(path_val)
        newly_completed.add(t)
        single_title = t
        last_file = path_val
        continue

    m = re.search(r"\[download\]\s+(.+?)\s+has already been downloaded$", ln)
    if m:
        pending_single = None
        path_val = m.group(1).strip().strip('"')
        t = clean_title(path_val)
        if not FMT_DEST_RE.search(path_val):
            already_downloaded.add(t)
            single_title = t
            last_file = path_val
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
        last_file = pending_single.strip('"')
        pending_single = None

already_only = already_downloaded - newly_completed
zero_items = 1 if "Downloading 0 items" in text else 0
interrupted = 1 if any(
    re.search(r"^(?:ERROR:\s*)?interrupted by user\b", ln, re.I) for ln in lines
) else 0
if js_warning and (format_error or not failures):
    failures.add("js-challenge")
failure = next((kind for kind in FAILURE_PATTERNS if kind in failures), "unknown")

title = f"Playlist: {playlist_title}" if playlist_title else (single_title or fallback_url)
title = title.replace("\t", " ").replace("\n", " ") or fallback_url
file_out = (last_file or "-").replace("\t", " ").replace("\n", " ") or "-"

print(
    f"{len(newly_completed)}\t{len(already_only)}\t{archive_skips}\t{unavailable_errors}\t"
    f"{other_errors}\t{zero_items}\t{interrupted}\t{failure}\t{title}\t{file_out}"
)
PYEOF
}

log_ytdlp_errors() {
    local out_file="${1:-}" level="${2:-ERROR}"
    [[ -n "$out_file" && -s "$out_file" ]] || return 0
    local line
    while IFS= read -r line; do
        [[ -n "$line" ]] && log "$level" "yt-dlp: $line"
    done < <(python3 - "$out_file" "$level" <<'PYEOF'
import re, sys

out_path, level = sys.argv[1:3]
ANSI_RE = re.compile(r"\x1b\[[0-9;?]*[ -/]*[@-~]")
PROG_RE = re.compile(r"^\[download\]\s+\d+(?:\.\d+)?%\s+of\b")

with open(out_path, "r", encoding="utf-8", errors="replace") as f:
    raw = ANSI_RE.sub("", f.read())

raw_lines = [ln.strip() for ln in raw.replace("\r", "\n").splitlines() if ln.strip()]
collapsed = []
for ln in raw_lines:
    if "No supported JavaScript runtime" in ln:
        continue
    if PROG_RE.match(ln) and collapsed and PROG_RE.match(collapsed[-1]):
        collapsed[-1] = ln
    else:
        collapsed.append(ln)

errs = [ln for ln in collapsed if ln.startswith("ERROR:")]
warns = [ln for ln in collapsed if ln.startswith("WARNING:")]

if errs and level == "ERROR":
    out = warns[-10:] + errs[:50]
else:
    tail = collapsed[-10:]
    tail_set = set(tail)
    important = [
        ln for ln in collapsed[:-10]
        if ln.startswith(("WARNING:", "ERROR:")) and ln not in tail_set
    ][-20:]
    out = important + tail

for ln in out[:50]:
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

_output_template() {
    local dir="$1" url="$2"
    local stable_id=""
    stable_id=$(python3 - "$url" <<'PYEOF' 2>/dev/null || true
import hashlib, os, re, sys
from urllib.parse import parse_qsl, urlparse

raw = sys.argv[1]
u = urlparse(raw)
host = (u.hostname or "").lower()
path = u.path or ""
segs = [s for s in path.split("/") if s]

# Direct Reddit media hosts carry a stable media ID in the first path segment.
if host in ("v.redd.it", "i.redd.it") and segs:
    cand = os.path.splitext(segs[0])[0]
    if re.fullmatch(r"[A-Za-z0-9_-]{4,64}", cand):
        print(cand)
        sys.exit(0)

# Direct media / manifest URLs often yield generic titles (e.g. HLSPlaylist, DASH_720, index).
MEDIA_EXTS = {
    ".mp4", ".m4v", ".webm", ".mkv", ".mov", ".avi", ".ts", ".ogv",
    ".m3u8", ".mpd", ".mp3", ".m4a", ".opus", ".ogg", ".oga", ".flac", ".wav", ".aac",
}
ext = os.path.splitext(path.lower())[1]
if ext in MEDIA_EXTS:
    stable_qs = sorted((k, v) for k, v in parse_qsl(u.query, keep_blank_values=False) if k.lower() in ("id", "v", "file", "media"))
    key = f"{host}{path}"
    if stable_qs:
        key += "?" + "&".join(f"{k}={v}" for k, v in stable_qs)
    print(hashlib.sha256(key.encode("utf-8")).hexdigest()[:8])
PYEOF
)
    if [[ -n "$stable_id" ]]; then
        printf '%s/%%(title)s [%s].%%(ext)s' "$dir" "$stable_id"
    else
        printf '%s/%%(title)s.%%(ext)s' "$dir"
    fi
}

start_download() {
    local url="$1" profile="$2" dir="$3" saved_playlist_mode="${4:-}"
    LAST_DOWNLOADED_FILE=""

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

    local fmt container="" format_sort="" audio_only=false audio_fmt="" audio_q=""
    case "$profile" in
        ultra)      fmt="bestvideo[height<=2160]+bestaudio/best[height<=2160]/best"; container="mkv" ;;
        high)       fmt="bestvideo[height<=1080]+bestaudio/best[height<=1080]/best"; container="mp4"; format_sort="res,vcodec:h264,acodec:aac" ;;
        mobile)     fmt="bestvideo[height<=720]+bestaudio/best[height<=720]/best";   container="mp4"; format_sort="vcodec:h264,acodec:aac"     ;;
        audio-flac) fmt="bestaudio/best";                     audio_only=true; audio_fmt="flac"; audio_q="0"    ;;
        audio-opus) fmt="bestaudio[ext=webm]/bestaudio/best"; audio_only=true; audio_fmt="opus"; audio_q="0"    ;;
        audio-mp3)  fmt="bestaudio/best";                     audio_only=true; audio_fmt="mp3";  audio_q="320K" ;;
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
            printf '  [2] Full playlist\n'
            printf '  [B] Back to menu   [Q] Quit\n\n'
            local pl_choice
            if ! read -r -p "  Choice [1]: " pl_choice; then
                printf '\n'
                return 3
            fi
            pl_choice=$(_trim "$pl_choice")
            case "${pl_choice^^}" in
                2)           playlist_flag="--yes-playlist"; log INFO "Playlist mode enabled." ;;
                B|BACK)      return 2 ;;
                Q|QUIT|EXIT) return 3 ;;
                *)           log INFO "Single video mode selected." ;;
            esac
        fi
    fi

    local is_playlist=false pl_state="no"
    if [[ "$playlist_flag" == "--yes-playlist" ]]; then
        is_playlist=true
        pl_state="yes"
    fi

    local output_tmpl
    output_tmpl=$(_output_template "$dir" "$url")

    local -a core=(
        --format "$fmt"
        --ffmpeg-location "$ffmpeg_dir"
        --continue
        --socket-timeout 30
        --retries 5
        --fragment-retries 5
        "$playlist_flag"
        --embed-thumbnail
        --embed-metadata
        --output "$output_tmpl"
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
        if [[ -n "$format_sort" ]]; then
            core+=(-S "$format_sort")
        fi
    fi

    local cookie_file="${MR_ROBOTO_COOKIE_FILE:-}" cookie_browser=""
    local use_browser_cookies=false

    local attempt=1 max=3 success=false result=1
    local out_file=""
    if ! out_file=$(mktemp "${CACHE_DIR}/ytdlp_out.XXXXXX"); then
        log ERROR "Failed to create temporary output file in $CACHE_DIR."
        printf '%s\n' "${R}[ERROR] Failed to create temporary output file.${N}" >&2
        IN_DOWNLOAD=false
        return 1
    fi
    CURRENT_OUT_FILE="$out_file"

    while [[ $attempt -le $max ]] && ! $success; do
        local pipe_dir="" pipe_file="" fifo_created=false
        if ! pipe_dir=$(mktemp -d "${CACHE_DIR}/ytdlp_pipe.XXXXXX"); then
            log ERROR "Failed to create temporary pipe directory in $CACHE_DIR."
            printf '%s\n' "${R}[ERROR] Failed to create temporary pipe directory.${N}" >&2
            IN_DOWNLOAD=false
            rm -f "$out_file"; CURRENT_OUT_FILE=""
            return 1
        fi
        CURRENT_PIPE_DIR="$pipe_dir"

        local -a run_args=("${core[@]}")
        if [[ -n "$cookie_file" ]]; then
            local cookie_rc=0
            prepare_cookie_file "$cookie_file" "$pipe_dir/cookies.txt" || cookie_rc=$?
            if (( cookie_rc != 0 )); then
                if (( cookie_rc == 1 )); then
                    printf '%s\n' "${R}[ERROR] MR_ROBOTO_COOKIE_FILE must point to a readable Netscape cookie file you own with owner-only permissions (chmod 600).${N}" >&2
                else
                    printf '%s\n' "${R}[ERROR] Could not prepare a private cookie copy. Use a private Linux or Termux directory for MR_ROBOTO_HOME.${N}" >&2
                fi
                log ERROR "Could not prepare MR_ROBOTO_COOKIE_FILE."
                rm -rf "$pipe_dir"; CURRENT_PIPE_DIR=""
                break
            fi
            # Skip user yt-dlp config options that could dump traffic or write credentials.
            run_args+=(--ignore-config --cookies "$pipe_dir/cookies.txt" --no-cookies-from-browser)
        elif $use_browser_cookies; then
            run_args+=(--no-cookies --cookies-from-browser "$cookie_browser")
        else
            run_args+=(--no-cookies --no-cookies-from-browser)
        fi
        run_args+=(-- "$url")

        pipe_file="$pipe_dir/fifo"
        if command -v mkfifo &>/dev/null; then
            if mkfifo -m 600 "$pipe_file"; then
                fifo_created=true
            fi
        else
            if python3 -c 'import os,sys; os.mkfifo(sys.argv[1], 0o600)' "$pipe_file"; then
                fifo_created=true
            fi
        fi
        if ! $fifo_created || [[ ! -p "$pipe_file" ]]; then
            log ERROR "Failed to create FIFO for yt-dlp output capture: $pipe_file"
            printf '%s\n' "${R}[ERROR] Failed to create output capture pipe (FIFO).${N}" >&2
            rm -rf "$pipe_dir"; CURRENT_PIPE_DIR=""
            IN_DOWNLOAD=false
            rm -f "$out_file"; CURRENT_OUT_FILE=""
            return 1
        fi

        if (( attempt == 1 )); then
            log INFO "Download started - URL: $url  Profile: $profile  Playlist: $pl_state"
            if ! save_state "$url" "$profile" "$dir" "$pl_state"; then
                log ERROR "Could not save download state."
                printf '%s\n' "${R}[ERROR] Could not save download state. Check permissions on the state directory.${N}" >&2
                rm -rf "$pipe_dir"; CURRENT_PIPE_DIR=""
                break
            fi
            IN_DOWNLOAD=true
        fi
        printf '\n  %s\n' "${G}- Downloading (attempt ${attempt}/${max})...${N}"
        printf '    %-12s: %s\n' "Profile" "$profile"
        printf '    %-12s: %s\n\n' "Output" "$dir"

        : > "$out_file"
        tee "$out_file" < "$pipe_file" 9>&- &
        TEE_PID=$!

        YTDLP_IN_OWN_PGID=false
        if command -v setsid &>/dev/null; then
            YTDLP_IN_OWN_PGID=true
            setsid "$ytdlp" "${run_args[@]}" > "$pipe_file" 2>&1 9>&- </dev/null &
        else
            "$ytdlp" "${run_args[@]}" > "$pipe_file" 2>&1 9>&- </dev/null &
        fi
        YTDLP_PID=$!

        set +e
        wait "$YTDLP_PID"
        local exit_code=$?
        wait "$TEE_PID" 2>/dev/null
        local tee_rc=$?
        set -e
        YTDLP_PID=""
        TEE_PID=""
        YTDLP_IN_OWN_PGID=false
        rm -rf "$pipe_dir"
        CURRENT_PIPE_DIR=""
        if [[ $tee_rc -ne 0 ]]; then
            log WARN "Output capture tee exited with code $tee_rc."
        fi

        local newly_completed already_downloaded archive_skips unavailable_errors other_errors
        local zero_items interrupted failure title last_file
        IFS=$'\t' read -r newly_completed already_downloaded archive_skips unavailable_errors other_errors \
            zero_items interrupted failure title last_file \
            < <(inspect_ytdlp_output "$out_file" "$url" "$audio_only_flag")
        [[ "$last_file" == "-" ]] && last_file=""
        local total_completed=$((newly_completed + already_downloaded + archive_skips))

        if [[ $exit_code -eq 0 ]]; then
            if [[ "$zero_items" -eq 1 && "$total_completed" -eq 0 ]]; then
                log_ytdlp_errors "$out_file"
                log WARN "yt-dlp exited 0 with 0 items downloaded."
                printf '\n  %s\n' "${R}Download failed - no media found at that URL.${N}"
                printf '  %s\n'   "${D}Check that the URL is valid and not backslash-escaped.${N}"
                clear_state
                IN_DOWNLOAD=false
                rm -f "$out_file"; CURRENT_OUT_FILE=""
                return 1
            fi
            if ! $is_playlist && [[ -n "$last_file" && -f "$last_file" ]]; then
                LAST_DOWNLOADED_FILE="$last_file"
            fi
            if [[ "$newly_completed" -eq 0 && ( "$already_downloaded" -gt 0 || "$archive_skips" -gt 0 ) ]]; then
                log INFO "Already downloaded (no new files): $title"
                if $is_playlist && [[ "$archive_skips" -gt 0 ]]; then
                    printf '\n  %s\n' "${Y}Already downloaded - all playlist items are already in the archive.${N}"
                else
                    printf '\n  %s\n' "${Y}Already downloaded - file already exists.${N}"
                fi
                save_history "$title" "$url" "$profile" "$dir" "already-downloaded"
            else
                log INFO "Download completed: $title"
                printf '\n  %s\n' "${G}Download complete!${N}"
                save_history "$title" "$url" "$profile" "$dir" "completed"
            fi
            clear_state
            IN_DOWNLOAD=false
            success=true
        elif [[ $exit_code -eq 130 || "$interrupted" -eq 1 ]]; then
            log_ytdlp_errors "$out_file" WARN
            printf '\n  %s\n' "${Y}Download interrupted by user.${N}"
            printf '  %s\n'   "${D}State preserved - run again to resume.${N}"
            log WARN "Download interrupted by user; state preserved."
            IN_DOWNLOAD=false
            rm -f "$out_file"; CURRENT_OUT_FILE=""
            return 130
        elif $is_playlist && [[ "$total_completed" -gt 0 && "$other_errors" -eq 0 && "$unavailable_errors" -gt 0 ]]; then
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
            IN_DOWNLOAD=false
            success=true
        elif [[ "$failure" == permanent && "$total_completed" -eq 0 ]]; then
            log_ytdlp_errors "$out_file"
            log ERROR "Non-retryable failure for $url"
            printf '\n  %s\n' "${R}Download failed - URL is invalid, unsupported, or unavailable.${N}"
            printf '  %s\n'   "${D}Check logs/ for details.${N}"
            clear_state
            IN_DOWNLOAD=false
            rm -f "$out_file"; CURRENT_OUT_FILE=""
            return 1
        else
            log WARN "yt-dlp exited with code $exit_code (attempt ${attempt}/${max})."
            log_ytdlp_errors "$out_file"

            if [[ "$failure" == bot ]]; then
                printf '\n  %s\n' "${R}Download stopped - the site requested bot verification.${N}"
                printf '  %s\n'   "${D}Check the URL on the site and try again later.${N}"
                break
            elif [[ "$failure" == rate-limit ]]; then
                printf '\n  %s\n' "${R}Download stopped - request rate limited. Wait before resuming.${N}"
                break
            elif [[ "$failure" == js-challenge ]]; then
                printf '\n  %s\n' "${R}Download failed - JavaScript challenge could not be solved.${N}"
                if $IS_TERMUX; then
                    printf '  %s\n' "${D}Check Node.js and update yt-dlp with './roboto.sh --update'.${N}"
                else
                    printf '  %s\n' "${D}Run './roboto.sh --update' and check your JavaScript runtime.${N}"
                fi
                break
            elif [[ "$failure" == auth ]]; then
                printf '\n  %s\n' "${Y}Download failed - sign-in required.${N}"
                if [[ -n "$cookie_file" ]]; then
                    printf '  %s\n' "${D}Check that the cookie file represents a current session with access to the media.${N}"
                    break
                elif $use_browser_cookies; then
                    printf '  %s\n' "${D}Check that the selected browser is signed in and has access to the media.${N}"
                    break
                elif $IS_TERMUX; then
                    printf '  %s\n' "${D}For media you can access, set MR_ROBOTO_COOKIE_FILE to a private cookie file. See HELP.md.${N}"
                    break
                elif ! cookie_browser=$(get_cookie_browser); then
                    printf '  %s\n' "${D}Use MR_ROBOTO_COOKIE_FILE or select a signed-in desktop browser with MR_ROBOTO_COOKIE_BROWSER. See HELP.md.${N}"
                    break
                elif $HEADLESS_MODE; then
                    if [[ "${MR_ROBOTO_COOKIES:-}" != "yes" ]]; then
                        printf '  %s\n' "${D}Set MR_ROBOTO_COOKIES=yes to allow a browser cookie retry in direct mode.${N}"
                        break
                    fi
                else
                    local try_auth
                    if ! read -r -p "  Retry with $cookie_browser cookies? [Y/N]: " try_auth; then
                        printf '\n'
                        result=3
                        break
                    fi
                    try_auth=$(_trim "$try_auth")
                    case "${try_auth^^}" in
                        Y|YES) ;;
                        Q|QUIT|EXIT) result=3; break ;;
                        *) break ;;
                    esac
                fi
                use_browser_cookies=true
                [[ $attempt -eq $max ]] && max=$((max + 1))
                log INFO "Desktop browser cookie retry enabled."
            elif [[ $attempt -lt $max ]]; then
                local retry_delay="${MR_ROBOTO_RETRY_DELAY:-5}"
                [[ "$retry_delay" =~ ^[0-9]+$ ]] || retry_delay=5
                printf '\n  %s\n' "${Y}Retrying in ${retry_delay} seconds...${N}"
                if (( retry_delay > 0 )); then
                    YTDLP_IN_OWN_PGID=false
                    sleep "$retry_delay" 9>&- &
                    YTDLP_PID=$!
                    set +e
                    wait "$YTDLP_PID"
                    set -e
                    YTDLP_PID=""
                fi
            else
                case "$failure" in
                    http-403)
                        printf '\n  %s\n' "${R}Download failed after $max attempts (HTTP 403 Forbidden).${N}"
                        printf '  %s\n' "${D}The server refused the request. Check that the URL is still accessible.${N}"
                        ;;
                    network)
                        printf '\n  %s\n' "${R}Download failed after $max attempts (temporary network or server error).${N}"
                        printf '  %s\n' "${D}Check your connection and try again later.${N}"
                        ;;
                    *)
                        printf '\n  %s\n' "${R}Download failed after $max attempts.${N}"
                        ;;
                esac
                break
            fi
        fi

        attempt=$((attempt + 1))
    done

    rm -f "$out_file"
    CURRENT_OUT_FILE=""
    if $success; then
        return 0
    fi
    if $IN_DOWNLOAD; then
        IN_DOWNLOAD=false
        printf '  %s\n' "${D}State preserved - run again to resume. Check logs/ for details.${N}"
        log ERROR "Download stopped (${failure:-unknown}); state preserved for resume."
    fi
    return "$result"
}

# =============================================================================
# Interactive mode and entry point
# =============================================================================

start_interactive() {
    local resume_rc=0
    check_resume || resume_rc=$?
    if [[ $resume_rc -eq 3 ]]; then
        printf '  %s\n\n' "${C}Goodbye.${N}"
        return 0
    elif [[ $resume_rc -eq 130 ]]; then
        exit 130
    fi

    while true; do
        show_menu
        local choice
        if ! read -r -p "  Choice: " choice; then
            printf '\n  %s\n\n' "${C}Goodbye.${N}"
            break
        fi
        choice=$(_trim "$choice")

        local profile=""
        case "${choice^^}" in
            1|U|ULTRA)     profile="ultra"      ;;
            2|H|HIGH)      profile="high"       ;;
            3|M|MOBILE)    profile="mobile"     ;;
            4|F|FLAC)      profile="audio-flac" ;;
            5|O|OPUS)      profile="audio-opus" ;;
            6|P|MP3)       profile="audio-mp3"  ;;
            7|HISTORY)     show_history; continue ;;
            8|L|LOC|FILES)
                local loc_menu_rc=0
                open_location_menu || loc_menu_rc=$?
                if [[ $loc_menu_rc -eq 3 ]]; then
                    printf '  %s\n\n' "${C}Goodbye.${N}"
                    return 0
                fi
                continue
                ;;
            9|UPDATE)
                update_tools || true
                continue
                ;;
            Q|QUIT|EXIT|0) printf '  %s\n\n' "${C}Goodbye.${N}"; return 0 ;;
            *)             printf '  %s\n' "${R}Invalid choice - try again.${N}"; continue ;;
        esac

        printf '\n'
        local raw_url
        if ! read -r -p "  Enter media URL (or 'b' for menu, 'q' to quit): " raw_url; then
            printf '\n  %s\n\n' "${C}Goodbye.${N}"
            break
        fi
        local url
        url=$(_trim "$raw_url")
        case "${url^^}" in
            ""|B|BACK)   continue ;;
            Q|QUIT|EXIT) printf '  %s\n\n' "${C}Goodbye.${N}"; return 0 ;;
        esac

        if ! validate_url "$url"; then
            printf '  %s\n' "${R}Invalid URL. Must start with http:// or https://${N}"
            continue
        fi

        local loc_rc=0
        select_download_location "$profile" || loc_rc=$?
        if [[ $loc_rc -eq 2 ]]; then
            continue
        elif [[ $loc_rc -eq 3 ]]; then
            printf '  %s\n\n' "${C}Goodbye.${N}"
            return 0
        fi

        local dl_rc=0
        start_download "$url" "$profile" "$DOWNLOAD_DIR" || dl_rc=$?
        if [[ $dl_rc -eq 2 ]]; then
            continue
        elif [[ $dl_rc -eq 3 ]]; then
            printf '  %s\n\n' "${C}Goodbye.${N}"
            return 0
        elif [[ $dl_rc -eq 130 ]]; then
            exit 130
        elif [[ $dl_rc -eq 0 ]]; then
            if $OPEN_AFTER_DOWNLOAD; then
                open_in_file_manager "$DOWNLOAD_DIR" "$LAST_DOWNLOADED_FILE" || true
            fi
            local post_rc=0
            post_download_actions || post_rc=$?
            if [[ $post_rc -eq 3 ]]; then
                printf '  %s\n\n' "${C}Goodbye.${N}"
                break
            fi
            continue
        fi

        printf '\n'
        local again
        if ! read -r -p "  Download another? [Y/N]: " again; then
            printf '\n  %s\n\n' "${C}Goodbye.${N}"
            break
        fi
        again=$(_trim "$again")
        case "${again^^}" in
            Y|YES) ;;
            *)     printf '  %s\n\n' "${C}Goodbye.${N}"; break ;;
        esac
    done
}

main() {
    local -a positional=()
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -h|--help)
                show_help
                exit 0
                ;;
            -V|--version)
                printf 'Mr. Roboto v%s\n' "$VERSION"
                exit 0
                ;;
            -o|--open)
                OPEN_AFTER_DOWNLOAD=true
                shift
                ;;
            -u|--update)
                UPDATE_TOOLS=true
                shift
                ;;
            --)
                shift
                while [[ $# -gt 0 ]]; do
                    positional+=("$1")
                    shift
                done
                ;;
            -*)
                printf '%s\n' "${R}[ERROR] Unknown option: $1${N}" >&2
                printf '%s\n' "Run './roboto.sh --help' for usage." >&2
                exit 1
                ;;
            *)
                positional+=("$1")
                shift
                ;;
        esac
    done

    if (( ${#positional[@]} > 3 )); then
        printf '%s\n' "${R}[ERROR] Too many arguments (expected: <url> [profile] [output_dir]).${N}" >&2
        printf '%s\n' "Run './roboto.sh --help' for usage." >&2
        exit 1
    fi

    if (( ${#positional[@]} > 0 )); then
        HEADLESS_MODE=true
        local url="${positional[0]}"
        local profile="${positional[1]:-high}"
        local custom_dir="${positional[2]:-}"
        if ! validate_url "$url"; then
            printf '%s\n' "${R}[ERROR] Invalid URL: $url${N}" >&2
            printf '%s\n' "Run './roboto.sh --help' for usage." >&2
            exit 1
        fi
        if ! is_valid_profile "$profile"; then
            printf '%s\n' "${R}[ERROR] Unknown profile: $profile (valid: ultra, high, mobile, audio-flac, audio-opus, audio-mp3)${N}" >&2
            exit 1
        fi
        init_env
        check_deps
        if $UPDATE_TOOLS; then
            update_tools || true
        fi
        show_banner
        select_download_location "$profile" "$custom_dir"
        local rc=0
        start_download "$url" "$profile" "$DOWNLOAD_DIR" || rc=$?
        if [[ $rc -eq 0 ]] && $OPEN_AFTER_DOWNLOAD; then
            open_in_file_manager "$DOWNLOAD_DIR" "$LAST_DOWNLOADED_FILE" || true
        fi
        log INFO "Session ended."
        exit "$rc"
    fi

    if $UPDATE_TOOLS; then
        init_env
        check_deps
        local upd_rc=0
        update_tools || upd_rc=$?
        log INFO "Session ended."
        exit "$upd_rc"
    fi

    init_env
    check_deps
    show_banner
    start_interactive
    log INFO "Session ended."
}

main "$@"
