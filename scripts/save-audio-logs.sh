#!/bin/bash
set -uo pipefail

# Saves the recent log entries of the fork and of coreaudiod to a local folder, for
# looking into an audio dropout later. Run it right after the dropout: macOS keeps
# these entries for about half a day, and info-level entries only for minutes.
#
# Usage: ./scripts/save-audio-logs.sh [minutes] [note]
#   minutes  how far back to save, default 60
#   note     a few words on what happened, stored next to the logs
#
# The files stay on this Mac, in ~/Library/Logs/FineTune Fork/. They contain app names,
# device names and device UIDs, so remove those before sharing a file.

MINUTES="${1:-60}"
NOTE="${2:-}"
case "$MINUTES" in
    ''|*[!0-9]*) echo "Usage: $0 [minutes] [note]" >&2; exit 1 ;;
esac

SUBSYSTEM="com.adschfr.FineTuneFork"
STAMP="$(date '+%Y-%m-%d_%H-%M-%S')"
OUT="$HOME/Library/Logs/FineTune Fork/$STAMP"
mkdir -p "$OUT"

# zsh and bash both have their own `log`, so the full path is needed
save() {
    /usr/bin/log show --last "${MINUTES}m" --info --debug --style compact \
        --predicate "$2" 2>/dev/null | gzip > "$OUT/$1.log.gz"
}

echo "==> Saving the last $MINUTES minutes to $OUT ..."
save finetune "subsystem == \"$SUBSYSTEM\""
save coreaudiod 'process == "coreaudiod"'
save bluetooth 'process == "bluetoothd" AND (eventMessage CONTAINS[c] "audio" OR eventMessage CONTAINS[c] "a2dp" OR eventMessage CONTAINS[c] "hfp")'

APP="/Applications/FineTune Fork.app/Contents/Info.plist"
{
    echo "saved:   $(date '+%Y-%m-%d %H:%M:%S %z')"
    echo "window:  last $MINUTES minutes"
    echo "macOS:   $(sw_vers -productVersion) ($(sw_vers -buildVersion))"
    if [ -f "$APP" ]; then
        echo "app:     $(plutil -extract CFBundleShortVersionString raw -o - "$APP" 2>/dev/null) ($(plutil -extract CFBundleVersion raw -o - "$APP" 2>/dev/null))"
    fi
    echo "running: $(pgrep -x FineTune >/dev/null && echo yes || echo no)"
    [ -n "$NOTE" ] && echo "note:    $NOTE"
} > "$OUT/info.txt"

for f in "$OUT"/*.log.gz; do
    printf '    %-18s %6s lines\n' "$(basename "$f")" "$(gzip -dc "$f" | wc -l | tr -d ' ')"
done
echo "Done. Read a file with: gzip -dc \"$OUT/finetune.log.gz\" | less"
