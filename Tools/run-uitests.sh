#!/usr/bin/env bash
# Runs the UI tests (taps in the native editor) against the dev instance, then checks via the API what reached
# the server. Screenshots of the runs end up in Tools/.cache/uitests-attachments/.
#
#   Tools/run-uitests.sh                        # iPhone 18 Pro simulator
#   DEVICE="iPad Pro 11-inch (M5)" Tools/run-uitests.sh
#   UDID=<device UDID> Tools/run-uitests.sh     # on the connected iPhone (server <mac>.local:$PORT)
#   ONLY=TypingUITests/test16_ExitListKeepsKeyboard,HomeUITests Tools/run-uitests.sh   # selected tests and their checks
#   SHOTS_DIR=Tools/.cache/shots Tools/run-uitests.sh                                 # screenshots as files too
#   AREA=auto Tools/run-uitests.sh      # the tests for the files changed since origin/main (Tools/uitest_areas.py)
#   AREA=schnell Tools/run-uitests.sh   # one app area: schnell (10 core tests), editor, bloecke, seiten, datenbanken, server
#   PORT=3001 Tools/run-uitests.sh      # against the Docmost 0.97 dev instance (~/Repositories/docmost-dev-097)
#   PORT=3002 Tools/run-uitests.sh      # against the Docmost 0.98 dev instance (~/Repositories/docmost-dev-098)
#   PORT=3003 Tools/run-uitests.sh      # against the Docmost 0.98.1 dev instance (~/Repositories/docmost-dev-0981)
#   PORT=3004 Tools/run-uitests.sh      # against the Docmost 0.98.2 dev instance (~/Repositories/docmost-dev-0982)
#   PORT=3005 Tools/run-uitests.sh      # against the Docmost 0.99.0 dev instance (~/Repositories/docmost-dev-099)
#
# Each run makes its test page anew: "Editor-Test" at the root of the space "demo" (DOCMOST_UITEST_PAGE_TITLE,
# DOCMOST_UITEST_SPACE_SLUG). A page of that title there from an earlier run is deleted for good, with its subpages.
#
# Up to five tests that failed, or whose server checks did, run once more by themselves on a new page. The run fails
# either way: with 2 if they passed then (flaky, not green), else with 1. RERUN=no leaves the second run out, as does a
# check that broke (what it would have found is unknown). What a
# failed run recorded stays as Tools/.cache/uitests-failed-<stamp>.xcresult, the last three of them.
set -euo pipefail
cd "$(dirname "$0")/.."
# What a run leaves is this user's only: the result bundle (XCTest writes every typed text into its activities, the
# password test12 signs in with among them), the logs and the screenshots stay after the run. The password isn't
# pasted instead: the Simulator syncs its pasteboard with the Mac's.
umask 077
mkdir -p Tools/.cache && chmod 700 Tools/.cache

# The areas and their tests: Tools/uitest_areas.py. While working, the touched area's; before a release, the whole suite
# (no AREA, no ONLY).
if [ -n "${AREA:-}" ]; then
  ONLY=$(Tools/uitest_areas.py "$AREA")
  [ -n "$ONLY" ] || { echo "No UI test covers what changed"; exit 0; }
fi
# The tests that run decide on the test data and the server checks too (Tools/uitest_checks.py).
export ONLY="${ONLY:-}"

# What runs beside the script ends with it, however it ends.
cleanup() {
  # Waited for once ended: bash then doesn't print the job's whole text as "Terminated".
  for job in "${KEYBOARD_KEEPER:-}" "${WATCHDOG:-}"; do [ -z "$job" ] || { kill "$job"; wait "$job"; } 2> /dev/null || true; done
  [ -z "${COLLEAGUE:-}" ] || rm -rf "$COLLEAGUE"
  [ -z "${LOCKS[*]-}" ] || rm -rf "${LOCKS[@]}"
}
trap cleanup EXIT

# take <lock> <what>: ends the run if another one has it. Two runs at once need a checkout (their results and builds), a
# server (each deletes the other's test page) and a simulator each. A lock left by a run that was killed goes with the
# next run.
LOCKS=()
take() {
  local holder
  if ! mkdir "$1" 2> /dev/null; then
    holder=$(cat "$1/pid" 2> /dev/null || true)
    if [ -n "$holder" ] && kill -0 "$holder" 2> /dev/null; then
      echo "A UI run is using $2 already (PID $holder)" >&2
      exit 1
    fi
    rm -rf "$1" && mkdir "$1"
  fi
  LOCKS+=("$1")
  echo $$ > "$1/pid"
}
take Tools/.cache/uitests.lock "this checkout"
take "${TMPDIR:-/tmp}/diderot-uitests-port-${PORT:-3000}.lock" "the server on port ${PORT:-3000}"

# The whole suite takes over an hour (95 minutes on December 22, 2026, before its waits got shorter): the Mac doesn't go to sleep meanwhile.
caffeinate -i -w $$ &

[ $# -eq 0 ] || { echo "run-uitests.sh takes no page ID any more: it makes the test page anew (see its head)" >&2; exit 1; }
SPACE_SLUG="${DOCMOST_UITEST_SPACE_SLUG:-demo}"
PAGE_TITLE="${DOCMOST_UITEST_PAGE_TITLE:-Editor-Test}"
DEVICE="${DEVICE:-iPhone 18 Pro}"
DERIVED="Tools/.cache/DerivedData"
RESULTS="Tools/.cache/uitests.xcresult"
ATTACHMENTS="Tools/.cache/uitests-attachments"
STAMP="$(date +%H%M%S)"
PORT="${PORT:-3000}"
# The dev instance the seed tools and the checks below talk to (from the Mac).
export DOCMOST_SEED_URL="http://localhost:$PORT"
rm -rf "$RESULTS" "$ATTACHMENTS"

if [ -n "${UDID:-}" ]; then
  DEFAULT_SERVER="http://$(scutil --get LocalHostName).local:$PORT"
  # Second address of the same dev instance for the server-switch test (the device reaches it via the LAN address).
  ALT_SERVER="http://$(ipconfig getifaddr en0 2>/dev/null || ipconfig getifaddr en1):$PORT"
  take "${TMPDIR:-/tmp}/diderot-uitests-$UDID.lock" "this device"
else
  DEFAULT_SERVER="$DOCMOST_SEED_URL"
  ALT_SERVER="http://127.0.0.1:$PORT"
  UDID=$(Tools/simulator-udid.py "$DEVICE")
  take "${TMPDIR:-/tmp}/diderot-uitests-$UDID.lock" "the simulator $DEVICE"
  # The simulator's on-screen keyboard stays up while a test types. With automatic minimization on, as the test
  # simulator had it on November 18, 2026, the keyboard folds away once XCUITest's keys arrive (they count as a
  # hardware keyboard's) and comes back a moment later, or not until the app starts again: a tap on a text field brings
  # none then. What a test expects above the keyboard lies elsewhere meanwhile (test32's match on November 16, 2026).
  # The setting is the simulator's own. It is looked at every few seconds while the script runs and turned off again
  # where it is on: the simulator turned it back on once during a run of the editor area, and not in the next one;
  # what did it wasn't found. Only written when it is on, so the simulator hears of no change while it stays off.
  xcrun simctl bootstatus "$UDID" -b > /dev/null
  # iOS's default, "large", on a new simulator puts what test33 and test67 look for below the screen or under a bar.
  xcrun simctl ui "$UDID" content_size medium
  keyboard_stays_up() {
    [ "$(xcrun simctl spawn "$UDID" defaults read com.apple.keyboard.preferences AutomaticMinimizationEnabled 2> /dev/null)" != 0 ] || return 0
    xcrun simctl spawn "$UDID" defaults write com.apple.keyboard.preferences AutomaticMinimizationEnabled -bool NO &&
      echo "$(date +%H:%M:%S) The simulator's automatic minimization was on: turned off"
  }
  keyboard_stays_up || echo "Automatic minimization couldn't be turned off: the simulator's keyboard may fold away" >&2
  # Until the script ends, however it ends.
  (while kill -0 $$ 2> /dev/null && perl -e 'sleep 3'; do keyboard_stays_up 2> /dev/null || true; done) &
  KEYBOARD_KEEPER=$!
fi

# The user the tests sign in as: the admin from .env, unless DOCMOST_DEBUG_EMAIL and DOCMOST_DEBUG_PASSWORD say
# otherwise. The API calls below sign in as the same user through Tools/dev_api.py (DOCMOST_API_*), which caches the
# token; neither the password nor the token goes on a command line, where ps would show it.
DEV_ADMIN_EMAIL=$(Tools/dev_api.py setting DEV_ADMIN_EMAIL)
DEV_ADMIN_PASSWORD=$(Tools/dev_api.py setting DEV_ADMIN_PASSWORD)
export DOCMOST_API_EMAIL="${DOCMOST_DEBUG_EMAIL-$DEV_ADMIN_EMAIL}" DOCMOST_API_PASSWORD="${DOCMOST_DEBUG_PASSWORD-$DEV_ADMIN_PASSWORD}"
export PYTHONPATH="$PWD/Tools${PYTHONPATH:+:$PYTHONPATH}"
api() { Tools/dev_api.py call "$@"; } # api <path> [key=value | key:=json … | -] [--field name] → the answer's data
api users/me > /dev/null || { echo "Signing in failed" >&2; exit 1; }

# The server's version and installed integrations: tests of content Docmost 0.97 introduced skip on older servers,
# the paste test without a GitHub integration (a stand-in one will do, see CONTRIBUTING.md). Docmost 0.98 lists the installed
# ones under integrations/installed and answers integrations, 0.97's path, with all it offers: those have no id, and
# only the installed ones count.
SERVER_VERSION=$(api version --field currentVersion 2>/dev/null || true)
# A step that makes test data and fails fails the run: the tests and checks needing it skip, and the run passed.
SETUP_FAILED=0
[ -n "$SERVER_VERSION" ] || { echo "Could not read the server's version: the tests of Docmost 0.97 and later skip" >&2; SETUP_FAILED=1; }
INTEGRATIONS=$({ api integrations/installed || api integrations; } 2>/dev/null |
  python3 -c 'import json, sys; print(",".join(i["type"] for i in json.load(sys.stdin) if "id" in i))' 2>/dev/null || true)
echo "Docmost ${SERVER_VERSION:-(version unknown)} on port $PORT${INTEGRATIONS:+, integrations: $INTEGRATIONS}"

PAGE=$(Tools/uitest_pages.py test-page "$SPACE_SLUG" "$PAGE_TITLE") && [ -n "$PAGE" ] ||
  { echo "Could not make the test page '$PAGE_TITLE' in the space '$SPACE_SLUG'" >&2; exit 1; }
echo "Test page: $PAGE"
export TEST_RUNNER_DOCMOST_UITEST_SPACE_SLUG="$SPACE_SLUG" TEST_RUNNER_DOCMOST_UITEST_PAGE_TITLE="$PAGE_TITLE"

# What the run's tests need besides, in their environment. A part that couldn't be made says so; its tests skip.
TEST_DATA=$(Tools/uitest_pages.py data "$PAGE" "$STAMP" "$SERVER_VERSION") || SETUP_FAILED=1
while IFS='=' read -r key value; do
  [ -z "$key" ] || export "TEST_RUNNER_$key=$value"
done <<< "$TEST_DATA"

# The colleague of two-client tests (Tools/uitest_pages.py) ends with its folder, which goes when the script ends.
COLLEAGUE="$PWD/Tools/.cache/uitest-colleague-$STAMP"
mkdir -p "$COLLEAGUE"
Tools/uitest_pages.py colleague "$COLLEAGUE" &
export TEST_RUNNER_DOCMOST_UITEST_COLLEAGUE="$COLLEAGUE"

export TEST_RUNNER_DOCMOST_DEBUG_SERVER="${DOCMOST_DEBUG_SERVER-$DEFAULT_SERVER}"
export TEST_RUNNER_DOCMOST_DEBUG_EMAIL="${DOCMOST_DEBUG_EMAIL-$DEV_ADMIN_EMAIL}"
export TEST_RUNNER_DOCMOST_DEBUG_PASSWORD="${DOCMOST_DEBUG_PASSWORD-$DEV_ADMIN_PASSWORD}"
export TEST_RUNNER_DOCMOST_DEBUG_PAGE="$PAGE"
export TEST_RUNNER_DOCMOST_STAMP="$STAMP"
export TEST_RUNNER_DOCMOST_SERVER_VERSION="$SERVER_VERSION"
export TEST_RUNNER_DOCMOST_INTEGRATIONS="$INTEGRATIONS"
export TEST_RUNNER_DOCMOST_UITEST_ALT_SERVER="${DOCMOST_UITEST_ALT_SERVER-$ALT_SERVER}"
# SHOTS_DIR=<folder>: also store test screenshots there (simulator only; the folder is on the Mac).
if [ -n "${SHOTS_DIR:-}" ]; then
  mkdir -p "$SHOTS_DIR"
  TEST_RUNNER_DOCMOST_SHOTS_DIR="$(cd "$SHOTS_DIR" && pwd)"
  export TEST_RUNNER_DOCMOST_SHOTS_DIR
fi

ONLY_ARGS=()
if [ -n "$ONLY" ]; then
  IFS=',' read -ra SELECTED <<< "$ONLY"
  for test in "${SELECTED[@]}"; do ONLY_ARGS+=("-only-testing:DiderotUITests/$test"); done
fi

TEST_FAILED=0
RUN_START=$(date "+%Y-%m-%d %H:%M:%S")
RUN_OUTPUT="Tools/.cache/uitests-output.log"
# xcodebuild at times hangs once the last test has ended, with the tests' runner gone: after 90 s of that it is ended.
# The runner is a process on the Mac in the simulator only.
(seen=0 gone=0
 while kill -0 $$ 2> /dev/null && perl -e 'sleep 5'; do
   if pgrep -f "$UDID.*DiderotUITests-Runner" > /dev/null; then seen=1 gone=0
   elif [ "$seen" = 1 ]; then
     gone=$((gone + 5))
     if [ "$gone" -ge 90 ]; then
       echo "$(date +%H:%M:%S) xcodebuild hung after the tests: ended" >&2
       pkill -P $$ -x xcodebuild || true
       seen=0 gone=0
     fi
   fi
 done) &
WATCHDOG=$!
# Besides each test's result, the lines that say a test was ended: at its allowance, or with the app or the runner.
xcodebuild -project Diderot.xcodeproj -scheme DiderotUI -configuration Debug \
  -destination "id=$UDID" -derivedDataPath "$DERIVED" -resultBundlePath "$RESULTS" \
  -test-timeouts-enabled YES -default-test-execution-time-allowance 300 -collect-test-diagnostics never \
  -allowProvisioningUpdates -allowProvisioningDeviceRegistration ${ONLY_ARGS[@]+"${ONLY_ARGS[@]}"} test 2>&1 \
  | grep --line-buffered -E "Test Case .* (passed|failed|skipped)|error:|XCTAssert|\*\* TEST|Restarting after|exceeded execution time|crashed" \
  | tee "$RUN_OUTPUT" || TEST_FAILED=1
{ kill "$WATCHDOG"; wait "$WATCHDOG"; } 2> /dev/null || true
# No test at all: ONLY named none, and every check below would be left out of a run that passed.
if ! grep -qE "Test Case .* (passed|failed|skipped)" "$RUN_OUTPUT"; then
  echo "No test ran: ONLY takes TypingUITests/test16_… or a class, without DiderotUITests/" >&2
  TEST_FAILED=1
fi
# One name a line; the server checks add theirs.
export FAILED_TESTS="Tools/.cache/uitests-failed.txt"
: > "$FAILED_TESTS"
# The tests that failed, from the result bundle: one ended at its allowance or with the runner may have no line above.
xcrun xcresulttool get test-results tests --path "$RESULTS" 2> /dev/null | python3 -c '
import json, sys
def walk(node):
    if node.get("nodeType") == "Test Case" and node.get("result") == "Failed":
        why = next((c.get("name", "") for c in node.get("children", []) if c.get("nodeType") == "Failure Message"), "")
        name = (node.get("nodeIdentifier") or node.get("name") or "").removesuffix("()")
        print("Failed:", name, "-", why[:300])
        with open(sys.argv[1], "a") as names:
            print(name, file=names)
    for child in node.get("children", []):
        walk(child)
for node in json.load(sys.stdin).get("testNodes", []):
    walk(node)
' "$FAILED_TESTS" || true

mkdir -p "$ATTACHMENTS"
xcrun xcresulttool export attachments --path "$RESULTS" --output-path "$ATTACHMENTS" >/dev/null 2>&1 || true
echo "Screenshots: $ATTACHMENTS"
# The app's own log of the run, from the simulator: its notices and errors, which hold none of a page's text. For
# what a test's message doesn't say, as which way a typed mark went when its letters came out of order (test94).
# Nothing on a device, where `simctl` doesn't reach. The subsystem is `AppLog.subsystem`. A run with a failed test
# keeps a copy under its stamp: the next run, of the failed test alone as a rule, writes the file anew.
APP_LOG="Tools/.cache/uitests-app.log"
if xcrun simctl spawn "$UDID" log show --start "$RUN_START" --style compact \
  --predicate 'subsystem == "io.github.f1n3d.diderot"' > "$APP_LOG" 2> /dev/null; then
  echo "The app's log: $APP_LOG"
  [ "$TEST_FAILED" = 0 ] || { cp "$APP_LOG" "Tools/.cache/uitests-app-failed-$STAMP.log"; echo "Kept as: Tools/.cache/uitests-app-failed-$STAMP.log"; }
else
  rm -f "$APP_LOG"
fi

# The server persists `content` ~10 s after the last change; then verify via the API (from the Mac).
echo "Waiting for the server state (stamp $STAMP) …"
perl -e 'sleep 12'
CHECKS_FAILED=0
Tools/uitest_checks.py "$PAGE" "$STAMP" "$SERVER_VERSION" "$INTEGRATIONS" "${RUN_START%% *}" || CHECKS_FAILED=$?

# A skip says why in its line above; a run whose test data failed counts as failed.
SKIPPED=$(grep -c "' skipped (" "$RUN_OUTPUT" || true)
[ "$SKIPPED" = 0 ] || echo "$SKIPPED test(s) skipped: see their lines above"
[ "$SETUP_FAILED" = 0 ] || echo "Test data failed (\"No test data …\" or \"Could not …\" above): the tests and checks that need it didn't run" >&2
[ $(( TEST_FAILED || CHECKS_FAILED || SETUP_FAILED )) = 1 ] || exit 0

if [ -d "$RESULTS" ]; then
  mv "$RESULTS" "Tools/.cache/uitests-failed-$STAMP.xcresult"
  echo "The failed run's recording: Tools/.cache/uitests-failed-$STAMP.xcresult"
  # By their time: a stamp is the time of day only.
  find Tools/.cache -maxdepth 1 -name 'uitests-failed-*.xcresult' -exec stat -f '%m %N' {} + | sort -rn | tail -n +4 | cut -d' ' -f2- |
    while IFS= read -r old; do rm -rf "$old"; done
fi

AGAIN=$(sort -u "$FAILED_TESTS" | paste -sd, -)
COUNT=$(sort -u "$FAILED_TESTS" | grep -c . || true)
if [ "${RERUN:-yes}" = no ] || [ "$SETUP_FAILED" = 1 ] || [ "$CHECKS_FAILED" -gt 1 ] || [ "$COUNT" = 0 ] || [ "$COUNT" -gt 5 ]; then exit 1; fi
echo "Once more, by themselves: $AGAIN"
trap - EXIT
cleanup
# What this run's data put into the tests' environment is the next one's to say.
for name in $(compgen -e TEST_RUNNER_); do unset "$name"; done
if AREA="" ONLY="$AGAIN" RERUN=no Tools/run-uitests.sh; then
  echo "Flaky: failed first and passed the second time: $AGAIN" >&2
  exit 2
fi
echo "Failed twice, or something else the second time: $AGAIN" >&2
exit 1
