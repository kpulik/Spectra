#!/bin/bash
# Measures a deterministic, menu-bar-only Spectra session. Defaults to three hours with
# one sample every ten seconds after a one-minute warm-up.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TASK_CACHE_ROOT="${SPECTRA_OVERHEAD_CACHE_ROOT:-/private/tmp/spectra-overhead-cache}"
mkdir -p "$TASK_CACHE_ROOT/clang" "$TASK_CACHE_ROOT/swift"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$TASK_CACHE_ROOT/clang}"
export SWIFT_MODULECACHE_PATH="${SWIFT_MODULECACHE_PATH:-$TASK_CACHE_ROOT/swift}"
DURATION_SECONDS="${1:-10800}"
INTERVAL_SECONDS="${2:-10}"
WARMUP_SECONDS="${3:-60}"
REPORT="${4:-$ROOT/build/spectra-overhead.csv}"
SUMMARY="${REPORT%.csv}.summary.txt"
APP_EXECUTABLE="$ROOT/build/Spectra.app/Contents/MacOS/Spectra"
PROBE="$ROOT/build/overhead-probe"

for value in "$DURATION_SECONDS" "$INTERVAL_SECONDS" "$WARMUP_SECONDS"; do
    if ! [[ "$value" =~ ^[0-9]+$ ]] || [ "$value" -eq 0 ]; then
        echo "duration, interval, and warm-up must be positive whole seconds" >&2
        exit 2
    fi
done
if [ ! -x "$APP_EXECUTABLE" ]; then
    echo "build/Spectra.app is missing; run Scripts/build-app.sh release first" >&2
    exit 2
fi

mkdir -p "$(dirname "$REPORT")"
xcrun swiftc -O "$ROOT/Scripts/OverheadProbe.swift" -framework IOKit -o "$PROBE"

"$APP_EXECUTABLE" --benchmark-background >/dev/null 2>&1 &
SPECTRA_PID=$!
cleanup() {
    if kill -0 "$SPECTRA_PID" 2>/dev/null; then
        kill -TERM "$SPECTRA_PID" 2>/dev/null || true
        wait "$SPECTRA_PID" 2>/dev/null || true
    fi
}
trap cleanup EXIT INT TERM

sleep "$WARMUP_SECONDS"
echo "timestamp,cpu_nanoseconds,physical_footprint_bytes,threads,idle_wakeups,disk_read_bytes,disk_written_bytes,battery_remaining_mah,battery_full_charge_mah,battery_amperage_ma,battery_voltage_mv,external_power" > "$REPORT"

STARTED=$(date +%s)
while kill -0 "$SPECTRA_PID" 2>/dev/null; do
    NOW=$(date +%s)
    if [ $((NOW - STARTED)) -ge "$DURATION_SECONDS" ]; then
        break
    fi
    "$PROBE" "$SPECTRA_PID" >> "$REPORT"
    sleep "$INTERVAL_SECONDS"
done

# A run that ends early still holds usable samples, so summarise them rather than discarding
# the session. How Spectra ended decides what the samples mean: a clean exit means something
# asked it to quit, which contaminates the measurement without implicating the app, while a
# signal means the app itself died and the run is evidence of a fault.
COMPLETED=1
STATUS_NOTE="COMPLETE: ran the requested ${DURATION_SECONDS}s."
if ! kill -0 "$SPECTRA_PID" 2>/dev/null; then
    COMPLETED=0
    CHILD_STATUS=0
    wait "$SPECTRA_PID" 2>/dev/null || CHILD_STATUS=$?
    OBSERVED=$(( $(date +%s) - STARTED ))
    if [ "$CHILD_STATUS" -gt 128 ]; then
        SIGNAL=$((CHILD_STATUS - 128))
        # SIGTERM and SIGINT are how a person or a script stops a process; anything else
        # reaching the app is the app going down on its own.
        if [ "$SIGNAL" -eq 15 ] || [ "$SIGNAL" -eq 2 ]; then
            STATUS_NOTE="INCOMPLETE: Spectra was terminated by signal ${SIGNAL} after ${OBSERVED}s of ${DURATION_SECONDS}s. Something stopped the app, so the session was not the deterministic one this measures and the figures below are not a valid release artifact."
        else
            STATUS_NOTE="INCOMPLETE: Spectra died on signal ${SIGNAL} after ${OBSERVED}s of ${DURATION_SECONDS}s. Treat this as a Spectra fault."
        fi
    else
        STATUS_NOTE="INCOMPLETE: Spectra exited cleanly (status ${CHILD_STATUS}) after ${OBSERVED}s of ${DURATION_SECONDS}s. Something quit the app, so the session was not the deterministic one this measures. The figures below describe the samples taken, and are not a valid release artifact."
    fi
fi

{ echo "$STATUS_NOTE"; echo; } > "$SUMMARY"

awk -F, '
    NR == 2 {
        firstTime=$1; firstCPU=$2; firstWake=$5; firstCapacity=$8;
        minMemory=$3; maxMemory=$3; totalMemory=$3; samples=1;
        firstExternal=$12; voltageTotal=$11; voltageSamples=($11 != ""); next
    }
    NR > 2 {
        lastTime=$1; lastCPU=$2; lastWake=$5; lastCapacity=$8; lastExternal=$12;
        if ($3 < minMemory) minMemory=$3;
        if ($3 > maxMemory) maxMemory=$3;
        totalMemory += $3; samples++;
        if ($11 != "") { voltageTotal += $11; voltageSamples++ }
    }
    END {
        elapsed=lastTime-firstTime;
        if (samples < 2 || elapsed <= 0) {
            print "Insufficient samples"; exit 1
        }
        printf "Samples: %d\nElapsed: %.1f seconds\n", samples, elapsed;
        printf "Average CPU: %.3f%% of one core\n", (lastCPU-firstCPU)/1000000000/elapsed*100;
        printf "Average physical footprint: %.1f MiB (not publishable, see the footprint caveat in QA_ACCEPTANCE.md)\n", totalMemory/samples/1048576;
        printf "Minimum physical footprint: %.1f MiB\n", minMemory/1048576;
        printf "Maximum physical footprint: %.1f MiB\n", maxMemory/1048576;
        printf "Idle wakeups: %.3f per second\n", (lastWake-firstWake)/elapsed;
        if (firstExternal == "false" && lastExternal == "false" && firstCapacity != "" && lastCapacity != "" && voltageSamples > 0) {
            avgVoltage=voltageTotal/voltageSamples;
            printf "Whole machine battery energy change: %.3f Wh (the machine, not Spectra; no battery cost is attributed to Spectra, see LIMITATIONS.md)\n", (firstCapacity-lastCapacity)*avgVoltage/1000000;
        } else {
            print "Whole machine battery energy change: unavailable because external power was connected or battery telemetry was missing";
        }
    }
' "$REPORT" >> "$SUMMARY" || true

cat "$SUMMARY"
echo "Raw samples: $REPORT"
echo "Summary: $SUMMARY"

[ "$COMPLETED" -eq 1 ] || exit 1
