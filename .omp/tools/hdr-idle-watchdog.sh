#!/bin/bash
# Controlled HDR-idle watchdog. Run only during the Stage 0 memory experiment.
# Usage: .omp/tools/hdr-idle-watchdog.sh <PS5Stream PID> [WindowServer PID]
#
# Sampling is intentionally split:
#   - every 2 s: ps RSS + vm.swapusage + compressor pages (cheap, no suspension)
#   - every 15 s: top MEM/CMPRS for PS5Stream and WindowServer (non-suspending)
#   - every 30 s: footprint for both processes
#   - on red line: one vmmap -summary, heartbeat snapshot, then kill -9
set -u

PS5_PID="${1:-}"
if [ -z "$PS5_PID" ] || ! kill -0 "$PS5_PID" 2>/dev/null; then
    echo "usage: $0 <live PS5Stream PID> [WindowServer PID]" >&2
    exit 2
fi

WS_PID="${2:-$(pgrep -x WindowServer | head -1)}"
STAMP="$(date +%Y%m%d-%H%M%S)"
LOG="$HOME/Library/Logs/ps5stream-watchdog-$STAMP.log"
INCIDENT="$HOME/Library/Logs/ps5stream-incident-$STAMP.log"
APP_LIMIT_MB=1536
WS_DELTA_LIMIT_MB=1536
SWAP_DELTA_LIMIT_MB=2048
COMP_DELTA_LIMIT_MB=4096

sudo -n true 2>/dev/null && SUDO_OK=1 || SUDO_OK=0

rss_mb() {
    local pid="$1" value
    value="$(ps -o rss= -p "$pid" 2>/dev/null | tr -d ' ')"
    if [ -n "$value" ]; then
        echo $((value / 1024))
    else
        echo 0
    fi
}

swap_used_mb() {
    local value
    value="$(sysctl -n vm.swapusage 2>/dev/null | awk '{for (i = 1; i <= NF; i++) if ($i == "used") { print $(i + 2); exit }}' | tr -d 'M')"
    case "$value" in
        ''|*[!0-9.]*) echo 0 ;;
        *) echo "${value%.*}" ;;
    esac
}

compressor_mb() {
    vm_stat 2>/dev/null | awk '
        /page size of/ {
            for (i = 1; i <= NF; i++) if ($i == "of") { p = $(i + 1); gsub(/[^0-9]/, "", p) }
        }
        /Pages occupied by compressor/ {
            c = $NF; gsub(/[^0-9]/, "", c)
        }
        END {
            if (p == "" || c == "") print 0
            else printf "%.0f", c * p / 1048576
        }'
}

top_snapshot() {
    echo "--- top $(date +%H:%M:%S) ---"
    top -l 1 -stats pid,command,mem,cmprs -o mem -n 20 2>/dev/null \
        | grep -E 'PS5Stream|WindowServer' || true
}
top_mem_values() {
    awk '
        function mb(v) {
            if (v ~ /G$/) { gsub(/[^0-9.]/, "", v); return v * 1024 }
            gsub(/[^0-9.]/, "", v); return v + 0
        }
        $2 == "PS5Stream" { app = mb($3) }
        $2 == "WindowServer" { ws = mb($3) }
        END { printf "%d %d\n", app + 0, ws + 0 }
    '
}

capture_incident() {
    local reason="$1" app="$2" ws="$3" swap="$4" comp="$5"
    {
        echo "=== $(date) ==="
        echo "reason: $reason"
        echo "PS5 pid=$PS5_PID rss=${app}MB; WindowServer pid=${WS_PID:-none} rss=${ws}MB; swap=${swap}MB; compressor=${comp}MB"
        echo "--- vmmap PS5Stream ---"
        vmmap -summary "$PS5_PID" 2>&1 || true
        if [ -n "$WS_PID" ]; then
            echo "--- vmmap WindowServer (sudo -n) ---"
            sudo -n vmmap -summary "$WS_PID" 2>&1 || echo "sudo -n unavailable"
        fi
        echo "--- heartbeat ---"
        cat /tmp/ps5stream.heartbeat 2>/dev/null || true
        echo "--- top ---"
        top_snapshot
        echo
    } >> "$INCIDENT"
}

APP0="$(rss_mb "$PS5_PID")"
WS0=0
[ -n "$WS_PID" ] && WS0="$(rss_mb "$WS_PID")"
SWAP0="$(swap_used_mb)"
COMP0="$(compressor_mb)"
WS_MEM0=0
TOP_APP_MEM=0
TOP_WS_MEM=0
LAST_TOP=0
LAST_FOOTPRINT=0
TOP_BASELINE="$(top_snapshot)"
read -r _ WS_MEM0 <<< "$(printf '%s\n' "$TOP_BASELINE" | top_mem_values)"

{
    echo "start $(date)"
    echo "PS5 pid=$PS5_PID baseline=${APP0}MB"
    echo "WindowServer pid=${WS_PID:-none} baseline=${WS0}MB"
    echo "swap baseline=${SWAP0}MB"
    echo "compressor baseline=${COMP0}MB"
    echo "WindowServer top MEM baseline=${WS_MEM0}MB"
} | tee "$LOG"

while kill -0 "$PS5_PID" 2>/dev/null; do
    APP="$(rss_mb "$PS5_PID")"
    WS=0
    [ -n "$WS_PID" ] && WS="$(rss_mb "$WS_PID")"
    SWAP="$(swap_used_mb)"
    COMP="$(compressor_mb)"
    NOW="$(date +%H:%M:%S)"
    echo "$NOW app=${APP}MB ws=${WS}MB swap=${SWAP}MB comp=${COMP}MB" >> "$LOG"

    if [ $((SECONDS - LAST_TOP)) -ge 15 ]; then
        LAST_TOP=$SECONDS
        TOP_BASELINE="$(top_snapshot)"
        printf '%s\n' "$TOP_BASELINE" >> "$LOG"
        read -r TOP_APP_MEM TOP_WS_MEM <<< "$(printf '%s\n' "$TOP_BASELINE" | top_mem_values)"
        echo "top mem app=${TOP_APP_MEM}MB ws=${TOP_WS_MEM}MB" >> "$LOG"
    fi

    REASON=""
    [ "$APP" -ge $((APP0 + APP_LIMIT_MB)) ] && REASON="${REASON:-PS5Stream RSS +${APP_LIMIT_MB}MB}"
    [ -n "$WS_PID" ] && [ "$WS" -ge $((WS0 + WS_DELTA_LIMIT_MB)) ] && REASON="${REASON:-WindowServer RSS +${WS_DELTA_LIMIT_MB}MB}"
    [ "$SWAP" -ge $((SWAP0 + SWAP_DELTA_LIMIT_MB)) ] && REASON="${REASON:-swap +${SWAP_DELTA_LIMIT_MB}MB}"
    [ "$COMP" -ge $((COMP0 + COMP_DELTA_LIMIT_MB)) ] && REASON="${REASON:-compressor +${COMP_DELTA_LIMIT_MB}MB}"
    [ "$TOP_APP_MEM" -ge 1536 ] && REASON="${REASON:-PS5Stream top MEM ${TOP_APP_MEM}MB >= 1536MB}"
    [ "$WS_MEM0" -gt 0 ] && [ "$TOP_WS_MEM" -ge $((WS_MEM0 + 2048)) ] && REASON="${REASON:-WindowServer top MEM +2048MB}"

    if [ -n "$REASON" ]; then
        echo "RED LINE: $REASON" | tee -a "$LOG"
        capture_incident "$REASON" "$APP" "$WS" "$SWAP" "$COMP"
        kill -9 "$PS5_PID" 2>/dev/null || true
        echo "killed $PS5_PID; incident=$INCIDENT" | tee -a "$LOG"
        exit 0
    fi


    if [ $((SECONDS - LAST_FOOTPRINT)) -ge 30 ]; then
        LAST_FOOTPRINT=$SECONDS
        if command -v footprint >/dev/null 2>&1; then
            echo "--- footprint app $(date +%H:%M:%S) ---" >> "$LOG"
            footprint -p "$PS5_PID" >> "$LOG" 2>&1 || true
            if [ -n "$WS_PID" ] && [ "$SUDO_OK" -eq 1 ]; then
                echo "--- footprint WindowServer $(date +%H:%M:%S) ---" >> "$LOG"
                sudo -n footprint -p "$WS_PID" >> "$LOG" 2>&1 || true
            fi
        fi
    fi

    sleep 2
done

echo "PS5Stream $PS5_PID exited; log=$LOG" | tee -a "$LOG"
