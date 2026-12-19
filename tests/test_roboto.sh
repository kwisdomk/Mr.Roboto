#!/usr/bin/env bash
# Automated mock test suite for roboto.sh (no network required).
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROBOTO="$REPO_ROOT/roboto.sh"
unset MR_ROBOTO_COOKIE_FILE

PASS=0
FAIL=0
TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

case "$(uname -m)" in
    x86_64)        TEST_ARCH="x64"   ;;
    aarch64|arm64) TEST_ARCH="arm64" ;;
    *)             echo "Unsupported test arch: $(uname -m)" >&2; exit 1 ;;
esac

assert_eq() {
    local desc="$1" expected="$2" actual="$3"
    if [[ "$expected" == "$actual" ]]; then
        printf '  [PASS] %s\n' "$desc"
        PASS=$((PASS + 1))
    else
        printf '  [FAIL] %s\n    expected: %s\n    actual:   %s\n' "$desc" "$expected" "$actual" >&2
        FAIL=$((FAIL + 1))
    fi
}

assert_contains() {
    local desc="$1" needle="$2" haystack="$3"
    if [[ "$haystack" == *"$needle"* ]]; then
        printf '  [PASS] %s\n' "$desc"
        PASS=$((PASS + 1))
    else
        printf '  [FAIL] %s\n    missing substring: %s\n' "$desc" "$needle" >&2
        FAIL=$((FAIL + 1))
    fi
}

make_sandbox() {
    local name="$1"
    local dir="$TMP_ROOT/$name"
    mkdir -p "$dir/bin/$TEST_ARCH" "$dir/out"

    cat > "$dir/bin/$TEST_ARCH/ffmpeg" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "-version" ]]; then
    echo "ffmpeg version mock-7.1"
    exit 0
fi
exit 0
EOF
    chmod +x "$dir/bin/$TEST_ARCH/ffmpeg"

    cat > "$dir/bin/$TEST_ARCH/deno" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then
    echo "deno 2.1.0 (release, x86_64-unknown-linux-gnu)"
    exit 0
fi
exit 0
EOF
    chmod +x "$dir/bin/$TEST_ARCH/deno"

    cat > "$dir/bin/$TEST_ARCH/yt-dlp" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then
    echo "2026.12.01-mock"
    exit 0
fi
if [[ "${1:-}" == "-U" || "${1:-}" == "--update" ]]; then
    echo "Latest version: stable@2026.12.01-mock from yt-dlp/yt-dlp"
    echo "yt-dlp is up to date (stable@2026.12.01-mock)"
    exit 0
fi

if [[ -n "${MOCK_ARGS_LOG:-}" ]]; then
    printf '%s\n' "$*" >> "$MOCK_ARGS_LOG"
fi

case "${MOCK_SCENARIO:-single_ok}" in
    single_ok)
        echo '[download] Destination: /tmp/My Cool Video.f399.mp4'
        echo '[download] 100% of 10.00MiB in 00:01 at 10.00MiB/s'
        echo '[Merger] Merging formats into "/tmp/My Cool Video.mp4"'
        exit 0
        ;;
    playlist_partial)
        echo '[download] Downloading playlist: Anime Fights'
        echo '[download] Downloading item 1 of 3'
        echo '[Merger] Merging formats into "/tmp/Fight One.mp4"'
        echo '[download] Downloading item 2 of 3'
        echo 'ERROR: [youtube] AvYaU6R6ssQ: Video unavailable. Blocked by copyright.'
        echo '[download] Downloading item 3 of 3'
        echo '[Merger] Merging formats into "/tmp/Fight Three.mp4"'
        exit 1
        ;;
    auth_then_ok)
        if [[ "$*" == *"--cookies-from-browser"* ]]; then
            echo '[Merger] Merging formats into "/tmp/Private Clip.mp4"'
            exit 0
        fi
        echo 'ERROR: [youtube] abc123: Sign in to confirm your age.'
        exit 1
        ;;
    auth_always_fail)
        echo 'ERROR: [youtube] abc123: Private video. Sign in required.'
        exit 1
        ;;
    non_retryable)
        echo 'ERROR: [youtube] Incomplete YouTube ID bad. URL looks truncated.'
        exit 1
        ;;
    zero_items)
        echo '[download] Downloading 0 items'
        exit 0
        ;;
    slow_lock)
        sleep 2
        echo '[Merger] Merging formats into "/tmp/Slow Video.mp4"'
        exit 0
        ;;
    ignore_sigint)
        trap '' INT
        sleep 10
        exit 1
        ;;
    throttled_sigint)
        trap '' INT
        echo 'ERROR: [youtube] item1: Private video.'
        echo '[info] rEQjDu_obOg: Downloading 1 format(s): 137+140'
        echo 'WARNING: [youtube] nsig extraction failed: Some formats may be missing'
        for n in 1 2 3 4 5 6 7 8 9 10 11; do
            echo "[download] Extracting metadata chunk ${n}"
        done
        for pct in 10.0 15.2 21.4 29.8 38.5; do
            printf '[download]  %s%% of 100.00MiB at 24.0KiB/s ETA 42:10\r' "$pct"
        done
        printf '\n'
        touch "${MOCK_READY_FILE:-/dev/null}" 2>/dev/null || true
        sleep 10
        exit 1
        ;;
    audio_mp3_ok)
        echo '[download] Destination: /tmp/Track One.webm'
        echo '[download] 100% of 3.00MiB in 00:01 at 3.00MiB/s'
        echo '[ExtractAudio] Destination: /tmp/Track One.mp3'
        exit 0
        ;;
    audio_opus_noconv)
        echo '[download] Destination: /tmp/Opus Track.opus'
        echo '[download] 100% of 2.00MiB in 00:01 at 2.00MiB/s'
        echo '[ExtractAudio] Not converting audio /tmp/Opus Track.opus; file is already in target format opus'
        exit 0
        ;;
    audio_fail_mid)
        echo '[download] Destination: /tmp/Broken Audio.webm'
        echo 'ERROR: [youtube] a1: HTTP Error 503: Service Unavailable'
        exit 1
        ;;
    single_stream_mid_fail)
        echo '[download] Downloading playlist: Single Stream List'
        echo '[download] Downloading item 1 of 1'
        echo '[download] Destination: /tmp/Halfway Clip.mp4'
        echo '[download] 42.0% of 10.00MiB at 1.00MiB/s ETA 00:05'
        echo 'ERROR: unable to download video data: HTTP Error 503: Service Unavailable'
        exit 1
        ;;
    playlist_transient_then_ok)
        cnt_file="${MOCK_COUNTER_FILE:-}"
        n=0
        [[ -f "$cnt_file" ]] && n=$(cat "$cnt_file")
        n=$((n + 1))
        [[ -n "$cnt_file" ]] && printf '%s' "$n" > "$cnt_file"
        echo '[download] Downloading playlist: Transient List'
        if [[ "$n" -eq 1 ]]; then
            echo '[download] Downloading item 1 of 2'
            echo '[Merger] Merging formats into "/tmp/Item One.mp4"'
            echo '[download] Downloading item 2 of 2'
            echo 'ERROR: [youtube] x2: Read timed out'
            exit 1
        fi
        echo '[download] item1: has already been recorded in the archive'
        echo '[download] Downloading item 2 of 2'
        echo '[Merger] Merging formats into "/tmp/Item Two.mp4"'
        exit 0
        ;;
    playlist_bot_check)
        echo '[download] Downloading playlist: Bot List'
        args=("$@")
        for (( i=0; i<${#args[@]}; i++ )); do
            if [[ "${args[i]}" == --download-archive ]]; then
                printf 'youtube item1\n' >> "${args[i+1]}"
            fi
        done
        echo '[Merger] Merging formats into "/tmp/Item One.mp4"'
        echo "ERROR: [youtube] x2: LOGIN_REQUIRED. Sign in to confirm you're not a bot."
        exit 1
        ;;
    ansi_non_retryable)
        printf '\033[0;31mERROR:\033[0m [youtube] badid: Incomplete YouTube ID badid. URL looks truncated.\n'
        exit 1
        ;;
    transient_then_auth_on_3)
        cnt_file="${MOCK_COUNTER_FILE:-}"
        n=0
        [[ -f "$cnt_file" ]] && n=$(cat "$cnt_file")
        n=$((n + 1))
        [[ -n "$cnt_file" ]] && printf '%s' "$n" > "$cnt_file"
        if [[ "$*" == *"--cookies-from-browser"* ]]; then
            echo '[Merger] Merging formats into "/tmp/Recovered Clip.mp4"'
            exit 0
        fi
        if [[ "$n" -le 2 ]]; then
            echo 'ERROR: [youtube] t1: Read timed out'
            exit 1
        fi
        echo 'ERROR: [youtube] t1: playability status: LOGIN_REQUIRED'
        exit 1
        ;;
    drc_unmerged_fail)
        echo '[download] Downloading playlist: DRC List'
        echo '[download] Downloading item 1 of 2'
        echo '[download] Destination: /tmp/DRC Track.f399.mp4'
        echo '[download] 100% of 10.00MiB in 00:01 at 10.00MiB/s'
        echo '[download] Destination: /tmp/DRC Track.f251-drc.webm'
        echo '[download] 100% of 3.00MiB in 00:01 at 3.00MiB/s'
        echo 'ERROR: [youtube] d2: Video unavailable.'
        exit 1
        ;;
    title_keyword_transient_then_ok)
        cnt_file="${MOCK_COUNTER_FILE:-}"
        n=0
        [[ -f "$cnt_file" ]] && n=$(cat "$cnt_file")
        n=$((n + 1))
        [[ -n "$cnt_file" ]] && printf '%s' "$n" > "$cnt_file"
        if [[ "$n" -eq 1 ]]; then
            echo '[download] Destination: /tmp/My Private Video - Video Unavailable.f399.mp4'
            echo 'ERROR: unable to download video data: HTTP Error 503: Service Unavailable'
            exit 1
        fi
        echo '[Merger] Merging formats into "/tmp/My Private Video - Video Unavailable.mp4"'
        exit 0
        ;;
    reddit_auth_then_ok)
        if [[ "$*" == *"--cookies-from-browser"* ]]; then
            echo '[Merger] Merging formats into "/tmp/Reddit Clip.mp4"'
            exit 0
        fi
        echo 'ERROR: [Reddit] r123: Account authentication is required. Use --cookies-from-browser or --cookies for the authentication.'
        exit 1
        ;;
    drm_error)
        echo 'ERROR: [DRM] The requested site is known to use DRM protection. It will NOT be supported.'
        exit 1
        ;;
    format_unavailable)
        echo 'ERROR: [generic] clip1: Requested format is not available. Use --list-formats for a list of available formats'
        exit 1
        ;;
    no_audio_track)
        echo 'ERROR: Postprocessing: WARNING: unable to obtain file audio codec with ffprobe'
        exit 1
        ;;
    already_downloaded)
        echo '[download] /tmp/Existing Clip.mp4 has already been downloaded'
        exit 0
        ;;
    playlist_all_archived)
        echo '[download] Downloading playlist: Saved Mix'
        echo '[download] item1: has already been recorded in the archive'
        echo '[download] item2: has already been recorded in the archive'
        exit 0
        ;;
    http_403_generic)
        echo '[download] Destination: /tmp/Blocked Clip.f401.mp4'
        echo 'ERROR: unable to download video data: HTTP Error 403: Forbidden'
        exit 1
        ;;
    bot_auth_error)
        echo "ERROR: [youtube] bot1: Sign in to confirm you're not a bot."
        exit 1
        ;;
    diagnostic_error)
        printf '%s\n' "$MOCK_DIAGNOSTIC"
        exit 1
        ;;
    cookie_file_ok|cookie_file_auth_failure)
        args=("$@")
        cookie_path=""
        for (( i=0; i<${#args[@]}; i++ )); do
            case "${args[i]}" in
                --cookies) cookie_path="${args[i+1]}" ;;
                --cookies-from-browser|--no-cookies) exit 2 ;;
            esac
        done
        [[ "$cookie_path" != "$MR_ROBOTO_COOKIE_FILE" && -r "$cookie_path" ]] || exit 2
        [[ "$(stat -c %a "$cookie_path")" == 600 ]] || exit 2
        grep -q 'fixture-cookie-value' "$cookie_path" || exit 2
        printf 'simulated yt-dlp writeback\n' > "$cookie_path"
        if [[ "$MOCK_SCENARIO" == cookie_file_auth_failure ]]; then
            echo 'ERROR: [youtube] abc123: LOGIN_REQUIRED.'
            exit 1
        fi
        echo '[Merger] Merging formats into "/tmp/Authenticated Clip.mp4"'
        exit 0
        ;;
esac
EOF
    chmod +x "$dir/bin/$TEST_ARCH/yt-dlp"

    printf '%s' "$dir"
}

echo "Running roboto.sh test suite..."

# 1. Syntax check
bash -n "$ROBOTO"
assert_eq "bash -n syntax check" "0" "$?"

# 2. Invalid URL (including trailing spaces that previously passed unanchored regex)
sb=$(make_sandbox t_invalid_url)
set +e
out=$(MR_ROBOTO_HOME="$sb" bash "$ROBOTO" "https://example.com/watch trailing garbage" high "$sb/out" 2>&1)
rc=$?
set -e
assert_eq "rejects URL containing spaces" "1" "$rc"
assert_contains "prints invalid URL error" "Invalid URL" "$out"

set +e
MR_ROBOTO_HOME="$sb" bash "$ROBOTO" "https://example.com/data:text/html,x" high "$sb/out" >/dev/null 2>&1
rc=$?
set -e
assert_eq "rejects data: smuggled URL" "1" "$rc"

# 3. Unknown profile rejected early without leaving session.json
sb=$(make_sandbox t_bad_profile)
set +e
out=$(MR_ROBOTO_HOME="$sb" bash "$ROBOTO" "https://example.com/watch?v=1" nonexistent "$sb/out" 2>&1)
rc=$?
set -e
assert_eq "rejects unknown profile" "1" "$rc"
assert_contains "prints unknown profile error" "Unknown profile" "$out"
assert_eq "no session.json left after bad profile" "0" "$([[ -f "$sb/state/session.json" ]] && echo 1 || echo 0)"

# 4. Single video happy path: real title in history, state cleared, cache clean
sb=$(make_sandbox t_single_ok)
args_log="$sb/args.log"
MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="single_ok" MOCK_ARGS_LOG="$args_log" \
    bash "$ROBOTO" "https://youtube.com/watch?v=abc123" high "$sb/out" >/dev/null
title=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))[0]["title"])' "$sb/state/download_history.json")
assert_eq "saves real video title (not folder name)" "My Cool Video" "$title"
assert_eq "clears session.json on success" "0" "$([[ -f "$sb/state/session.json" ]] && echo 1 || echo 0)"
assert_eq "cleans up cache/ytdlp_out.* temp files" "0" "$(find "$sb/cache" -name 'ytdlp_out.*' | wc -l)"
args_txt=$(cat "$args_log")
assert_contains "passes -- before URL" "-- https://youtube.com/watch?v=abc123" "$args_txt"

# 5. Pure /playlist?list= uses --yes-playlist and --download-archive; mixed watch?v=&list= defaults to --no-playlist
sb=$(make_sandbox t_playlist_flags)
args_log="$sb/args.log"
MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="single_ok" MOCK_ARGS_LOG="$args_log" \
    bash "$ROBOTO" "https://youtube.com/playlist?list=PL12345" high "$sb/out" >/dev/null
args_txt=$(cat "$args_log")
assert_contains "pure /playlist?list= uses --yes-playlist" "--yes-playlist" "$args_txt"
assert_contains "playlist uses --download-archive" "--download-archive" "$args_txt"

: > "$args_log"
MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="single_ok" MOCK_ARGS_LOG="$args_log" \
    bash "$ROBOTO" "https://youtube.com/watch?v=abc&list=PL12345" high "$sb/out" >/dev/null
args_txt=$(cat "$args_log")
assert_contains "watch?v=&list= defaults to --no-playlist in headless" "--no-playlist" "$args_txt"

# 6. Playlist partial success: exits 0, logs yt-dlp error, records partial history
sb=$(make_sandbox t_playlist_partial)
MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="playlist_partial" \
    bash "$ROBOTO" "https://youtube.com/playlist?list=PLpartial" high "$sb/out" >/dev/null
rc=$?
assert_eq "playlist partial success returns 0" "0" "$rc"
hist_info=$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1]))[0]; print(d["title"]+"|"+d["status"])' "$sb/state/download_history.json")
assert_eq "records playlist title and partial status" "Playlist: Anime Fights|partial" "$hist_info"
log_content=$(cat "$sb"/logs/session_*.log)
assert_contains "writes yt-dlp ERROR line to session log" "AvYaU6R6ssQ: Video unavailable" "$log_content"
assert_eq "clears session.json after partial playlist" "0" "$([[ -f "$sb/state/session.json" ]] && echo 1 || echo 0)"

# 7. Auth failure with MR_ROBOTO_COOKIES=yes succeeds on retry with cookies
sb=$(make_sandbox t_auth_ok)
args_log="$sb/args.log"
MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="auth_then_ok" MOCK_ARGS_LOG="$args_log" \
    MR_ROBOTO_COOKIES="yes" MR_ROBOTO_COOKIE_BROWSER="firefox" \
    bash "$ROBOTO" "https://youtube.com/watch?v=age1" high "$sb/out" >/dev/null
attempts=$(wc -l < "$args_log")
assert_eq "auth retry succeeds in 2 attempts" "2" "$attempts"
assert_contains "second attempt passes firefox cookies" "--cookies-from-browser firefox" "$(tail -n 1 "$args_log")"

# 8. Auth failure that persists with cookies stops after 2 attempts (no 3rd duplicate retry)
sb=$(make_sandbox t_auth_fail)
args_log="$sb/args.log"
set +e
MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="auth_always_fail" MOCK_ARGS_LOG="$args_log" \
    MR_ROBOTO_COOKIES="yes" MR_ROBOTO_COOKIE_BROWSER="firefox" \
    bash "$ROBOTO" "https://youtube.com/watch?v=priv1" high "$sb/out" >/dev/null 2>&1
rc=$?
set -e
assert_eq "persistent cookie auth failure exits 1" "1" "$rc"
assert_eq "does not retry a 3rd time after cookie auth fails" "2" "$(wc -l < "$args_log")"
assert_eq "preserves session.json after failed cookie auth" "1" "$([[ -f "$sb/state/session.json" ]] && echo 1 || echo 0)"

# 9. Non-retryable single-video failure stops on attempt 1 and logs error
sb=$(make_sandbox t_non_retry)
args_log="$sb/args.log"
set +e
MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="non_retryable" MOCK_ARGS_LOG="$args_log" \
    bash "$ROBOTO" "https://youtube.com/watch?v=bad" high "$sb/out" >/dev/null 2>&1
rc=$?
set -e
assert_eq "non-retryable error exits 1" "1" "$rc"
assert_eq "non-retryable stops on attempt 1" "1" "$(wc -l < "$args_log")"
assert_contains "logs non-retryable yt-dlp error" "Incomplete YouTube ID" "$(cat "$sb"/logs/session_*.log)"

# 10. Downloading 0 items treated as failure
sb=$(make_sandbox t_zero_items)
set +e
MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="zero_items" \
    bash "$ROBOTO" "https://youtube.com/watch?v=empty" high "$sb/out" >/dev/null 2>&1
rc=$?
set -e
assert_eq "0 items with exit 0 fails" "1" "$rc"
assert_eq "0 items does not write download_history.json" "0" "$([[ -f "$sb/state/download_history.json" ]] && echo 1 || echo 0)"

# 11. Interactive mode survives a failed download without crashing under set -e
sb=$(make_sandbox t_interactive_survives)
out=$(printf '2\nhttps://youtube.com/watch?v=bad\n%s\nN\n' "$sb/out" | \
    MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="non_retryable" bash "$ROBOTO" 2>&1)
rc=$?
assert_eq "interactive mode exits cleanly after failed download" "0" "$rc"
assert_contains "interactive mode reaches Goodbye after failed download" "Goodbye." "$out"

# 12. Lockfile blocks concurrent second instance
sb=$(make_sandbox t_lock)
MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="slow_lock" \
    bash "$ROBOTO" "https://youtube.com/watch?v=lock1" high "$sb/out" >/dev/null 2>&1 &
bg_pid=$!
sleep 0.4
set +e
lock_out=$(MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="single_ok" \
    bash "$ROBOTO" "https://youtube.com/watch?v=lock2" high "$sb/out" 2>&1)
lock_rc=$?
set -e
wait "$bg_pid"
assert_eq "second concurrent instance rejected" "1" "$lock_rc"
assert_contains "lock error mentions already running" "already running" "$lock_out"

# 13. SIGINT preserves session.json and cleans up cache/ytdlp_out.*
sb=$(make_sandbox t_sigint)
sig_rc=$(python3 - "$ROBOTO" "$sb" <<'PYEOF'
import os, signal, subprocess, sys, time

roboto, sb = sys.argv[1], sys.argv[2]
env = os.environ.copy()
env["MR_ROBOTO_HOME"] = sb
env["MOCK_SCENARIO"] = "slow_lock"

def reset_signals():
    signal.signal(signal.SIGINT, signal.SIG_DFL)
    os.setsid()

p = subprocess.Popen(
    ["bash", roboto, "https://youtube.com/watch?v=sigint1", "high", f"{sb}/out"],
    env=env,
    stdout=subprocess.DEVNULL,
    stderr=subprocess.DEVNULL,
    preexec_fn=reset_signals,
)
# Wait until yt-dlp temp capture file appears, then send terminal-style SIGINT to the process group.
deadline = time.time() + 5
while time.time() < deadline:
    cache_dir = os.path.join(sb, "cache")
    if os.path.isdir(cache_dir) and any(n.startswith("ytdlp_out.") for n in os.listdir(cache_dir)):
        break
    time.sleep(0.05)

os.killpg(p.pid, signal.SIGINT)
print(p.wait())
PYEOF
)
assert_eq "SIGINT exits 130" "130" "$sig_rc"
assert_eq "SIGINT preserves session.json" "1" "$([[ -f "$sb/state/session.json" ]] && echo 1 || echo 0)"
assert_eq "SIGINT cleans up cache/ytdlp_out.*" "0" "$(find "$sb/cache" -name 'ytdlp_out.*' | wc -l)"

# 14. SIGTERM exits 143, preserves session.json, and cleans up cache/ytdlp_out.*
sb=$(make_sandbox t_sigterm)
term_rc=$(python3 - "$ROBOTO" "$sb" <<'PYEOF'
import os, signal, subprocess, sys, time

roboto, sb = sys.argv[1], sys.argv[2]
env = os.environ.copy()
env["MR_ROBOTO_HOME"] = sb
env["MOCK_SCENARIO"] = "slow_lock"

p = subprocess.Popen(
    ["bash", roboto, "https://youtube.com/watch?v=sigterm1", "high", f"{sb}/out"],
    env=env,
    stdout=subprocess.DEVNULL,
    stderr=subprocess.DEVNULL,
    start_new_session=True,
)
deadline = time.time() + 5
while time.time() < deadline:
    cache_dir = os.path.join(sb, "cache")
    if os.path.isdir(cache_dir) and any(n.startswith("ytdlp_out.") for n in os.listdir(cache_dir)):
        break
    time.sleep(0.05)

os.kill(p.pid, signal.SIGTERM)
print(p.wait())
PYEOF
)
assert_eq "SIGTERM exits 143" "143" "$term_rc"
assert_eq "SIGTERM preserves session.json" "1" "$([[ -f "$sb/state/session.json" ]] && echo 1 || echo 0)"
assert_eq "SIGTERM cleans up cache/ytdlp_out.*" "0" "$(find "$sb/cache" -name 'ytdlp_out.*' | wc -l)"

# 15. URL validation edge cases & playlist detection rules
sb=$(make_sandbox t_url_rules)
args_log="$sb/args.log"
MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="single_ok" MOCK_ARGS_LOG="$args_log" \
    bash "$ROBOTO" "https://example.com/wiki/Metadata:Overview" high "$sb/out" >/dev/null
assert_eq "allows metadata: in valid URL path" "0" "$?"

set +e
MR_ROBOTO_HOME="$sb" bash "$ROBOTO" "https://example.com/JAVASCRIPT:alert(1)" high "$sb/out" >/dev/null 2>&1
rc=$?
set -e
assert_eq "rejects uppercase JAVASCRIPT: URL" "1" "$rc"

: > "$args_log"
MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="single_ok" MOCK_ARGS_LOG="$args_log" \
    bash "$ROBOTO" "https://example.com/video?blacklist=1" high "$sb/out" >/dev/null
assert_contains "blacklist= param is not treated as playlist" "--no-playlist" "$(cat "$args_log")"

: > "$args_log"
MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="single_ok" MOCK_ARGS_LOG="$args_log" \
    bash "$ROBOTO" "https://youtube.com/shorts/abc123?list=PLshort" high "$sb/out" >/dev/null
assert_contains "/shorts/ with list= defaults to --no-playlist in headless" "--no-playlist" "$(cat "$args_log")"

: > "$args_log"
MR_ROBOTO_HOME="$sb" MR_ROBOTO_PLAYLIST="yes" MOCK_SCENARIO="single_ok" MOCK_ARGS_LOG="$args_log" \
    bash "$ROBOTO" "https://youtube.com/watch?v=abc&list=PLopt" high "$sb/out" >/dev/null
assert_contains "MR_ROBOTO_PLAYLIST=yes enables --yes-playlist on watch?v=&list=" "--yes-playlist" "$(cat "$args_log")"

# 16. Audio-only completion counting (no double counting, failure before ExtractAudio does not count)
sb=$(make_sandbox t_audio_count)
MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="audio_mp3_ok" \
    bash "$ROBOTO" "https://youtube.com/watch?v=aud1" audio-mp3 "$sb/out" >/dev/null
assert_eq "audio-mp3 saves extracted title" "Track One" "$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))[0]["title"])' "$sb/state/download_history.json")"

MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="audio_opus_noconv" \
    bash "$ROBOTO" "https://youtube.com/watch?v=aud2" audio-opus "$sb/out" >/dev/null
assert_eq "audio-opus already-in-format saves title" "Opus Track" "$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))[1]["title"])' "$sb/state/download_history.json")"

set +e
MR_ROBOTO_HOME="$sb" MR_ROBOTO_RETRY_DELAY=0 MOCK_SCENARIO="audio_fail_mid" \
    bash "$ROBOTO" "https://youtube.com/watch?v=aud3" audio-mp3 "$sb/out" >/dev/null 2>&1
rc=$?
set -e
assert_eq "audio failure before ExtractAudio fails" "1" "$rc"

# 17. Single-stream mid-download failure triggers retries and preserves session.json after 3 attempts
sb=$(make_sandbox t_single_stream_fail)
args_log="$sb/args.log"
set +e
MR_ROBOTO_HOME="$sb" MR_ROBOTO_RETRY_DELAY=0 MOCK_SCENARIO="single_stream_mid_fail" MOCK_ARGS_LOG="$args_log" \
    bash "$ROBOTO" "https://youtube.com/playlist?list=PLmidfail" high "$sb/out" >/dev/null 2>&1
rc=$?
set -e
assert_eq "mid-stream playlist failure exits 1" "1" "$rc"
assert_eq "mid-stream playlist failure retries all 3 attempts" "3" "$(wc -l < "$args_log")"
assert_eq "transient retry exhaustion preserves session.json" "1" "$([[ -f "$sb/state/session.json" ]] && echo 1 || echo 0)"

# 18. Playlist transient error after item 1 retries instead of misreporting partial success
sb=$(make_sandbox t_pl_transient)
cnt_file="$sb/cnt"
MR_ROBOTO_HOME="$sb" MR_ROBOTO_RETRY_DELAY=0 MOCK_COUNTER_FILE="$cnt_file" MOCK_SCENARIO="playlist_transient_then_ok" \
    bash "$ROBOTO" "https://youtube.com/playlist?list=PLretry" high "$sb/out" >/dev/null
assert_eq "playlist retries after transient failure and succeeds on attempt 2" "2" "$(cat "$cnt_file")"
assert_eq "playlist completes cleanly on retry" "completed" "$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))[0]["status"])' "$sb/state/download_history.json")"

# 19. Playlist bot verification stops without trying browser cookies and can resume
sb=$(make_sandbox t_pl_bot)
args_log="$sb/args.log"
rc=0
out=$(MR_ROBOTO_HOME="$sb" MR_ROBOTO_COOKIES="yes" MR_ROBOTO_COOKIE_BROWSER="brave:/tmp/b" \
    MOCK_SCENARIO="playlist_bot_check" MOCK_ARGS_LOG="$args_log" \
    bash "$ROBOTO" "https://youtube.com/playlist?list=PLbot" high "$sb/out" 2>&1) || rc=$?
assert_eq "playlist bot-check exits 1" "1" "$rc"
assert_eq "playlist bot-check stops after one attempt" "1" "$(wc -l < "$args_log")"
assert_eq "playlist bot-check does not use browser cookies" "0" "$(grep -c -- '--cookies-from-browser' "$args_log" || true)"
assert_contains "desktop reports bot verification distinctly" "site requested bot verification" "$out"
assert_eq "playlist bot-check preserves resume state" "1" "$([[ -f "$sb/state/session.json" ]] && echo 1 || echo 0)"
assert_eq "playlist bot-check preserves archived items" "youtube item1" "$(cat "$sb"/state/archives/*.txt)"

# 20. Normalized playlist archive path stability across &si= and watch?v=&list=
sb=$(make_sandbox t_archive_norm)
args_log="$sb/args.log"
MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="single_ok" MOCK_ARGS_LOG="$args_log" \
    bash "$ROBOTO" "https://youtube.com/playlist?list=PLsame&si=AAA" high "$sb/out" >/dev/null
MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="single_ok" MOCK_ARGS_LOG="$args_log" \
    bash "$ROBOTO" "https://www.youtube.com/playlist?list=PLsame&si=BBB" high "$sb/out" >/dev/null
MR_ROBOTO_HOME="$sb" MR_ROBOTO_PLAYLIST="yes" MOCK_SCENARIO="single_ok" MOCK_ARGS_LOG="$args_log" \
    bash "$ROBOTO" "https://youtube.com/watch?v=vid1&list=PLsame" high "$sb/out" >/dev/null
arch_count=$(python3 -c '
import re, sys
lines = open(sys.argv[1]).read().splitlines()
paths = {re.search(r"--download-archive\s+(\S+)", l).group(1) for l in lines}
print(len(paths))
' "$args_log")
assert_eq "all playlist URL variants share 1 normalized archive file" "1" "$arch_count"

# 21. Active browser cookie auto-detection picks Brave profile when Firefox has no profile
sb=$(make_sandbox t_browser_detect)
fake_home="$sb/fakehome"
mkdir -p "$fake_home/.config/BraveSoftware/Brave-Browser/Default/Network" "$sb/fakebin"
touch "$fake_home/.config/BraveSoftware/Brave-Browser/Default/Network/Cookies"
cat > "$sb/fakebin/firefox" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "$sb/fakebin/firefox"
args_log="$sb/args.log"
HOME="$fake_home" PATH="$sb/fakebin:$PATH" MR_ROBOTO_HOME="$sb" MR_ROBOTO_COOKIES="yes" \
    MOCK_SCENARIO="auth_then_ok" MOCK_ARGS_LOG="$args_log" \
    bash "$ROBOTO" "https://youtube.com/watch?v=br1" high "$sb/out" >/dev/null
assert_contains "auto-detects active Brave profile over unused Firefox binary" \
    "--cookies-from-browser brave:$fake_home/.config/BraveSoftware/Brave-Browser/Default" "$(tail -n 1 "$args_log")"

# 22. JS runtime auto-detection picks node when deno is absent (isolated from host /usr/bin/deno)
sb=$(make_sandbox t_js_runtime)
rm -f "$sb/bin/$TEST_ARCH/deno"
mkdir -p "$sb/jsbin" "$sb/sysbin" "$sb/emptyhome"
for cmd in awk bash cat date dirname env find flock mkdir mktemp python3 rm sleep tee uname; do
    cmd_path=$(command -v "$cmd" 2>/dev/null || true)
    [[ -n "$cmd_path" ]] && ln -s "$cmd_path" "$sb/sysbin/$cmd"
done
cat > "$sb/jsbin/node" <<'EOF'
#!/usr/bin/env bash
echo "v22.0.0"
EOF
chmod +x "$sb/jsbin/node"
args_log="$sb/args.log"
HOME="$sb/emptyhome" PATH="$sb/jsbin:$sb/sysbin" MR_ROBOTO_HOME="$sb" \
    MOCK_SCENARIO="single_ok" MOCK_ARGS_LOG="$args_log" \
    bash "$ROBOTO" "https://youtube.com/watch?v=js1" high "$sb/out" >/dev/null
assert_contains "auto-detects node JS runtime and passes --js-runtimes" "--js-runtimes node:$sb/jsbin/node" "$(cat "$args_log")"

# 23. check_resume restores downloadDir & playlistMode, skips live PID, discards stale (>2h) state
sb=$(make_sandbox t_resume)
mkdir -p "$sb/state" "$sb/custom_dir"
args_log="$sb/args.log"
python3 - "$sb/state/session.json" "$sb/custom_dir" <<'PYEOF'
import json, sys
from datetime import datetime, timezone
with open(sys.argv[1], "w") as f:
    json.dump({
        "url": "https://youtube.com/watch?v=res1&list=PLres",
        "profile": "high",
        "downloadDir": sys.argv[2],
        "playlistMode": "yes",
        "status": "in_progress",
        "timestamp": datetime.now(timezone.utc).isoformat(),
        "pid": 9999999,
    }, f)
PYEOF
printf 'Y\nQ\n' | MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="single_ok" MOCK_ARGS_LOG="$args_log" bash "$ROBOTO" >/dev/null
assert_contains "check_resume restores playlistMode=yes" "--yes-playlist" "$(cat "$args_log")"
assert_contains "check_resume restores custom downloadDir" "--output $sb/custom_dir/" "$(cat "$args_log")"

# Stale (>2h) state discarded without prompting
python3 - "$sb/state/session.json" "$sb/custom_dir" <<'PYEOF'
import json, sys
from datetime import datetime, timezone, timedelta
with open(sys.argv[1], "w") as f:
    json.dump({
        "url": "https://youtube.com/watch?v=stale1",
        "profile": "high",
        "downloadDir": sys.argv[2],
        "playlistMode": "no",
        "status": "in_progress",
        "timestamp": (datetime.now(timezone.utc) - timedelta(hours=3)).isoformat(),
        "pid": 9999999,
    }, f)
PYEOF
out=$(printf 'Q\n' | MR_ROBOTO_HOME="$sb" bash "$ROBOTO" 2>&1)
assert_eq "stale session.json discarded automatically" "0" "$([[ -f "$sb/state/session.json" ]] && echo 1 || echo 0)"

# Live PID skips resume prompt
sleep 3 &
live_pid=$!
python3 - "$sb/state/session.json" "$sb/custom_dir" "$live_pid" <<'PYEOF'
import json, sys
from datetime import datetime, timezone
with open(sys.argv[1], "w") as f:
    json.dump({
        "url": "https://youtube.com/watch?v=live1",
        "profile": "high",
        "downloadDir": sys.argv[2],
        "playlistMode": "no",
        "status": "in_progress",
        "timestamp": datetime.now(timezone.utc).isoformat(),
        "pid": int(sys.argv[3]),
    }, f)
PYEOF
out=$(printf 'Q\n' | MR_ROBOTO_HOME="$sb" bash "$ROBOTO" 2>&1)
wait "$live_pid" || true
assert_eq "live PID skips resume without deleting session.json" "1" "$([[ -f "$sb/state/session.json" ]] && echo 1 || echo 0)"
assert_eq "live PID does not show Interrupted prompt" "0" "$([[ "$out" == *"Interrupted download detected"* ]] && echo 1 || echo 0)"

# 24. Interactive EOF exits cleanly and URL with internal space is rejected
sb=$(make_sandbox t_interactive_eof_space)
out=$(printf '2\nhttps://example.com/watch bad\n' | MR_ROBOTO_HOME="$sb" bash "$ROBOTO" 2>&1)
rc=$?
assert_eq "interactive EOF exits 0 cleanly" "0" "$rc"
assert_contains "interactive URL with internal space rejected" "Invalid URL" "$out"

# 25. ANSI-colored ERROR output is stripped and logged cleanly
sb=$(make_sandbox t_ansi)
set +e
MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="ansi_non_retryable" \
    bash "$ROBOTO" "https://youtube.com/watch?v=badid" high "$sb/out" >/dev/null 2>&1
rc=$?
set -e
assert_eq "ANSI non-retryable error exits 1" "1" "$rc"
assert_contains "logs clean ERROR line without ANSI codes" "ERROR: [youtube] badid: Incomplete YouTube ID" "$(cat "$sb"/logs/session_*.log)"

# 26. Auth failure on final attempt (attempt 3) still executes the cookie retry
sb=$(make_sandbox t_auth_attempt3)
args_log="$sb/args.log"
cnt_file="$sb/cnt"
MR_ROBOTO_HOME="$sb" MR_ROBOTO_RETRY_DELAY=0 MR_ROBOTO_COOKIES="yes" MR_ROBOTO_COOKIE_BROWSER="firefox" \
    MOCK_COUNTER_FILE="$cnt_file" MOCK_SCENARIO="transient_then_auth_on_3" MOCK_ARGS_LOG="$args_log" \
    bash "$ROBOTO" "https://youtube.com/watch?v=auth3" high "$sb/out" >/dev/null
rc=$?
assert_eq "auth failure on attempt 3 recovers on attempt 4 with cookies" "0" "$rc"
assert_eq "runs 4th attempt after attempt 3 auth escalation" "4" "$(wc -l < "$args_log")"
assert_contains "4th attempt passes firefox cookies" "--cookies-from-browser firefox" "$(tail -n 1 "$args_log")"

# 27. Non-numeric format IDs (e.g. .f251-drc.webm) are not counted as completed single-stream files
sb=$(make_sandbox t_drc_fmt)
set +e
MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="drc_unmerged_fail" \
    bash "$ROBOTO" "https://youtube.com/playlist?list=PLdrc" high "$sb/out" >/dev/null 2>&1
rc=$?
set -e
assert_eq "unmerged .f251-drc stream is not counted as partial completion" "1" "$rc"

# 28. Video titles containing auth/unavailable phrases do not hijack transient error retries
sb=$(make_sandbox t_title_keywords)
cnt_file="$sb/cnt"
MR_ROBOTO_HOME="$sb" MR_ROBOTO_RETRY_DELAY=0 MOCK_COUNTER_FILE="$cnt_file" \
    MOCK_SCENARIO="title_keyword_transient_then_ok" \
    bash "$ROBOTO" "https://youtube.com/watch?v=kw1" high "$sb/out" >/dev/null
rc=$?
assert_eq "transient error retries despite auth/unavailable keywords in video title" "0" "$rc"
assert_eq "title-keyword transient scenario succeeded on attempt 2" "2" "$(cat "$cnt_file")"

# 29. Browser cookie detection ignores stray Cookies files nested past <profile>/Network
sb=$(make_sandbox t_browser_depth)
fake_home="$sb/fakehome"
mkdir -p "$fake_home/.config/BraveSoftware/Brave-Browser/Default/Network" \
         "$fake_home/.config/BraveSoftware/Brave-Browser/Default/IndexedDB/ext"
touch -t 202601010000 "$fake_home/.config/BraveSoftware/Brave-Browser/Default/Network/Cookies"
touch "$fake_home/.config/BraveSoftware/Brave-Browser/Default/IndexedDB/ext/Cookies"
args_log="$sb/args.log"
HOME="$fake_home" MR_ROBOTO_HOME="$sb" MR_ROBOTO_COOKIES="yes" \
    MOCK_SCENARIO="auth_then_ok" MOCK_ARGS_LOG="$args_log" \
    bash "$ROBOTO" "https://youtube.com/watch?v=depth1" high "$sb/out" >/dev/null
assert_contains "ignores nested non-Network Cookies file and selects profile dir" \
    "--cookies-from-browser brave:$fake_home/.config/BraveSoftware/Brave-Browser/Default" "$(tail -n 1 "$args_log")"

# 30. CLI flags: --help, -h, --version, -V, unknown option, and --help while locked
sb=$(make_sandbox t_cli_flags)
help_out=$(MR_ROBOTO_HOME="$sb" bash "$ROBOTO" --help 2>&1)
assert_eq "--help exits 0" "0" "$?"
assert_contains "--help shows usage" "Usage:" "$help_out"
assert_contains "--help documents --open" "--open" "$help_out"

short_help=$(MR_ROBOTO_HOME="$sb" bash "$ROBOTO" -h 2>&1)
assert_eq "-h exits 0" "0" "$?"
assert_contains "-h shows usage" "Usage:" "$short_help"

ver_out=$(MR_ROBOTO_HOME="$sb" bash "$ROBOTO" --version 2>&1)
assert_eq "--version exits 0" "0" "$?"
assert_contains "--version prints Mr. Roboto version" "Mr. Roboto v" "$ver_out"

set +e
bad_flag_out=$(MR_ROBOTO_HOME="$sb" bash "$ROBOTO" --unknown-flag 2>&1)
bad_flag_rc=$?
set -e
assert_eq "unknown flag exits 1" "1" "$bad_flag_rc"
assert_contains "unknown flag prints error and help hint" "Unknown option: --unknown-flag" "$bad_flag_out"

# --help works even while another instance holds the lock
MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="slow_lock" \
    bash "$ROBOTO" "https://youtube.com/watch?v=lockhelp" high "$sb/out" >/dev/null 2>&1 &
bg_pid=$!
sleep 0.3
help_locked=$(MR_ROBOTO_HOME="$sb" bash "$ROBOTO" --help 2>&1)
help_locked_rc=$?
wait "$bg_pid"
assert_eq "--help succeeds while another instance holds lock" "0" "$help_locked_rc"
assert_contains "--help output intact while locked" "Usage:" "$help_locked"

# 31. Interactive quit/back/EOF behavior (no stray ./q dir, resume Q preserves session.json)
sb=$(make_sandbox t_exit_prompts)
out=$(printf 'exit\n' | MR_ROBOTO_HOME="$sb" bash "$ROBOTO" 2>&1)
assert_eq "typing 'exit' at main menu exits 0" "0" "$?"
assert_contains "typing 'exit' prints Goodbye" "Goodbye." "$out"

out=$(printf '2\nq\n' | MR_ROBOTO_HOME="$sb" bash "$ROBOTO" 2>&1)
assert_eq "typing 'q' at URL prompt exits 0" "0" "$?"
assert_contains "typing 'q' at URL prompt prints Goodbye" "Goodbye." "$out"

mkdir -p "$sb/cwd"
args_log="$sb/args.log"
out=$(cd "$sb/cwd" && printf '2\nhttps://youtube.com/watch?v=qpath\nq\n' | \
    MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="single_ok" MOCK_ARGS_LOG="$args_log" bash "$ROBOTO" 2>&1)
assert_eq "typing 'q' at Path prompt exits 0" "0" "$?"
assert_eq "typing 'q' at Path prompt does not create ./q" "0" "$([[ -d "$sb/cwd/q" ]] && echo 1 || echo 0)"
assert_eq "typing 'q' at Path prompt does not start download" "0" "$([[ -f "$args_log" ]] && echo 1 || echo 0)"

out=$(printf '2\nhttps://youtube.com/watch?v=eofpath\n' | \
    MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="single_ok" MOCK_ARGS_LOG="$args_log" bash "$ROBOTO" 2>&1)
assert_eq "EOF at Path prompt exits 0" "0" "$?"
assert_eq "EOF at Path prompt does not start download" "0" "$([[ -f "$args_log" ]] && echo 1 || echo 0)"

# Typing Q at resume prompt exits cleanly and keeps session.json intact
mkdir -p "$sb/state"
python3 - "$sb/state/session.json" "$sb/out" <<'PYEOF'
import json, sys
from datetime import datetime, timezone
with open(sys.argv[1], "w") as f:
    json.dump({
        "url": "https://youtube.com/watch?v=keepres",
        "profile": "high",
        "downloadDir": sys.argv[2],
        "playlistMode": "no",
        "status": "in_progress",
        "timestamp": datetime.now(timezone.utc).isoformat(),
        "pid": 9999999,
    }, f)
PYEOF
out=$(printf 'Q\n' | MR_ROBOTO_HOME="$sb" bash "$ROBOTO" 2>&1)
assert_eq "typing Q at resume prompt exits 0" "0" "$?"
assert_eq "typing Q at resume prompt preserves session.json" "1" "$([[ -f "$sb/state/session.json" ]] && echo 1 || echo 0)"
assert_contains "typing Q at resume prompt prints Goodbye" "Goodbye." "$out"

# 32. SIGINT terminates even a SIGINT-ignoring child and cleans up cache/ytdlp_pipe.*
sb=$(make_sandbox t_sigint_stubborn)
sig_rc=$(python3 - "$ROBOTO" "$sb" <<'PYEOF'
import os, signal, subprocess, sys, time

roboto, sb = sys.argv[1], sys.argv[2]
env = os.environ.copy()
env["MR_ROBOTO_HOME"] = sb
env["MOCK_SCENARIO"] = "ignore_sigint"

def reset_signals():
    signal.signal(signal.SIGINT, signal.SIG_DFL)
    os.setsid()

p = subprocess.Popen(
    ["bash", roboto, "https://youtube.com/watch?v=stubborn1", "high", f"{sb}/out"],
    env=env,
    stdout=subprocess.DEVNULL,
    stderr=subprocess.DEVNULL,
    preexec_fn=reset_signals,
)
deadline = time.time() + 5
while time.time() < deadline:
    cache_dir = os.path.join(sb, "cache")
    if os.path.isdir(cache_dir) and any(n.startswith("ytdlp_pipe.") for n in os.listdir(cache_dir)):
        break
    time.sleep(0.05)

time.sleep(0.15)
os.killpg(p.pid, signal.SIGINT)
print(p.wait(timeout=5))
PYEOF
)
assert_eq "SIGINT kills stubborn SIGINT-ignoring child and exits 130" "130" "$sig_rc"
assert_eq "SIGINT cleans up cache/ytdlp_pipe.*" "0" "$(find "$sb/cache" -name 'ytdlp_pipe.*' | wc -l)"
assert_eq "SIGINT cleans up cache/ytdlp_out.*" "0" "$(find "$sb/cache" -name 'ytdlp_out.*' | wc -l)"

# 33. xdg-user-dir returning $HOME falls back to $HOME/Videos instead of $HOME
sb=$(make_sandbox t_xdg_home)
mkdir -p "$sb/fakehome" "$sb/xdgbin"
cat > "$sb/xdgbin/xdg-user-dir" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$HOME"
EOF
chmod +x "$sb/xdgbin/xdg-user-dir"
args_log="$sb/args.log"
HOME="$sb/fakehome" PATH="$sb/xdgbin:$PATH" MR_ROBOTO_HOME="$sb" \
    MOCK_SCENARIO="single_ok" MOCK_ARGS_LOG="$args_log" \
    bash "$ROBOTO" "https://youtube.com/watch?v=xdg1" high >/dev/null
assert_contains "xdg-user-dir returning HOME falls back to HOME/Videos" \
    "--output $sb/fakehome/Videos/" "$(cat "$args_log")"

# 34. File manager (--open, post-download [O]/[L], menu [8], history Location, lock FD 9 isolation)
sb=$(make_sandbox t_file_manager)
fm_log="$sb/fm.log"
fm_pid_file="$sb/fm.pid"
cat > "$sb/mock_fm" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$$" > "$MOCK_FM_PID_FILE"
printf 'FM:%s\n' "$*" >> "$MOCK_FM_LOG"
sleep 1.5
EOF
chmod +x "$sb/mock_fm"

# --open launches file manager detached WITHOUT holding roboto.lock FD 9
MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="single_ok" MR_ROBOTO_FILE_MANAGER="$sb/mock_fm" \
    MOCK_FM_LOG="$fm_log" MOCK_FM_PID_FILE="$fm_pid_file" \
    bash "$ROBOTO" --open "https://youtube.com/watch?v=fm1" high "$sb/out" >/dev/null
assert_eq "--open download exits 0" "0" "$?"
sleep 0.2
assert_contains "--open invokes file manager with output dir" "FM:$sb/out" "$(cat "$fm_log")"

# While detached mock_fm is still running (sleeping 1.5s), a second roboto run must NOT be blocked by lock
MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="single_ok" \
    bash "$ROBOTO" "https://youtube.com/watch?v=fm2" high "$sb/out" >/dev/null
assert_eq "detached file manager does not hold lock FD 9" "0" "$?"
if [[ -f "$fm_pid_file" ]]; then
    kill "$(cat "$fm_pid_file")" 2>/dev/null || true
fi

# Interactive post-download [O] (file manager) and [L] (switch to terminal shell at location)
shell_log="$sb/shell.log"
cat > "$sb/mock_shell" <<'EOF'
#!/usr/bin/env bash
printf 'SHELL_PWD:%s\n' "$PWD" >> "$MOCK_SHELL_LOG"
EOF
chmod +x "$sb/mock_shell"

: > "$fm_log"
out=$(printf '2\nhttps://youtube.com/watch?v=post1\n%s\nO\nL\nQ\n' "$sb/out" | \
    MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="single_ok" \
    MR_ROBOTO_FILE_MANAGER="$sb/mock_fm" MOCK_FM_LOG="$fm_log" MOCK_FM_PID_FILE="$fm_pid_file" \
    SHELL="$sb/mock_shell" MOCK_SHELL_LOG="$shell_log" \
    bash "$ROBOTO" 2>&1)
assert_eq "post-download [O] and [L] flow exits 0" "0" "$?"
sleep 0.2
assert_contains "post-download [O] opens output dir in file manager" "FM:$sb/out" "$(cat "$fm_log")"
assert_contains "post-download [L] switches shell PWD to output dir" "SHELL_PWD:$sb/out" "$(cat "$shell_log")"
if [[ -f "$fm_pid_file" ]]; then
    kill "$(cat "$fm_pid_file")" 2>/dev/null || true
fi

# Main menu [8] opens last download location from history in shell, and [7] prints Location without ANSI
: > "$shell_log"
out=$(printf '7\n8\n1\n2\nQ\n' | \
    MR_ROBOTO_HOME="$sb" SHELL="$sb/mock_shell" MOCK_SHELL_LOG="$shell_log" \
    bash "$ROBOTO" 2>&1)
assert_eq "menu [7] + [8] flow exits 0" "0" "$?"
assert_contains "history displays saved Location" "Location: $sb/out" "$out"
assert_contains "menu [8] switches shell to last history location" "SHELL_PWD:$sb/out" "$(cat "$shell_log")"

# 35. Portable Deno auto-bootstrap, graceful offline fallback, MR_ROBOTO_JS_RUNTIME=none, and --socket-timeout
sb=$(make_sandbox t_deno_bootstrap)
rm -f "$sb/bin/$TEST_ARCH/deno"
mkdir -p "$sb/curlbin" "$sb/sysbin" "$sb/emptyhome"
for cmd in awk bash cat chmod cp date dirname env find flock mkdir mkfifo mktemp mv python3 rm setsid sleep tee uname; do
    cmd_path=$(command -v "$cmd" 2>/dev/null || true)
    [[ -n "$cmd_path" ]] && ln -s "$cmd_path" "$sb/sysbin/$cmd"
done

deno_zip="$sb/mock_deno.zip"
python3 - "$deno_zip" <<'PYEOF'
import zipfile, sys
with zipfile.ZipFile(sys.argv[1], "w") as zf:
    zf.writestr("deno", "#!/usr/bin/env bash\necho 'deno 2.2.0-bootstrapped'\n")
PYEOF

cat > "$sb/curlbin/curl" <<'EOF'
#!/usr/bin/env bash
[[ "${MOCK_CURL_FAIL:-0}" == "1" ]] && exit 1
if [[ "$*" == *"-fsSLI"* && -n "${MOCK_DENO_LATEST_TAG:-}" ]]; then
    printf 'https://github.com/denoland/deno/releases/tag/%s' "$MOCK_DENO_LATEST_TAG"
    exit 0
fi
dest=""
while [[ $# -gt 0 ]]; do
    if [[ "$1" == "-o" ]]; then dest="$2"; shift 2; else shift; fi
done
[[ -n "${MOCK_CURL_DL_LOG:-}" ]] && printf '%s\n' "$dest" >> "$MOCK_CURL_DL_LOG"
cat "$MOCK_DENO_ZIP" > "$dest"
EOF
chmod +x "$sb/curlbin/curl"

args_log="$sb/args.log"
HOME="$sb/emptyhome" PATH="$sb/curlbin:$sb/sysbin" MR_ROBOTO_HOME="$sb" \
    MOCK_DENO_ZIP="$deno_zip" MOCK_SCENARIO="single_ok" MOCK_ARGS_LOG="$args_log" \
    bash "$ROBOTO" "https://youtube.com/watch?v=deno1" high "$sb/out" >/dev/null
assert_eq "auto-bootstraps bin/<arch>/deno from zip" "1" "$([[ -x "$sb/bin/$TEST_ARCH/deno" ]] && echo 1 || echo 0)"
assert_contains "passes bootstrapped deno to --js-runtimes" "--js-runtimes deno:$sb/bin/$TEST_ARCH/deno" "$(cat "$args_log")"
assert_contains "passes --socket-timeout 30 to yt-dlp" "--socket-timeout 30" "$(cat "$args_log")"
assert_eq "cleans up cache/deno.zip.* after bootstrap" "0" "$(find "$sb/cache" -name 'deno.zip.*' | wc -l)"

# Offline fallback when Deno download fails: degrades cleanly with WARN, download still succeeds
rm -f "$sb/bin/$TEST_ARCH/deno" "$sb/logs"/session_*.log
HOME="$sb/emptyhome" PATH="$sb/curlbin:$sb/sysbin" MR_ROBOTO_HOME="$sb" \
    MOCK_CURL_FAIL=1 MOCK_SCENARIO="single_ok" \
    bash "$ROBOTO" "https://youtube.com/watch?v=deno2" high "$sb/out" >/dev/null 2>&1
assert_eq "download still succeeds when Deno auto-install fails" "0" "$?"
log_txt=$(cat "$sb/logs"/session_*.log)
assert_contains "logs Deno download failure warning" "[WARN] Failed to download Deno archive" "$log_txt"
assert_contains "logs missing JS runtime warning on fallback" "[WARN] No JS runtime" "$log_txt"

# MR_ROBOTO_JS_RUNTIME=none skips bootstrap and suppresses false warning
rm -f "$sb/logs"/session_*.log
HOME="$sb/emptyhome" PATH="$sb/curlbin:$sb/sysbin" MR_ROBOTO_HOME="$sb" \
    MR_ROBOTO_JS_RUNTIME="none" MOCK_CURL_FAIL=1 MOCK_SCENARIO="single_ok" \
    bash "$ROBOTO" "https://youtube.com/watch?v=deno3" high "$sb/out" >/dev/null 2>&1
log_txt=$(cat "$sb/logs"/session_*.log)
assert_contains "logs JS runtime disabled when set to none" "JS runtime disabled via MR_ROBOTO_JS_RUNTIME=none" "$log_txt"
assert_eq "does not warn when MR_ROBOTO_JS_RUNTIME=none" "0" "$(grep -c 'No JS runtime' <<< "$log_txt" || true)"

# 36. --update CLI flag updates tools without wiping saved resume state
mkdir -p "$sb/state"
printf '{"url":"https://youtube.com/watch?v=keep","profile":"high","status":"in_progress"}\n' > "$sb/state/session.json"
HOME="$sb/emptyhome" PATH="$sb/curlbin:$sb/sysbin" MR_ROBOTO_HOME="$sb" \
    MOCK_DENO_ZIP="$deno_zip" \
    bash "$ROBOTO" --update >/dev/null
assert_eq "--update exits 0" "0" "$?"
assert_eq "--update installs/updates Deno" "1" "$([[ -x "$sb/bin/$TEST_ARCH/deno" ]] && echo 1 || echo 0)"
assert_eq "--update preserves session.json" "1" "$([[ -f "$sb/state/session.json" ]] && echo 1 || echo 0)"

# --update skips re-downloading Deno when already on latest version (ISS-006)
curl_dl_log="$sb/curl_dl.log"
: > "$curl_dl_log"
upd_noop_out=$(HOME="$sb/emptyhome" PATH="$sb/curlbin:$sb/sysbin" MR_ROBOTO_HOME="$sb" \
    MOCK_DENO_ZIP="$deno_zip" MOCK_DENO_LATEST_TAG="v2.2.0-bootstrapped" MOCK_CURL_DL_LOG="$curl_dl_log" \
    bash "$ROBOTO" --update 2>&1)
assert_eq "--update skips Deno download when up to date" "0" "$(wc -l < "$curl_dl_log")"
assert_contains "--update reports Deno up to date" "Deno: 2.2.0-bootstrapped (up to date)" "$upd_noop_out"

# Offline --update failure does not falsely claim yt-dlp installed
rm -f "$sb/bin/$TEST_ARCH/yt-dlp"
set +e
upd_fail_out=$(HOME="$sb/emptyhome" PATH="$sb/curlbin:$sb/sysbin" MR_ROBOTO_HOME="$sb" \
    MOCK_CURL_FAIL=1 MR_ROBOTO_JS_RUNTIME="none" \
    bash "$ROBOTO" --update 2>&1)
upd_fail_rc=$?
set -e
assert_eq "offline --update exits 1 when yt-dlp download fails" "1" "$upd_fail_rc"
assert_eq "offline --update does not print false [OK] yt-dlp installed" "0" "$(grep -c '\[OK\] yt-dlp installed' <<< "$upd_fail_out" || true)"

# 37. SIGINT during throttled/stalled download logs warnings and deduplicated progress snapshot
sb=$(make_sandbox t_sigint_diag)
ready_file="$sb/ready"
sig_rc=$(python3 - "$ROBOTO" "$sb" "$ready_file" <<'PYEOF'
import os, signal, subprocess, sys, time

roboto, sb, ready_file = sys.argv[1:4]
env = os.environ.copy()
env["MR_ROBOTO_HOME"] = sb
env["MOCK_SCENARIO"] = "throttled_sigint"
env["MOCK_READY_FILE"] = ready_file

def reset_signals():
    signal.signal(signal.SIGINT, signal.SIG_DFL)
    os.setsid()

p = subprocess.Popen(
    ["bash", roboto, "https://youtu.be/rEQjDu_obOg", "high", f"{sb}/out"],
    env=env,
    stdout=subprocess.DEVNULL,
    stderr=subprocess.DEVNULL,
    preexec_fn=reset_signals,
)
deadline = time.time() + 5
while time.time() < deadline and not os.path.exists(ready_file):
    time.sleep(0.05)
time.sleep(0.1)
os.killpg(p.pid, signal.SIGINT)
print(p.wait(timeout=5))
PYEOF
)
assert_eq "throttled SIGINT exits 130" "130" "$sig_rc"
diag_log=$(cat "$sb/logs"/session_*.log)
assert_contains "SIGINT logs yt-dlp WARNING line" "[WARN] yt-dlp: WARNING: [youtube] nsig extraction failed" "$diag_log"
assert_contains "SIGINT preserves earlier ERROR line before >10 status lines" "[WARN] yt-dlp: ERROR: [youtube] item1: Private video." "$diag_log"
assert_contains "SIGINT logs final progress snapshot" "[WARN] yt-dlp: [download]  38.5% of 100.00MiB" "$diag_log"
assert_eq "SIGINT deduplicates intermediate progress ticks" "1" "$(grep -c '\[download\] .* of 100.00MiB' <<< "$diag_log" || true)"

# 38. check_resume honors --open and exits cleanly on Q at cookie prompt (ISS-005)
sb=$(make_sandbox t_resume_open_quit)
mkdir -p "$sb/state" "$sb/resdir"
fm_log="$sb/fm.log"
cat > "$sb/mock_fm" <<'EOF'
#!/usr/bin/env bash
printf 'FM:%s\n' "$*" >> "$MOCK_FM_LOG"
EOF
chmod +x "$sb/mock_fm"
python3 - "$sb/state/session.json" "$sb/resdir" <<'PYEOF'
import json, sys
from datetime import datetime, timezone
with open(sys.argv[1], "w") as f:
    json.dump({
        "url": "https://youtube.com/watch?v=resopen1",
        "profile": "high",
        "downloadDir": sys.argv[2],
        "playlistMode": "no",
        "status": "in_progress",
        "timestamp": datetime.now(timezone.utc).isoformat(),
        "pid": 9999999,
    }, f)
PYEOF
printf 'Y\nQ\n' | MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="single_ok" \
    MR_ROBOTO_FILE_MANAGER="$sb/mock_fm" MOCK_FM_LOG="$fm_log" \
    bash "$ROBOTO" --open >/dev/null
assert_eq "resumed --open exits 0" "0" "$?"
sleep 0.2
assert_contains "resumed --open opens restored directory in file manager" "FM:$sb/resdir" "$(cat "$fm_log")"

python3 - "$sb/state/session.json" "$sb/resdir" <<'PYEOF'
import json, sys
from datetime import datetime, timezone
with open(sys.argv[1], "w") as f:
    json.dump({
        "url": "https://youtube.com/watch?v=resauth1",
        "profile": "high",
        "downloadDir": sys.argv[2],
        "playlistMode": "no",
        "status": "in_progress",
        "timestamp": datetime.now(timezone.utc).isoformat(),
        "pid": 9999999,
    }, f)
PYEOF
out=$(printf 'Y\nQ\n' | MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="auth_always_fail" \
    MR_ROBOTO_COOKIE_BROWSER="firefox" bash "$ROBOTO" 2>&1)
assert_eq "typing Q at cookie prompt during resume exits 0" "0" "$?"
assert_contains "typing Q at cookie prompt during resume prints Goodbye" "Goodbye." "$out"
assert_eq "typing Q at cookie prompt during resume does not show main menu" "0" "$(grep -c '\[1\] ultra' <<< "$out" || true)"

# 39. Failed binary replacement (mv error) fails --update cleanly without false [OK] or temp leftovers (ISS-011)
sb=$(make_sandbox t_replace_fail)
mkdir -p "$sb/failbin" "$sb/sysbin" "$sb/emptyhome"
for cmd in awk bash cat chmod cp date dirname env find flock mkdir mkfifo mktemp mv python3 rm setsid sleep tee uname; do
    cmd_path=$(command -v "$cmd" 2>/dev/null || true)
    [[ -n "$cmd_path" ]] && ln -s "$cmd_path" "$sb/sysbin/$cmd"
done

deno_zip="$sb/mock_deno.zip"
python3 - "$deno_zip" <<'PYEOF'
import zipfile, sys
with zipfile.ZipFile(sys.argv[1], "w") as zf:
    zf.writestr("deno", "#!/usr/bin/env bash\necho 'deno 2.9.9-new'\n")
PYEOF

cat > "$sb/failbin/curl" <<'EOF'
#!/usr/bin/env bash
if [[ "$*" == *"-fsSLI"* ]]; then
    printf 'https://github.com/denoland/deno/releases/tag/v2.9.9'
    exit 0
fi
dest=""
while [[ $# -gt 0 ]]; do
    if [[ "$1" == "-o" ]]; then dest="$2"; shift 2; else shift; fi
done
if [[ "$*" == *"deno"* ]]; then
    cat "$MOCK_DENO_ZIP" > "$dest"
else
    printf '#!/usr/bin/env bash\necho "2026.12.99-new"\n' > "$dest"
fi
EOF
chmod +x "$sb/failbin/curl"

cat > "$sb/failbin/mv" <<'EOF'
#!/usr/bin/env bash
for arg in "$@"; do
    if [[ -n "${MOCK_FAIL_MV_TARGET:-}" && "$arg" == *"$MOCK_FAIL_MV_TARGET" ]]; then
        exit 1
    fi
done
exec "$MOCK_REAL_MV" "$@"
EOF
chmod +x "$sb/failbin/mv"

# Force yt-dlp -U to fail so update_tools falls back to install_ytdlp
cat > "$sb/bin/$TEST_ARCH/yt-dlp" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then
    echo "2026.12.01-old"
    exit 0
fi
if [[ "${1:-}" == "-U" || "${1:-}" == "--update" ]]; then
    exit 1
fi
exit 0
EOF
chmod +x "$sb/bin/$TEST_ARCH/yt-dlp"

real_mv=$(command -v mv)
set +e
yt_mv_out=$(HOME="$sb/emptyhome" PATH="$sb/failbin:$sb/sysbin" MR_ROBOTO_HOME="$sb" \
    MR_ROBOTO_JS_RUNTIME="none" MOCK_REAL_MV="$real_mv" MOCK_FAIL_MV_TARGET="/yt-dlp" \
    bash "$ROBOTO" --update 2>&1)
yt_mv_rc=$?
set -e
assert_eq "yt-dlp mv failure causes --update to exit 1" "1" "$yt_mv_rc"
assert_eq "yt-dlp mv failure does not print [OK] yt-dlp installed" "0" "$(grep -c '\[OK\] yt-dlp installed' <<< "$yt_mv_out" || true)"
assert_eq "yt-dlp mv failure does not print [OK] yt-dlp version" "0" "$(grep -c '\[OK\] yt-dlp:' <<< "$yt_mv_out" || true)"
assert_eq "yt-dlp mv failure keeps old binary intact" "2026.12.01-old" "$("$sb/bin/$TEST_ARCH/yt-dlp" --version)"
assert_eq "yt-dlp mv failure cleans up cache/yt-dlp.tmp.*" "0" "$(find "$sb/cache" -name 'yt-dlp.tmp.*' | wc -l)"

# Now let yt-dlp -U succeed and force Deno mv to fail
cat > "$sb/bin/$TEST_ARCH/yt-dlp" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then
    echo "2026.12.01-old"
    exit 0
fi
if [[ "${1:-}" == "-U" || "${1:-}" == "--update" ]]; then
    echo "yt-dlp is up to date"
    exit 0
fi
exit 0
EOF
chmod +x "$sb/bin/$TEST_ARCH/yt-dlp"

set +e
deno_mv_out=$(HOME="$sb/emptyhome" PATH="$sb/failbin:$sb/sysbin" MR_ROBOTO_HOME="$sb" \
    MOCK_DENO_ZIP="$deno_zip" MOCK_REAL_MV="$real_mv" MOCK_FAIL_MV_TARGET="/deno" \
    bash "$ROBOTO" --update 2>&1)
deno_mv_rc=$?
set -e
assert_eq "Deno mv failure causes --update to exit 1" "1" "$deno_mv_rc"
assert_eq "Deno mv failure does not print [OK] Deno installed" "0" "$(grep -c '\[OK\] Deno installed' <<< "$deno_mv_out" || true)"
assert_contains "Deno mv failure keeps old binary intact" "2.1.0" "$("$sb/bin/$TEST_ARCH/deno" --version)"
assert_eq "Deno mv failure cleans up bin/<arch>/deno.tmp.*" "0" "$(find "$sb/bin/$TEST_ARCH" -name 'deno.tmp.*' | wc -l)"
assert_eq "Deno mv failure cleans up cache/deno.zip.*" "0" "$(find "$sb/cache" -name 'deno.zip.*' | wc -l)"

# 40. Relative output directory is canonicalized so menu [8] opens the original folder from another CWD (ISS-012)
sb=$(make_sandbox t_rel_history)
mkdir -p "$sb/dir_a" "$sb/dir_b/output"
shell_log="$sb/shell.log"
cat > "$sb/mock_shell" <<'EOF'
#!/usr/bin/env bash
printf 'SHELL_PWD:%s\n' "$PWD" >> "$MOCK_SHELL_LOG"
EOF
chmod +x "$sb/mock_shell"

(cd "$sb/dir_a" && MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="single_ok" \
    bash "$ROBOTO" "https://youtube.com/watch?v=rel1" high output >/dev/null)
saved_path=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))[-1]["path"])' "$sb/state/download_history.json")
assert_eq "relative output dir is saved as absolute path in history" "$sb/dir_a/output" "$saved_path"

: > "$shell_log"
(cd "$sb/dir_b" && printf '8\n1\n2\nQ\n' | MR_ROBOTO_HOME="$sb" \
    SHELL="$sb/mock_shell" MOCK_SHELL_LOG="$shell_log" bash "$ROBOTO" >/dev/null)
assert_contains "menu [8] opens original dir_a/output from dir_b" "SHELL_PWD:$sb/dir_a/output" "$(cat "$shell_log")"

# Legacy relative path already in download_history.json is ignored by menu [8]
python3 - "$sb/state/download_history.json" <<'PYEOF'
import json, sys
with open(sys.argv[1], "w", encoding="utf-8") as f:
    json.dump([{"title": "Legacy", "url": "https://youtube.com/watch?v=old", "profile": "high", "path": "output", "time": "2026-01-01 00:00:00", "status": "completed"}], f)
PYEOF
legacy_out=$(cd "$sb/dir_b" && printf '8\nB\nQ\n' | MR_ROBOTO_HOME="$sb" bash "$ROBOTO" 2>&1)
assert_eq "menu [8] ignores legacy relative history path" "0" "$(grep -c 'Last download' <<< "$legacy_out" || true)"

# 41. FIFO creation failure aborts start_download instead of reporting false success (ISS-013)
sb=$(make_sandbox t_fifo_fail)
mkdir -p "$sb/badfifo"
cat > "$sb/badfifo/mkfifo" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
chmod +x "$sb/badfifo/mkfifo"
args_log="$sb/args.log"
set +e
fifo_out=$(PATH="$sb/badfifo:$PATH" MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="single_ok" MOCK_ARGS_LOG="$args_log" \
    bash "$ROBOTO" "https://youtube.com/watch?v=fifo1" high "$sb/out" 2>&1)
fifo_rc=$?
set -e
assert_eq "FIFO creation failure exits 1" "1" "$fifo_rc"
assert_eq "FIFO failure does not claim Download complete" "0" "$(grep -c 'Download complete!' <<< "$fifo_out" || true)"
assert_eq "FIFO failure does not invoke yt-dlp" "0" "$([[ -f "$args_log" ]] && echo 1 || echo 0)"
assert_eq "FIFO failure does not write download_history.json" "0" "$([[ -f "$sb/state/download_history.json" ]] && echo 1 || echo 0)"
assert_eq "FIFO failure cleans up cache/ytdlp_pipe.*" "0" "$(find "$sb/cache" -name 'ytdlp_pipe.*' | wc -l)"
assert_eq "FIFO failure cleans up cache/ytdlp_out.*" "0" "$(find "$sb/cache" -name 'ytdlp_out.*' | wc -l)"

# 42. Profile format selectors and MP4 codec sort flags (ISS-014, ISS-015, ISS-018)
sb=$(make_sandbox t_profile_formats)
args_log="$sb/args.log"

: > "$args_log"
MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="single_ok" MOCK_ARGS_LOG="$args_log" \
    bash "$ROBOTO" "https://example.com/v1" ultra "$sb/out" >/dev/null
ultra_args=$(cat "$args_log")
assert_contains "ultra caps muxed fallback at 2160p" "--format bestvideo[height<=2160]+bestaudio/best[height<=2160]/best" "$ultra_args"
assert_eq "ultra does not force -S codec sort" "0" "$(grep -c -- ' -S ' <<< "$ultra_args" || true)"

: > "$args_log"
MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="single_ok" MOCK_ARGS_LOG="$args_log" \
    bash "$ROBOTO" "https://example.com/v2" high "$sb/out" >/dev/null
high_args=$(cat "$args_log")
assert_contains "high caps muxed fallback at 1080p" "--format bestvideo[height<=1080]+bestaudio/best[height<=1080]/best" "$high_args"
assert_contains "high prefers H.264 + AAC at target resolution" "-S res,vcodec:h264,acodec:aac" "$high_args"

: > "$args_log"
MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="single_ok" MOCK_ARGS_LOG="$args_log" \
    bash "$ROBOTO" "https://example.com/v3" mobile "$sb/out" >/dev/null
mobile_args=$(cat "$args_log")
assert_contains "mobile caps muxed fallback at 720p" "--format bestvideo[height<=720]+bestaudio/best[height<=720]/best" "$mobile_args"
assert_contains "mobile prioritizes H.264 + AAC compatibility" "-S vcodec:h264,acodec:aac" "$mobile_args"

: > "$args_log"
MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="audio_mp3_ok" MOCK_ARGS_LOG="$args_log" \
    bash "$ROBOTO" "https://example.com/a1" audio-flac "$sb/out" >/dev/null
assert_contains "audio-flac includes /best fallback for muxed-only sites" "--format bestaudio/best" "$(cat "$args_log")"

: > "$args_log"
MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="audio_opus_noconv" MOCK_ARGS_LOG="$args_log" \
    bash "$ROBOTO" "https://example.com/a2" audio-opus "$sb/out" >/dev/null
assert_contains "audio-opus includes /best fallback for muxed-only sites" "--format bestaudio[ext=webm]/bestaudio/best" "$(cat "$args_log")"

: > "$args_log"
MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="audio_mp3_ok" MOCK_ARGS_LOG="$args_log" \
    bash "$ROBOTO" "https://example.com/a3" audio-mp3 "$sb/out" >/dev/null
assert_contains "audio-mp3 includes /best fallback for muxed-only sites" "--format bestaudio/best" "$(cat "$args_log")"

# 43. Reddit "Account authentication is required" triggers cookie fallback (ISS-016)
sb=$(make_sandbox t_reddit_auth)
args_log="$sb/args.log"
MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="reddit_auth_then_ok" MOCK_ARGS_LOG="$args_log" \
    MR_ROBOTO_COOKIES="yes" MR_ROBOTO_COOKIE_BROWSER="firefox" \
    bash "$ROBOTO" "https://www.reddit.com/r/test/comments/r123/clip/" mobile "$sb/out" >/dev/null
assert_eq "Reddit auth error recovers on attempt 2 with cookies" "2" "$(wc -l < "$args_log")"
assert_contains "Reddit auth retry passes firefox cookies" "--cookies-from-browser firefox" "$(tail -n 1 "$args_log")"

: > "$args_log"
set +e
MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="reddit_auth_then_ok" MOCK_ARGS_LOG="$args_log" \
    MR_ROBOTO_COOKIES="no" MR_ROBOTO_COOKIE_BROWSER="firefox" MR_ROBOTO_RETRY_DELAY=0 \
    bash "$ROBOTO" "https://www.reddit.com/r/test/comments/r123/clip/" mobile "$sb/out" >/dev/null 2>&1
rc=$?
set -e
assert_eq "Reddit auth error with cookies disabled exits 1" "1" "$rc"
assert_eq "Reddit auth error with cookies disabled stops on attempt 1" "1" "$(wc -l < "$args_log")"

# 44. DRM and Requested-format-not-available errors stop on attempt 1 without retries (ISS-017)
sb=$(make_sandbox t_nonretry_drm_fmt)
args_log="$sb/args.log"
set +e
MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="drm_error" MOCK_ARGS_LOG="$args_log" MR_ROBOTO_RETRY_DELAY=0 \
    bash "$ROBOTO" "https://open.spotify.com/track/abc" audio-mp3 "$sb/out" >/dev/null 2>&1
rc=$?
set -e
assert_eq "DRM error exits 1" "1" "$rc"
assert_eq "DRM error stops on attempt 1" "1" "$(wc -l < "$args_log")"
assert_eq "DRM error clears session.json" "0" "$([[ -f "$sb/state/session.json" ]] && echo 1 || echo 0)"

: > "$args_log"
set +e
MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="format_unavailable" MOCK_ARGS_LOG="$args_log" MR_ROBOTO_RETRY_DELAY=0 \
    bash "$ROBOTO" "https://example.com/clip.mp4" audio-mp3 "$sb/out" >/dev/null 2>&1
rc=$?
set -e
assert_eq "format unavailable error exits 1" "1" "$rc"
assert_eq "format unavailable error stops on attempt 1" "1" "$(wc -l < "$args_log")"
assert_eq "format unavailable clears session.json" "0" "$([[ -f "$sb/state/session.json" ]] && echo 1 || echo 0)"

: > "$args_log"
set +e
MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="no_audio_track" MOCK_ARGS_LOG="$args_log" MR_ROBOTO_RETRY_DELAY=0 \
    bash "$ROBOTO" "https://example.com/silent.mp4" audio-mp3 "$sb/out" >/dev/null 2>&1
rc=$?
set -e
assert_eq "silent-video audio extraction error exits 1" "1" "$rc"
assert_eq "silent-video audio extraction error stops on attempt 1" "1" "$(wc -l < "$args_log")"

# 45. Termux detection blocks Linux binary auto-downloads and --update
sb=$(make_sandbox t_termux_guards)
min_path="$sb/minpath"
t_home_45="$sb/home45"
mkdir -p "$min_path" "$t_home_45"
for cmd in bash python3 mkdir rm find uname date dirname basename cat mv cp chmod awk sed tr head tail mktemp flock wc grep env mkfifo sleep tee setsid; do
    p=$(command -v "$cmd" 2>/dev/null || true)
    [[ -n "$p" ]] && ln -sf "$p" "$min_path/$cmd"
done
# Remove sandbox bin binaries so Termux must resolve from venv/PATH
rm -f "$sb/bin/$TEST_ARCH/yt-dlp" "$sb/bin/$TEST_ARCH/ffmpeg" "$sb/bin/$TEST_ARCH/deno"

set +e
out=$(MR_ROBOTO_HOME="$sb" HOME="$t_home_45" TERMUX_VERSION="0.118.0" PATH="$min_path" \
    bash "$ROBOTO" "https://example.com/termux1" high "$sb/out" 2>&1)
rc=$?
set -e
assert_eq "Termux missing deps exits 1" "1" "$rc"
assert_contains "Termux missing deps prints native pkg install hint" "pkg install python ffmpeg nodejs" "$out"
assert_contains "Termux missing deps prints venv yt-dlp setup hint" "yt-dlp[default]" "$out"
assert_eq "Termux missing deps does not download yt-dlp" "0" "$([[ -e "$sb/bin/$TEST_ARCH/yt-dlp" ]] && echo 1 || echo 0)"
assert_eq "Termux missing deps does not download ffmpeg" "0" "$([[ -e "$sb/bin/$TEST_ARCH/ffmpeg" ]] && echo 1 || echo 0)"

# Put native mock yt-dlp and ffmpeg in PATH (no JS runtime), plus a poison binary in bin/
sb_src=$(make_sandbox t_termux_src)
cp "$sb_src/bin/$TEST_ARCH/yt-dlp" "$min_path/yt-dlp"
cp "$sb_src/bin/$TEST_ARCH/ffmpeg" "$min_path/ffmpeg"
printf '#!/usr/bin/env bash\nexit 99\n' > "$sb/bin/$TEST_ARCH/yt-dlp"
chmod +x "$sb/bin/$TEST_ARCH/yt-dlp"

set +e
out=$(MR_ROBOTO_HOME="$sb" HOME="$t_home_45" TERMUX_VERSION="0.118.0" PATH="$min_path" \
    bash "$ROBOTO" --update 2>&1)
rc=$?
set -e
assert_eq "Termux --update without venv exits 0" "0" "$rc"
assert_contains "Termux --update recommends pkg upgrade" "pkg upgrade" "$out"
assert_eq "Termux --update does not create venv without consent" "0" "$([[ -d "$t_home_45/.venvs/roboto" ]] && echo 1 || echo 0)"
assert_eq "Termux --update does not download deno" "0" "$([[ -e "$sb/bin/$TEST_ARCH/deno" ]] && echo 1 || echo 0)"

set +e
out=$(MR_ROBOTO_HOME="$sb" HOME="$t_home_45" TERMUX_VERSION="0.118.0" PATH="$min_path" \
    bash "$ROBOTO" "https://example.com/termux2" high "$sb/out" 2>&1)
rc=$?
set -e
assert_eq "Termux uses PATH yt-dlp instead of bin/ and succeeds" "0" "$rc"
assert_contains "Termux missing JS runtime prints pkg install nodejs hint" "pkg install nodejs" "$out"
assert_eq "Termux missing JS runtime does not download deno" "0" "$([[ -e "$sb/bin/$TEST_ARCH/deno" ]] && echo 1 || echo 0)"

# 46. Termux default Android storage paths (headless and interactive create/fallback)
sb=$(make_sandbox t_termux_paths)
t_path="$sb/tpath"
mkdir -p "$t_path"
for cmd in bash python3 mkdir rm find uname date dirname basename cat mv cp chmod awk sed tr head tail mktemp flock wc grep env mkfifo sleep tee setsid; do
    p=$(command -v "$cmd" 2>/dev/null || true)
    [[ -n "$p" ]] && ln -sf "$p" "$t_path/$cmd"
done
cp "$sb/bin/$TEST_ARCH/yt-dlp" "$t_path/yt-dlp"
cp "$sb/bin/$TEST_ARCH/ffmpeg" "$t_path/ffmpeg"
cp "$sb/bin/$TEST_ARCH/deno" "$t_path/deno"

# 46a: No ~/storage/downloads -> falls back to $SCRIPT_DIR/downloads
t_home_none="$sb/home_none"
mkdir -p "$t_home_none"
args_log="$sb/args_none.log"
MR_ROBOTO_HOME="$sb" HOME="$t_home_none" TERMUX_VERSION="0.118.0" PATH="$t_path" \
    MOCK_ARGS_LOG="$args_log" bash "$ROBOTO" "https://example.com/t_none" high >/dev/null
assert_contains "Termux without storage setup falls back to local downloads" "--output $sb/downloads/" "$(cat "$args_log")"

# 46b: ~/storage/movies and ~/storage/music exist -> auto-selected by profile
t_home_media="$sb/home_media"
mkdir -p "$t_home_media/storage/downloads" "$t_home_media/storage/movies" "$t_home_media/storage/music"
args_log="$sb/args_media.log"
MR_ROBOTO_HOME="$sb" HOME="$t_home_media" TERMUX_VERSION="0.118.0" PATH="$t_path" \
    MOCK_ARGS_LOG="$args_log" bash "$ROBOTO" "https://example.com/t_vid" high >/dev/null
assert_contains "Termux video uses existing ~/storage/movies" "--output $t_home_media/storage/movies/" "$(cat "$args_log")"

: > "$args_log"
MR_ROBOTO_HOME="$sb" HOME="$t_home_media" TERMUX_VERSION="0.118.0" PATH="$t_path" \
    MOCK_SCENARIO="audio_mp3_ok" MOCK_ARGS_LOG="$args_log" bash "$ROBOTO" "https://example.com/t_aud" audio-mp3 >/dev/null
assert_contains "Termux audio uses existing ~/storage/music" "--output $t_home_media/storage/music/" "$(cat "$args_log")"

# 46c: ~/storage/downloads + ~/storage/shared exist, but no Movies/Videos folder
t_home_ask="$sb/home_ask"
mkdir -p "$t_home_ask/storage/downloads" "$t_home_ask/storage/shared"
args_log="$sb/args_ask.log"

# Headless falls back to ~/storage/downloads without prompting
MR_ROBOTO_HOME="$sb" HOME="$t_home_ask" TERMUX_VERSION="0.118.0" PATH="$t_path" \
    MOCK_ARGS_LOG="$args_log" bash "$ROBOTO" "https://example.com/t_hl" high >/dev/null
assert_contains "Termux headless without Videos falls back to ~/storage/downloads" "--output $t_home_ask/storage/downloads/" "$(cat "$args_log")"

# Interactive decline ('n') -> defaults to ~/storage/downloads, does not create Videos
: > "$args_log"
printf '2\nhttps://example.com/t_int_n\nn\n\nn\nq\n' \
    | MR_ROBOTO_HOME="$sb" HOME="$t_home_ask" TERMUX_VERSION="0.118.0" PATH="$t_path" \
        MOCK_ARGS_LOG="$args_log" bash "$ROBOTO" >/dev/null
assert_contains "Termux interactive decline defaults to ~/storage/downloads" "--output $t_home_ask/storage/downloads/" "$(cat "$args_log")"
assert_eq "Termux interactive decline does not create shared/Videos" "0" "$([[ -d "$t_home_ask/storage/shared/Videos" ]] && echo 1 || echo 0)"

# Interactive accept ('y') -> creates ~/storage/shared/Videos and saves there
: > "$args_log"
printf '2\nhttps://example.com/t_int_y\ny\n\nn\nq\n' \
    | MR_ROBOTO_HOME="$sb" HOME="$t_home_ask" TERMUX_VERSION="0.118.0" PATH="$t_path" \
        MOCK_ARGS_LOG="$args_log" bash "$ROBOTO" >/dev/null
assert_contains "Termux interactive accept uses ~/storage/shared/Videos" "--output $t_home_ask/storage/shared/Videos/" "$(cat "$args_log")"
assert_eq "Termux interactive accept creates shared/Videos" "1" "$([[ -d "$t_home_ask/storage/shared/Videos" ]] && echo 1 || echo 0)"

# 47. Termux edge cases: --update without ffmpeg, --update + URL JS runtime, unwritable Movies fallback
sb=$(make_sandbox t_termux_edges)
e_path="$sb/epath"
mkdir -p "$e_path"
for cmd in bash python3 mkdir rm find uname date dirname basename cat mv cp chmod awk sed tr head tail mktemp flock wc grep env mkfifo sleep tee setsid; do
    p=$(command -v "$cmd" 2>/dev/null || true)
    [[ -n "$p" ]] && ln -sf "$p" "$e_path/$cmd"
done
rm -f "$sb/bin/$TEST_ARCH/yt-dlp" "$sb/bin/$TEST_ARCH/ffmpeg" "$sb/bin/$TEST_ARCH/deno"

# 47a: Standalone --update on Termux succeeds even without ffmpeg/yt-dlp installed
t_home_47="$sb/home47"
mkdir -p "$t_home_47"
set +e
out=$(MR_ROBOTO_HOME="$sb" HOME="$t_home_47" TERMUX_VERSION="0.118.0" PATH="$e_path" \
    bash "$ROBOTO" --update 2>&1)
rc=$?
set -e
assert_eq "Termux standalone --update succeeds without ffmpeg" "0" "$rc"
assert_contains "Termux standalone --update without ffmpeg prints pkg upgrade" "pkg upgrade" "$out"

# 47b: --update combined with URL on Termux still detects JS runtime
sb_src=$(make_sandbox t_termux_edges_src)
cp "$sb_src/bin/$TEST_ARCH/yt-dlp" "$e_path/yt-dlp"
cp "$sb_src/bin/$TEST_ARCH/ffmpeg" "$e_path/ffmpeg"
cp "$sb_src/bin/$TEST_ARCH/deno" "$e_path/deno"
args_log="$sb/args_upd_url.log"
MR_ROBOTO_HOME="$sb" HOME="$t_home_47" TERMUX_VERSION="0.118.0" PATH="$e_path" \
    MOCK_ARGS_LOG="$args_log" bash "$ROBOTO" --update "https://example.com/t_upd_url" high "$sb/out" >/dev/null
assert_contains "Termux --update with URL still detects JS runtime" "--js-runtimes deno:$e_path/deno" "$(cat "$args_log")"

# 47c: Existing but unwritable ~/storage/movies falls back to writable ~/storage/downloads
t_home_ro="$sb/home_ro"
mkdir -p "$t_home_ro/storage/movies" "$t_home_ro/storage/downloads"
chmod 555 "$t_home_ro/storage/movies"
args_log="$sb/args_ro.log"
MR_ROBOTO_HOME="$sb" HOME="$t_home_ro" TERMUX_VERSION="0.118.0" PATH="$e_path" \
    MOCK_ARGS_LOG="$args_log" bash "$ROBOTO" "https://example.com/t_ro1" high >/dev/null
assert_contains "Termux unwritable movies falls back to writable downloads" "--output $t_home_ro/storage/downloads/" "$(cat "$args_log")"

# 47d: Both movies and downloads unwritable -> falls back to $SCRIPT_DIR/downloads
chmod 555 "$t_home_ro/storage/downloads"
: > "$args_log"
MR_ROBOTO_HOME="$sb" HOME="$t_home_ro" TERMUX_VERSION="0.118.0" PATH="$e_path" \
    MOCK_ARGS_LOG="$args_log" bash "$ROBOTO" "https://example.com/t_ro2" high >/dev/null
assert_contains "Termux unwritable downloads falls back to local downloads" "--output $sb/downloads/" "$(cat "$args_log")"
chmod 755 "$t_home_ro/storage/movies" "$t_home_ro/storage/downloads"

# 48. Process-management invariants after reverting ISS-024 stdin workaround:
#     setsid, /dev/null stdin, own process group, closed lock FD 9, Ctrl+C, resume and prompt input.
sb=$(make_sandbox t_termux_tty)
p_path="$sb/ppath"
mkdir -p "$p_path"
for cmd in bash python3 mkdir rm find uname date dirname basename cat mv cp chmod awk sed tr head tail mktemp flock wc grep env mkfifo sleep tee setsid readlink; do
    p=$(command -v "$cmd" 2>/dev/null || true)
    [[ -n "$p" ]] && ln -sf "$p" "$p_path/$cmd"
done
cp "$sb/bin/$TEST_ARCH/ffmpeg" "$p_path/ffmpeg"
cp "$sb/bin/$TEST_ARCH/deno" "$p_path/deno"
rm -f "$sb/bin/$TEST_ARCH/yt-dlp"

# Probe mock: records how yt-dlp was launched, then behaves like a successful single download.
cat > "$p_path/yt-dlp" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then echo "2026.12.12-mock"; exit 0; fi
{
    if [[ -t 0 ]]; then echo "tty0=1"; else echo "tty0=0"; fi
    echo "fd0=$(readlink "/proc/$$/fd/0")"
    if [[ -e "/proc/$$/fd/9" ]]; then echo "fd9=open"; else echo "fd9=closed"; fi
    read -r -a st < "/proc/$$/stat"
    if [[ "${st[4]}" == "$$" ]]; then echo "own_pgid=1"; else echo "own_pgid=0"; fi
    echo "pid=$$"
} > "${MOCK_PROBE_LOG:-/dev/null}"
echo '[download] Destination: /tmp/Probe Video.f399.mp4'
[[ -n "${MOCK_SLEEP:-}" ]] && sleep "$MOCK_SLEEP"
echo '[download] 100% of 1.00MiB in 00:01 at 1.00MiB/s'
echo '[Merger] Merging formats into "/tmp/Probe Video.mp4"'
exit 0
EOF
chmod +x "$p_path/yt-dlp"

# PTY runner: makes a pseudo-terminal the controlling TTY of roboto.sh, feeds input,
# optionally sends a real Ctrl+C (\x03) once a marker file appears. Prints exit code.
cat > "$sb/pty_run.py" <<'EOF'
import fcntl, os, pty, subprocess, sys, termios, threading, time
out_path = os.environ["PTY_OUT"]
inp = os.environ.get("PTY_INPUT", "").encode().decode("unicode_escape")
ctrlc_file = os.environ.get("PTY_CTRLC_AFTER_FILE", "")
timeout = float(os.environ.get("PTY_TIMEOUT", "20"))
env = {k: v for k, v in os.environ.items() if not k.startswith("PTY_")}
master, slave = pty.openpty()
def pre():
    os.setsid()
    fcntl.ioctl(0, termios.TIOCSCTTY, 0)
p = subprocess.Popen(sys.argv[1:], stdin=slave, stdout=slave, stderr=slave, preexec_fn=pre, env=env)
os.close(slave)
buf = bytearray()
def reader():
    while True:
        try:
            d = os.read(master, 4096)
        except OSError:
            break
        if not d:
            break
        buf.extend(d)
t = threading.Thread(target=reader, daemon=True)
t.start()
if inp:
    os.write(master, inp.encode())
if ctrlc_file:
    end = time.time() + timeout
    while time.time() < end and not os.path.exists(ctrlc_file):
        time.sleep(0.05)
    time.sleep(0.3)
    os.write(master, b"\x03")
try:
    rc = p.wait(timeout=timeout)
except subprocess.TimeoutExpired:
    os.killpg(p.pid, 9)
    rc = p.wait()
t.join(1)
os.close(master)
with open(out_path, "wb") as f:
    f.write(bytes(buf))
print(rc)
EOF

t_home="$sb/home"
mkdir -p "$t_home/storage/movies" "$t_home/storage/downloads"
probe="$sb/probe.txt"

# 48a: Termux + TTY + setsid (headless) -> yt-dlp keeps /dev/null stdin, own PGID, lock FD 9 closed
rm -f "$probe"
rc=$(PTY_OUT="$sb/pty_a.out" MR_ROBOTO_HOME="$sb" HOME="$t_home" TERMUX_VERSION="0.118.0" \
    PATH="$p_path" MOCK_PROBE_LOG="$probe" \
    python3 "$sb/pty_run.py" bash "$ROBOTO" "https://example.com/pty_a" high "$sb/out")
probe_out=$(cat "$probe" 2>/dev/null || true)
assert_eq "Termux TTY headless download exits 0" "0" "$rc"
assert_contains "Termux TTY keeps yt-dlp stdin non-TTY" "tty0=0" "$probe_out"
assert_contains "Termux TTY yt-dlp stdin is /dev/null" "fd0=/dev/null" "$probe_out"
assert_contains "Termux TTY yt-dlp keeps own process group" "own_pgid=1" "$probe_out"
assert_contains "Termux TTY yt-dlp does not inherit lock FD 9" "fd9=closed" "$probe_out"

# 48b: Termux without a TTY (piped stdin) -> unchanged /dev/null, prompts still read their lines
rm -f "$probe"
out=$(printf '2\nhttps://example.com/pty_b\n\nq\n' \
    | MR_ROBOTO_HOME="$sb" HOME="$t_home" TERMUX_VERSION="0.118.0" PATH="$p_path" \
        MOCK_PROBE_LOG="$probe" bash "$ROBOTO" 2>&1 || true)
probe_out=$(cat "$probe" 2>/dev/null || true)
assert_contains "Termux non-TTY keeps yt-dlp stdin on /dev/null" "fd0=/dev/null" "$probe_out"
assert_contains "Termux non-TTY yt-dlp keeps own process group" "own_pgid=1" "$probe_out"
assert_contains "Termux non-TTY piped prompts reach Goodbye" "Goodbye." "$out"

# 48c: Desktop Linux under a TTY -> unchanged /dev/null
rm -f "$probe"
rc=$(PTY_OUT="$sb/pty_c.out" MR_ROBOTO_HOME="$sb" HOME="$t_home" PATH="$p_path:/usr/bin:/bin" \
    MOCK_PROBE_LOG="$probe" MR_ROBOTO_JS_RUNTIME="none" \
    python3 "$sb/pty_run.py" bash "$ROBOTO" "https://example.com/pty_c" high "$sb/out")
probe_out=$(cat "$probe" 2>/dev/null || true)
assert_eq "desktop TTY headless download exits 0" "0" "$rc"
assert_contains "desktop TTY keeps yt-dlp stdin on /dev/null" "fd0=/dev/null" "$probe_out"
assert_contains "desktop TTY yt-dlp keeps own process group" "own_pgid=1" "$probe_out"

# 48d: Termux + TTY without setsid -> non-setsid branch unchanged (/dev/null)
np_path="$sb/nopath"
mkdir -p "$np_path"
for f in "$p_path"/*; do
    [[ "$(basename "$f")" == "setsid" ]] && continue
    ln -sf "$(readlink -f "$f")" "$np_path/$(basename "$f")"
done
rm -f "$probe"
rc=$(PTY_OUT="$sb/pty_d.out" MR_ROBOTO_HOME="$sb" HOME="$t_home" TERMUX_VERSION="0.118.0" \
    PATH="$np_path" MOCK_PROBE_LOG="$probe" \
    python3 "$sb/pty_run.py" bash "$ROBOTO" "https://example.com/pty_d" high "$sb/out")
probe_out=$(cat "$probe" 2>/dev/null || true)
assert_eq "Termux TTY without setsid exits 0" "0" "$rc"
assert_contains "Termux TTY without setsid keeps /dev/null stdin" "fd0=/dev/null" "$probe_out"

# 48e: Termux interactive under a TTY: prompt answers typed ahead are still read by roboto.sh
rm -f "$probe"
rc=$(PTY_OUT="$sb/pty_e.out" PTY_INPUT='2\nhttps://example.com/pty_e\n\nq\n' \
    MR_ROBOTO_HOME="$sb" HOME="$t_home" TERMUX_VERSION="0.118.0" PATH="$p_path" \
    MOCK_PROBE_LOG="$probe" \
    python3 "$sb/pty_run.py" bash "$ROBOTO")
probe_out=$(cat "$probe" 2>/dev/null || true)
assert_eq "Termux TTY interactive exits 0" "0" "$rc"
assert_contains "Termux TTY interactive keeps yt-dlp stdin on /dev/null" "fd0=/dev/null" "$probe_out"
assert_contains "Termux TTY interactive reads post-download prompt and reaches Goodbye" "Goodbye." "$(cat "$sb/pty_e.out")"

# 48f: Termux + TTY Ctrl+C (real \x03 keystroke) -> exit 130, yt-dlp group killed, state kept, resume offered
rm -f "$probe" "$sb/state/session.json"
rc=$(PTY_OUT="$sb/pty_f.out" PTY_CTRLC_AFTER_FILE="$probe" PTY_TIMEOUT=20 \
    MR_ROBOTO_HOME="$sb" HOME="$t_home" TERMUX_VERSION="0.118.0" PATH="$p_path" \
    MOCK_PROBE_LOG="$probe" MOCK_SLEEP=30 \
    python3 "$sb/pty_run.py" bash "$ROBOTO" "https://example.com/pty_f" high "$sb/out")
assert_eq "Termux TTY Ctrl+C exits 130" "130" "$rc"
probe_pid=$(sed -n 's/^pid=//p' "$probe" 2>/dev/null || true)
alive=0
[[ -n "$probe_pid" ]] && kill -0 "$probe_pid" 2>/dev/null && alive=1
assert_eq "Termux TTY Ctrl+C terminates yt-dlp" "0" "$alive"
assert_eq "Termux TTY Ctrl+C preserves session.json" "1" "$([[ -f "$sb/state/session.json" ]] && echo 1 || echo 0)"
assert_eq "Termux TTY Ctrl+C cleans up cache/ytdlp_pipe.*" "0" "$(find "$sb/cache" -name 'ytdlp_pipe.*' | wc -l)"

rc=$(PTY_OUT="$sb/pty_g.out" PTY_INPUT='Q\n' \
    MR_ROBOTO_HOME="$sb" HOME="$t_home" TERMUX_VERSION="0.118.0" PATH="$p_path" \
    python3 "$sb/pty_run.py" bash "$ROBOTO")
assert_contains "Termux TTY run after Ctrl+C offers resume" "Interrupted download detected" "$(cat "$sb/pty_g.out")"
assert_eq "Termux TTY Q at resume prompt preserves session.json" "1" "$([[ -f "$sb/state/session.json" ]] && echo 1 || echo 0)"

# 49. Termux dedicated venv auto-resolution, --update, consent setup, and optional curl_cffi downgrade guard
sb=$(make_sandbox t_termux_venv)
v_path="$sb/vpath"
v_home="$sb/vhome"
mkdir -p "$v_path" "$v_home"
for cmd in bash python3 mkdir rm find uname date dirname basename cat mv cp chmod awk sed tr head tail mktemp flock wc grep env mkfifo sleep tee setsid; do
    p=$(command -v "$cmd" 2>/dev/null || true)
    [[ -n "$p" ]] && ln -sf "$p" "$v_path/$cmd"
done
cp "$sb/bin/$TEST_ARCH/ffmpeg" "$v_path/ffmpeg"
cp "$sb/bin/$TEST_ARCH/deno" "$v_path/deno"
rm -f "$sb/bin/$TEST_ARCH/yt-dlp" "$sb/bin/$TEST_ARCH/ffmpeg" "$sb/bin/$TEST_ARCH/deno"

_make_mock_venv() {
    local vdir="$1" tag="$2" ver="${3:-2026.12.12}"
    mkdir -p "$vdir/bin"
    cat > "$vdir/bin/yt-dlp" <<EOF
#!/usr/bin/env bash
if [[ "\${1:-}" == "--version" ]]; then echo "$ver"; exit 0; fi
printf '%s\n' "$tag" >> "\${MOCK_VENV_TAG_LOG:-/dev/null}"
echo '[Merger] Merging formats into "/tmp/Venv Clip.mp4"'
exit 0
EOF
    chmod +x "$vdir/bin/yt-dlp"
    cat > "$vdir/bin/pip" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${MOCK_PIP_LOG:-/dev/null}"
# Capture constraints file content when -c is passed
prev=""
for a in "$@"; do
    if [[ "$prev" == "-c" && -f "$a" ]]; then
        cat "$a" > "${MOCK_CONSTRAINT_COPY:-/dev/null}"
    fi
    prev="$a"
done
if [[ "${MOCK_PIP_FAIL_IMPERSONATE:-0}" == "1" && "$*" == *"curl_cffi"* ]]; then
    echo "ERROR: Cannot install curl_cffi without downgrading yt-dlp" >&2
    exit 1
fi
exit 0
EOF
    chmod +x "$vdir/bin/pip"
}

tag_log="$sb/venv_tag.log"
# 49a: Project-local .venv resolved automatically without manual activation
_make_mock_venv "$sb/.venv" "local_venv" "2026.12.12"
MR_ROBOTO_HOME="$sb" HOME="$v_home" TERMUX_VERSION="0.118.0" PATH="$v_path" \
    MOCK_VENV_TAG_LOG="$tag_log" bash "$ROBOTO" "https://example.com/v1" high "$sb/out" >/dev/null
assert_eq "Termux auto-resolves project-local .venv" "local_venv" "$(tail -n 1 "$tag_log")"

# 49b: ~/.venvs/roboto takes precedence over project-local .venv
_make_mock_venv "$v_home/.venvs/roboto" "home_venv" "2026.12.12"
MR_ROBOTO_HOME="$sb" HOME="$v_home" TERMUX_VERSION="0.118.0" PATH="$v_path" \
    MOCK_VENV_TAG_LOG="$tag_log" bash "$ROBOTO" "https://example.com/v2" high "$sb/out" >/dev/null
assert_eq "Termux prefers ~/.venvs/roboto over local .venv" "home_venv" "$(tail -n 1 "$tag_log")"

# 49c: MR_ROBOTO_VENV overrides both ~/.venvs/roboto and .venv
_make_mock_venv "$sb/custom_venv" "override_venv" "2026.12.06"
MR_ROBOTO_HOME="$sb" HOME="$v_home" MR_ROBOTO_VENV="$sb/custom_venv" TERMUX_VERSION="0.118.0" PATH="$v_path" \
    MOCK_VENV_TAG_LOG="$tag_log" bash "$ROBOTO" "https://example.com/v3" high "$sb/out" >/dev/null
assert_eq "Termux honors MR_ROBOTO_VENV override" "override_venv" "$(tail -n 1 "$tag_log")"

# 49d: --update upgrades yt-dlp[default] inside resolved venv without touching bin/
pip_log="$sb/pip.log"
MR_ROBOTO_HOME="$sb" HOME="$v_home" MR_ROBOTO_VENV="$sb/custom_venv" TERMUX_VERSION="0.118.0" PATH="$v_path" \
    MOCK_PIP_LOG="$pip_log" bash "$ROBOTO" --update >/dev/null
assert_contains "Termux --update upgrades yt-dlp[default] in venv" "install --upgrade --upgrade-strategy only-if-needed yt-dlp[default]" "$(cat "$pip_log")"
assert_eq "Termux --update leaves bin/ empty" "0" "$([[ -e "$sb/bin/$TEST_ARCH/yt-dlp" ]] && echo 1 || echo 0)"

# 49e: Optional curl_cffi install pins yt-dlp version via -c constraint to prevent downgrade
: > "$pip_log"
constraint_copy="$sb/constraint_seen.txt"
MR_ROBOTO_HOME="$sb" HOME="$v_home" MR_ROBOTO_VENV="$sb/custom_venv" MR_ROBOTO_INSTALL_IMPERSONATE="yes" \
    TERMUX_VERSION="0.118.0" PATH="$v_path" MOCK_PIP_LOG="$pip_log" MOCK_CONSTRAINT_COPY="$constraint_copy" \
    bash "$ROBOTO" --update >/dev/null
assert_contains "optional curl_cffi install passes -c constraint and only-if-needed" "install --upgrade-strategy only-if-needed -c " "$(cat "$pip_log")"
assert_contains "optional curl_cffi constraint pins PEP440 yt-dlp version" "yt-dlp==2026.12.6" "$(cat "$constraint_copy")"

# 49f: Incompatible optional curl_cffi fails cleanly without breaking existing yt-dlp
set +e
out=$(MR_ROBOTO_HOME="$sb" HOME="$v_home" MR_ROBOTO_VENV="$sb/custom_venv" MR_ROBOTO_INSTALL_IMPERSONATE="yes" \
    MOCK_PIP_FAIL_IMPERSONATE=1 TERMUX_VERSION="0.118.0" PATH="$v_path" MOCK_PIP_LOG="$pip_log" \
    bash "$ROBOTO" --update 2>&1)
rc=$?
set -e
assert_eq "incompatible optional curl_cffi returns non-zero" "1" "$rc"
assert_contains "incompatible optional curl_cffi keeps existing yt-dlp message" "existing yt-dlp kept" "$out"
assert_eq "existing yt-dlp binary preserved after failed optional install" "2026.12.06" "$("$sb/custom_venv/bin/yt-dlp" --version)"

# 49g: Interactive consent decline when yt-dlp is missing does not create venv
v_home_empty="$sb/vhome_empty"
mkdir -p "$v_home_empty"
rc=$(PTY_OUT="$sb/pty_consent.out" PTY_INPUT='n\n' \
    MR_ROBOTO_HOME="$sb" HOME="$v_home_empty" MR_ROBOTO_VENV="$v_home_empty/new_venv" \
    TERMUX_VERSION="0.118.0" PATH="$v_path" \
    python3 "$TMP_ROOT/t_termux_tty/pty_run.py" bash "$ROBOTO")
assert_eq "Termux interactive consent decline exits 1" "1" "$rc"
assert_eq "Termux interactive consent decline does not create venv" "0" "$([[ -d "$v_home_empty/new_venv" ]] && echo 1 || echo 0)"

# 49h: Interactive consent accept installs yt-dlp[default] into the dedicated venv and starts menu
v_home_accept="$sb/vhome_accept"
mkdir -p "$v_home_accept/accepted_venv/bin"
cat > "$v_home_accept/accepted_venv/bin/pip" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${MOCK_ACCEPT_PIP_LOG:-/dev/null}"
target_dir="$(cd "$(dirname "$0")" && pwd)"
cat > "$target_dir/yt-dlp" <<'YTEOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then echo "2026.12.12"; exit 0; fi
exit 0
YTEOF
chmod +x "$target_dir/yt-dlp"
exit 0
EOF
chmod +x "$v_home_accept/accepted_venv/bin/pip"
accept_pip_log="$sb/accept_pip.log"
rc=$(PTY_OUT="$sb/pty_accept.out" PTY_INPUT='y\nq\n' \
    MR_ROBOTO_HOME="$sb" HOME="$v_home_accept" MR_ROBOTO_VENV="$v_home_accept/accepted_venv" \
    TERMUX_VERSION="0.118.0" PATH="$v_path" MOCK_ACCEPT_PIP_LOG="$accept_pip_log" \
    python3 "$TMP_ROOT/t_termux_tty/pty_run.py" bash "$ROBOTO")
assert_eq "Termux interactive consent accept exits 0 cleanly" "0" "$rc"
assert_contains "Termux interactive consent accept installs yt-dlp[default]" "install --upgrade --upgrade-strategy only-if-needed yt-dlp[default]" "$(cat "$accept_pip_log")"
assert_eq "Termux interactive consent accept creates venv yt-dlp" "1" "$([[ -x "$v_home_accept/accepted_venv/bin/yt-dlp" ]] && echo 1 || echo 0)"
assert_contains "Termux interactive consent accept reaches Goodbye" "Goodbye." "$(cat "$sb/pty_accept.out")"

# 50. switch_to_location releases lock and closes inherited FD 9 so nested runs work (ISS-025)
sb=$(make_sandbox t_switch_lock)
nested_log="$sb/nested.log"
cat > "$sb/check_lock_shell" <<'EOF'
#!/usr/bin/env bash
if [[ -e "/proc/$$/fd/9" ]]; then
    echo "fd9=open" >> "$MOCK_NESTED_LOG"
else
    echo "fd9=closed" >> "$MOCK_NESTED_LOG"
fi
if MR_ROBOTO_HOME="$MOCK_NESTED_HOME" MOCK_SCENARIO="single_ok" \
    bash "$MOCK_ROBOTO_BIN" "https://example.com/nested_from_shell" high "$MOCK_NESTED_HOME/out" >/dev/null 2>&1; then
    echo "nested_rc=0" >> "$MOCK_NESTED_LOG"
else
    echo "nested_rc=1" >> "$MOCK_NESTED_LOG"
fi
EOF
chmod +x "$sb/check_lock_shell"

out=$(printf '2\nhttps://example.com/parent_for_l\n%s\nL\nQ\n' "$sb/out" \
    | MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="single_ok" \
      SHELL="$sb/check_lock_shell" MOCK_NESTED_LOG="$nested_log" \
      MOCK_NESTED_HOME="$sb" MOCK_ROBOTO_BIN="$ROBOTO" \
      bash "$ROBOTO" 2>&1)
assert_eq "switch_to_location nested shell flow exits 0" "0" "$?"
assert_contains "switch_to_location closes FD 9 in spawned shell" "fd9=closed" "$(cat "$nested_log")"
assert_contains "switch_to_location allows nested Mr. Roboto run while shell is open" "nested_rc=0" "$(cat "$nested_log")"
assert_contains "switch_to_location returns cleanly to Mr. Roboto" "Returned to Mr. Roboto." "$out"

# 51. Already-downloaded distinction and generic media URL filename collision prevention
sb=$(make_sandbox t_already_and_names)
args_log="$sb/args_names.log"

# 51a: Single already-downloaded file is distinguished from new Download complete!
out=$(MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="already_downloaded" \
    bash "$ROBOTO" "https://example.com/dup1" high "$sb/out" 2>&1)
assert_eq "already-downloaded single file exits 0" "0" "$?"
assert_contains "already-downloaded prints Already downloaded" "Already downloaded" "$out"
assert_eq "already-downloaded does not print Download complete!" "0" "$(grep -c 'Download complete!' <<< "$out" || true)"
assert_contains "already-downloaded saves already-downloaded status in history" '"status": "already-downloaded"' "$(cat "$sb/state/download_history.json")"

# 51b: Playlist with only archive skips reports Already downloaded
out=$(MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="playlist_all_archived" \
    bash "$ROBOTO" "https://www.youtube.com/playlist?list=PLALREADY" high "$sb/out" 2>&1)
assert_eq "all-archived playlist exits 0" "0" "$?"
assert_contains "all-archived playlist prints Already downloaded" "Already downloaded" "$out"
assert_eq "all-archived playlist does not print Download complete!" "0" "$(grep -c 'Download complete!' <<< "$out" || true)"

# 51c: Reddit direct media URLs get stable Reddit media ID to avoid HLSPlaylist/DASH collisions
: > "$args_log"
MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="single_ok" MOCK_ARGS_LOG="$args_log" \
    bash "$ROBOTO" "https://v.redd.it/abc123xyz/HLSPlaylist.m3u8" high "$sb/out" >/dev/null
MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="single_ok" MOCK_ARGS_LOG="$args_log" \
    bash "$ROBOTO" "https://v.redd.it/def456uvw/HLSPlaylist.m3u8" high "$sb/out" >/dev/null
r1=$(sed -n '1p' "$args_log")
r2=$(sed -n '2p' "$args_log")
assert_contains "v.redd.it URL 1 includes stable media ID [abc123xyz]" "--output $sb/out/%(title)s [abc123xyz].%(ext)s" "$r1"
assert_contains "v.redd.it URL 2 includes stable media ID [def456uvw]" "--output $sb/out/%(title)s [def456uvw].%(ext)s" "$r2"

# 51d: Generic CDN direct media URLs get deterministic hash IDs that differ across paths
: > "$args_log"
MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="single_ok" MOCK_ARGS_LOG="$args_log" \
    bash "$ROBOTO" "https://cdn.example.com/clip1/video.mp4" high "$sb/out" >/dev/null
MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="single_ok" MOCK_ARGS_LOG="$args_log" \
    bash "$ROBOTO" "https://cdn.example.com/clip2/video.mp4" high "$sb/out" >/dev/null
MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="single_ok" MOCK_ARGS_LOG="$args_log" \
    bash "$ROBOTO" "https://cdn.example.com/clip1/video.mp4" high "$sb/out" >/dev/null
c1=$(sed -n '1p' "$args_log" | grep -oE '\[[0-9a-f]{8}\]' || true)
c2=$(sed -n '2p' "$args_log" | grep -oE '\[[0-9a-f]{8}\]' || true)
c3=$(sed -n '3p' "$args_log" | grep -oE '\[[0-9a-f]{8}\]' || true)
assert_eq "generic direct URL gets stable 8-hex ID across repeats" "$c1" "$c3"
assert_eq "distinct generic direct URLs get distinct IDs" "1" "$([[ -n "$c1" && -n "$c2" && "$c1" != "$c2" ]] && echo 1 || echo 0)"

# 51e: Direct OGV media URL also receives deterministic 8-hex ID; YouTube URL keeps clean template
: > "$args_log"
MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="single_ok" MOCK_ARGS_LOG="$args_log" \
    bash "$ROBOTO" "https://commons.example.org/files/Trailer.ogv" mobile "$sb/out" >/dev/null
assert_eq "direct OGV URL gets deterministic 8-hex ID" "1" "$(grep -qE -- "--output $sb/out/%\(title\)s \[[0-9a-f]{8}\]\.%\(ext\)s" "$args_log" && echo 1 || echo 0)"

: > "$args_log"
MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="single_ok" MOCK_ARGS_LOG="$args_log" \
    bash "$ROBOTO" "https://youtube.com/watch?v=normal123" high "$sb/out" >/dev/null
assert_contains "YouTube URL preserves clean %(title)s.%(ext)s output template" "--output $sb/out/%(title)s.%(ext)s" "$(cat "$args_log")"

# 52. Generic HTTP 403 separated from auth_failure; Termux drops desktop browser hint
sb=$(make_sandbox t_403_and_termux_auth)
args_log="$sb/args_403.log"

# 52a: Generic HTTP 403 retries 3 times, never triggers cookie auth or sign-in message
set +e
out=$(MR_ROBOTO_HOME="$sb" MOCK_SCENARIO="http_403_generic" MOCK_ARGS_LOG="$args_log" \
    MR_ROBOTO_COOKIES="yes" MR_ROBOTO_COOKIE_BROWSER="firefox" MR_ROBOTO_RETRY_DELAY=0 \
    bash "$ROBOTO" "https://example.com/403clip" high "$sb/out" 2>&1)
rc=$?
set -e
assert_eq "generic HTTP 403 exits 1 after retries" "1" "$rc"
assert_eq "generic HTTP 403 retries all 3 attempts" "3" "$(wc -l < "$args_log")"
assert_eq "generic HTTP 403 never passes --cookies-from-browser" "0" "$(grep -c -- '--cookies-from-browser' "$args_log" || true)"
assert_contains "generic HTTP 403 reports HTTP 403 Forbidden" "HTTP 403 Forbidden" "$out"
assert_eq "generic HTTP 403 does not report sign-in" "0" "$(grep -ci 'sign-in required' <<< "$out" || true)"
assert_eq "generic HTTP 403 preserves session.json for resume" "1" "$([[ -f "$sb/state/session.json" ]] && echo 1 || echo 0)"

# 52b: Termux sign-in failure provides the file option and ignores desktop browser settings
t52_path="$sb/t52path"
t52_home="$sb/t52home"
mkdir -p "$t52_path" "$t52_home"
for cmd in bash python3 mkdir rm find uname date dirname basename cat mv cp chmod awk sed tr head tail mktemp flock wc grep env mkfifo sleep tee setsid stat; do
    p=$(command -v "$cmd" 2>/dev/null || true)
    [[ -n "$p" ]] && ln -sf "$p" "$t52_path/$cmd"
done
cp "$sb/bin/$TEST_ARCH/yt-dlp" "$t52_path/yt-dlp"
cp "$sb/bin/$TEST_ARCH/ffmpeg" "$t52_path/ffmpeg"
cp "$sb/bin/$TEST_ARCH/deno" "$t52_path/deno"
rc=0
: > "$args_log"
out=$(MR_ROBOTO_HOME="$sb" HOME="$t52_home" TERMUX_VERSION="0.118.0" PATH="$t52_path" \
    MOCK_SCENARIO="auth_always_fail" MOCK_ARGS_LOG="$args_log" MR_ROBOTO_RETRY_DELAY=0 \
    MR_ROBOTO_COOKIES=yes MR_ROBOTO_COOKIE_BROWSER=firefox MR_ROBOTO_BRAVE_PROFILE=/unused \
    bash "$ROBOTO" "https://youtube.com/watch?v=private1" high "$sb/out" 2>&1) || rc=$?
assert_eq "Termux explicit auth failure exits 1" "1" "$rc"
assert_contains "Termux sign-in failure suggests the cookie file" "set MR_ROBOTO_COOKIE_FILE" "$out"
assert_eq "Termux sign-in failure gives no desktop browser guidance" "0" "$(grep -Eic 'firefox|brave|chrome|desktop browser' <<< "$out" || true)"
assert_eq "Termux sign-in failure stops after one anonymous attempt" "1" "$(wc -l < "$args_log")"
assert_eq "Termux sign-in failure does not use browser cookies" "0" "$(grep -c -- '--cookies-from-browser' "$args_log" || true)"

rc=0
out=$(MR_ROBOTO_HOME="$sb" HOME="$t52_home" TERMUX_VERSION="0.118.0" PATH="$t52_path" \
    MOCK_SCENARIO="bot_auth_error" bash "$ROBOTO" "https://youtube.com/watch?v=bot1" high "$sb/out" 2>&1) || rc=$?
assert_eq "Termux bot verification exits 1" "1" "$rc"
assert_contains "Termux reports bot verification" "site requested bot verification" "$out"
assert_eq "Termux bot verification gives no browser or cookie advice" "0" "$(grep -Eic 'firefox|brave|chrome|MR_ROBOTO_COOKIE_FILE' <<< "$out" || true)"

# 53. Classify terminal diagnostics and preserve state according to retry policy
sb=$(make_sandbox t_failures)
args_log="$sb/args.log"
js_warning='WARNING: [youtube] clip: n challenge solving failed: Some formats may be missing.'
while IFS='|' read -r label attempts message diagnostic; do
    : > "$args_log"
    rm -f "$sb/state/session.json"
    rc=0
    out=$(MR_ROBOTO_HOME="$sb" MOCK_SCENARIO=diagnostic_error MOCK_ARGS_LOG="$args_log" \
        MOCK_DIAGNOSTIC="$(printf '%b' "$diagnostic")" MR_ROBOTO_RETRY_DELAY=0 \
        MR_ROBOTO_COOKIE_BROWSER=firefox \
        bash "$ROBOTO" "https://youtube.com/watch?v=clip" high "$sb/out" 2>&1) || rc=$?
    assert_eq "$label exits 1" "1" "$rc"
    assert_eq "$label attempt count" "$attempts" "$(wc -l < "$args_log")"
    assert_contains "$label reports the failure" "$message" "$out"
    assert_eq "$label preserves state" "1" "$([[ -f "$sb/state/session.json" ]] && echo 1 || echo 0)"
done <<EOF
HTTP 429|1|request rate limited|ERROR: HTTP Error 429: Too Many Requests
Explicit rate limit|1|request rate limited|ERROR: [youtube] clip: Rate limit exceeded.
JS warning and format failure|1|JavaScript challenge could not be solved|$js_warning\nERROR: Requested format is not available
JS extraction error|1|JavaScript challenge could not be solved|ERROR: [youtube] clip: Signature solving failed.
JS warning with HTTP 403|3|HTTP 403 Forbidden|$js_warning\nERROR: unable to download video data: HTTP Error 403: Forbidden
Socket timeout|3|temporary network or server error|ERROR: [youtube] clip: Read timed out
HTTP 503|3|temporary network or server error|ERROR: [youtube] clip: HTTP Error 503: Service Unavailable
Explicit auth with HTTP 403|1|Set MR_ROBOTO_COOKIES=yes|ERROR: [youtube] clip: HTTP Error 403: LOGIN_REQUIRED
EOF

rc=0
out=$(MR_ROBOTO_HOME="$sb" HOME="$t52_home" TERMUX_VERSION="0.118.0" PATH="$t52_path" \
    MOCK_SCENARIO=diagnostic_error MOCK_DIAGNOSTIC="$js_warning" \
    bash "$ROBOTO" "https://youtube.com/watch?v=clip" high "$sb/out" 2>&1) || rc=$?
assert_eq "Termux JS failure exits 1" "1" "$rc"
assert_contains "Termux JS failure suggests checking Node.js" "Check Node.js" "$out"

# 54. Cookie file is opt-in, private, and kept out of logs and resume state
sb=$(make_sandbox t_cookie_file)
args_log="$sb/args.log"
cookie_file="$sb/private cookies.txt"
fixture=$'# Netscape HTTP Cookie File\n#HttpOnly_.example.com\tTRUE\t/\tTRUE\t0\tfixture\tfixture-cookie-value'
(umask 077; printf '%s\n' "$fixture" > "$cookie_file")

MR_ROBOTO_HOME="$sb" MOCK_ARGS_LOG="$args_log" MR_ROBOTO_COOKIES=yes MR_ROBOTO_COOKIE_BROWSER=firefox \
    bash "$ROBOTO" "https://example.com/clip" high "$sb/out" >/dev/null
assert_contains "default run disables both cookie sources" "--no-cookies --no-cookies-from-browser" "$(cat "$args_log")"

: > "$args_log"
out=$(MR_ROBOTO_HOME="$sb" HOME="$t52_home" TERMUX_VERSION="0.118.0" PATH="$t52_path" \
    MOCK_SCENARIO=cookie_file_ok MOCK_ARGS_LOG="$args_log" MR_ROBOTO_COOKIE_FILE="$cookie_file" \
    bash "$ROBOTO" "https://example.com/clip" high "$sb/out" 2>&1)
assert_contains "Termux cookie file works on the first attempt" "Download complete!" "$out"
assert_eq "Termux cookie file uses one attempt" "1" "$(wc -l < "$args_log")"
assert_contains "file mode ignores yt-dlp config and disables browser cookies" "--ignore-config --cookies" "$(cat "$args_log")"
assert_contains "file mode disables browser cookie extraction" "--no-cookies-from-browser" "$(cat "$args_log")"
assert_eq "cookie file writeback only affects temporary copy" "$fixture" "$(cat "$cookie_file")"

rc=0
: > "$args_log"
out=$(MR_ROBOTO_HOME="$sb" MOCK_SCENARIO=cookie_file_auth_failure MOCK_ARGS_LOG="$args_log" \
    MR_ROBOTO_COOKIE_FILE="$cookie_file" MR_ROBOTO_COOKIES=yes MR_ROBOTO_COOKIE_BROWSER=firefox \
    bash "$ROBOTO" "https://example.com/private" high "$sb/out" 2>&1) || rc=$?
assert_eq "cookie file auth rejection exits 1" "1" "$rc"
assert_eq "cookie file auth rejection does not retry with browser cookies" "1" "$(wc -l < "$args_log")"
assert_contains "cookie file auth rejection suggests checking access" "current session with access" "$out"
assert_eq "cookie path and value are absent from terminal output, logs and state" "0" \
    "$(grep -F -e "$cookie_file" -e 'fixture-cookie-value' "$sb"/logs/session_*.log "$sb/state/session.json" - <<< "$out" | wc -l)"
assert_eq "temporary cookie copies are removed" "" "$(find "$sb/cache" -name cookies.txt -print)"
saved_state=$(cat "$sb/state/session.json")

mkfifo "$sb/not-a-file"
printf '%s\n' "$fixture" 'malformed-sensitive-row' > "$sb/malformed.txt"
chmod 600 "$sb/malformed.txt"
cp "$cookie_file" "$sb/unreadable.txt"
chmod 000 "$sb/unreadable.txt"
chmod 644 "$cookie_file"
for invalid_file in "$sb/missing.txt" "$sb/not-a-file" "$sb/malformed.txt" "$sb/unreadable.txt" "$cookie_file"; do
    rc=0
    : > "$args_log"
    out=$(MR_ROBOTO_HOME="$sb" MOCK_ARGS_LOG="$args_log" MR_ROBOTO_COOKIE_FILE="$invalid_file" \
        bash "$ROBOTO" "https://example.com/clip" high "$sb/out" 2>&1) || rc=$?
    assert_eq "invalid cookie file (${invalid_file##*/}) exits 1" "1" "$rc"
    assert_contains "invalid cookie file gives private Netscape file guidance" "readable Netscape cookie file" "$out"
    assert_eq "invalid cookie file stops before yt-dlp download" "0" "$(wc -l < "$args_log")"
    assert_eq "invalid cookie file preserves previous resume state" "$saved_state" "$(cat "$sb/state/session.json")"
done
assert_eq "malformed cookie row is not exposed" "0" "$(grep -F -e 'malformed-sensitive-row' -e 'fixture-cookie-value' "$sb"/logs/session_*.log - <<< "$out" | wc -l)"

echo ""
printf 'Test results: %d passed, %d failed\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
