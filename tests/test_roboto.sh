#!/usr/bin/env bash
# Automated mock test suite for roboto.sh (no network required).
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROBOTO="$REPO_ROOT/roboto.sh"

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

    cat > "$dir/bin/$TEST_ARCH/yt-dlp" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then
    echo "2026.11.01-mock"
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
    playlist_bot_then_ok)
        echo '[download] Downloading playlist: Bot List'
        if [[ "$*" == *"--cookies-from-browser"* ]]; then
            echo '[download] item1: has already been recorded in the archive'
            echo '[Merger] Merging formats into "/tmp/Item Two.mp4"'
            exit 0
        fi
        echo '[Merger] Merging formats into "/tmp/Item One.mp4"'
        echo "ERROR: [youtube] x2: Sign in to confirm you're not a bot."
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
        echo "ERROR: [youtube] t1: Sign in to confirm you're not a bot."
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
assert_eq "clears session.json after failed cookie auth" "0" "$([[ -f "$sb/state/session.json" ]] && echo 1 || echo 0)"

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

# 19. Playlist hitting bot-check mid-run escalates to browser cookies
sb=$(make_sandbox t_pl_bot)
args_log="$sb/args.log"
MR_ROBOTO_HOME="$sb" MR_ROBOTO_COOKIES="yes" MR_ROBOTO_COOKIE_BROWSER="brave:/tmp/b" \
    MOCK_SCENARIO="playlist_bot_then_ok" MOCK_ARGS_LOG="$args_log" \
    bash "$ROBOTO" "https://youtube.com/playlist?list=PLbot" high "$sb/out" >/dev/null
assert_eq "playlist bot-check escalates to attempt 2" "2" "$(wc -l < "$args_log")"
assert_contains "playlist bot-check retry uses cookies" "--cookies-from-browser brave:/tmp/b" "$(tail -n 1 "$args_log")"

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

echo ""
printf 'Test results: %d passed, %d failed\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
