#!/usr/bin/env bash
# Gate for every task: package tests, iOS build + tests on an iPhone simulator, swift-format lint,
# strap auth key scan. Prints a short summary; full logs go to build/verify/.
# SIM_ID chooses the simulator. TEST_LANGUAGES="pl en" runs the iOS tests again with the app in English
# (needed after a change of texts or screens); with SIM_ID_EN, another simulator, both runs go at the same time.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT" || exit 1
LOG_DIR="$ROOT/build/verify"
mkdir -p "$LOG_DIR"
FAIL=0

step() { # name, log file, command...
    local name="$1" log="$2"
    shift 2
    local start=$SECONDS
    if "$@" >"$log" 2>&1; then
        printf 'PASS  %-14s (%ss)\n' "$name" "$((SECONDS - start))"
    else
        printf 'FAIL  %-14s (%ss) log: %s\n' "$name" "$((SECONDS - start))" "${log#"$ROOT"/}"
        { grep -E '(error:|\*\* .* FAILED \*\*|failed|FAIL|✘|^[[:space:]]+-\[)' "$log" || tail -n 5 "$log"; } | head -n 15 | sed 's/^/      /'
        return 1
    fi
}

# A strap auth key is 32 hex characters. Scans tracked and not yet added files; prints only
# file:line so the value never reaches a log. .claude/skills/ holds managed third-party data.
no_hex_keys() {
    local hits status
    hits="$(git grep --untracked -nIE '(^|[^0-9A-Fa-f])[0-9A-Fa-f]{32}([^0-9A-Fa-f]|$)' -- . \
        ':(exclude)third_party' ':(exclude)*Tests/*' ':(exclude).claude/skills')"
    status=$?
    [ "$status" -eq 1 ] && return 0
    [ "$status" -ne 0 ] && return "$status"
    echo "error: possible strap key (32 hex characters):"
    printf '%s\n' "$hits" | cut -d: -f1,2
    return 1
}

step "secret scan" "$LOG_DIR/secrets.log" no_hex_keys || FAIL=1

# --- iOS simulator -----------------------------------------------------------
SIM_ID="${SIM_ID:-$(xcrun simctl list devices available -j | /usr/bin/python3 -c '
import json, re, sys
devs = json.load(sys.stdin)["devices"]
# Plain "iOS-X-Y" runtimes only: device-specific ones (iOS-27-2-iPhone19-4) are foldable variants.
runtimes = {k: m for k in devs if (m := re.search(r"\.iOS-(\d+)-(\d+)$", k))}
ios = sorted(runtimes, key=lambda k: [int(n) for n in runtimes[k].groups()], reverse=True)
for rt in ios:
    phones = [d for d in devs[rt] if d["name"].startswith("iPhone")]
    booted = [d for d in phones if d["state"] == "Booted"]
    pick = (booted or phones)
    if pick:
        print(pick[0]["udid"]); break
')}"

# --- Package tests and lint, in parallel with the Xcode build -----------------
step "package tests" "$LOG_DIR/package.log" swift test --package-path Packages/HelioKit &
PACKAGE_PID=$!

step "swift-format" "$LOG_DIR/format.log" xcrun swift-format lint --strict --recursive \
    Packages/HelioKit/Package.swift Packages/HelioKit/Sources Packages/HelioKit/Tests \
    ios/HelioMonitor ios/HelioMonitorTests &
FORMAT_PID=$!

if [ -z "$SIM_ID" ]; then
    echo "FAIL  no available iPhone simulator"
    FAIL=1
else
    XB=(xcodebuild -project ios/HelioMonitor.xcodeproj -scheme HelioMonitor
        -derivedDataPath build/DerivedData -quiet)
    # An incremental build can leave an old string catalog of the package in the app: keys on the screen instead of
    # texts. The resource bundles are small, so they are made anew each time.
    rm -rf build/DerivedData/Build/Products/*/HelioKit_*.bundle \
        build/DerivedData/Build/Products/*/*.{app,xctest}/HelioKit_*.bundle \
        build/DerivedData/Build/Intermediates.noindex/HelioKit.build/*/HelioKit_*.build
    if step "ios build" "$LOG_DIR/build.log" "${XB[@]}" -destination "platform=iOS Simulator,id=$SIM_ID" \
        build-for-testing; then
        TEST_PIDS=()
        for language in ${TEST_LANGUAGES:-pl}; do
            case "$language" in
                pl) sim="$SIM_ID" region=PL ;;
                en) sim="${SIM_ID_EN:-$SIM_ID}" region=US ;;
                *) echo "FAIL  unknown language $language"; FAIL=1; continue ;;
            esac
            step "ios tests $language" "$LOG_DIR/test-$language.log" "${XB[@]}" \
                -destination "platform=iOS Simulator,id=$sim" -testLanguage "$language" -testRegion "$region" \
                test-without-building &
            TEST_PIDS+=($!)
            # Two runs on one simulator would disturb each other.
            [ "${SIM_ID_EN:-$SIM_ID}" = "$SIM_ID" ] && { wait "$!" || FAIL=1; TEST_PIDS=(); }
        done
        for pid in ${TEST_PIDS[@]+"${TEST_PIDS[@]}"}; do wait "$pid" || FAIL=1; done
    else
        FAIL=1
    fi
fi

wait "$PACKAGE_PID" || FAIL=1
wait "$FORMAT_PID" || FAIL=1

if [ $FAIL -eq 0 ]; then echo "verify: OK"; else echo "verify: FAILED"; fi
exit $FAIL
