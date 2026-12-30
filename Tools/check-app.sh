#!/usr/bin/env bash
# Everything that needs a Mac, for a commit before its merge: CI runs on Linux and doesn't build the app (CONTRIBUTING.md › How
# a change goes in). From a fresh checkout, so that a file missing from the commit shows, and one build from scratch:
#   - the project checks, with the Xcode project (Tools/check-project.sh)
#   - the DocmostKit tests
#   - the app's unit tests
#   - every key the app's code uses is in the String Catalog (Tools/localize.py --unimported)
#   - the UI tests build; Tools/run-uitests.sh runs them
# GitHub hears the result as the commit's status "Mac check", which main's ruleset asks for before a merge. So push first.
#   Tools/check-app.sh             # HEAD, without uncommitted changes
#   Tools/check-app.sh <commit>
#   DEVICE="iPhone 18" Tools/check-app.sh   # another simulator: not one that UI tests run on at the time
set -euo pipefail
cd "$(dirname "$0")/.."
REPO=$PWD
COMMIT=$(git rev-parse --verify "${1:-HEAD}^{commit}")
UDID=$(Tools/simulator-udid.py "${DEVICE:-iPhone 18 Pro}")
LOG="$REPO/Tools/.cache/check-app.log"
mkdir -p Tools/.cache
: > "$LOG"
WORK=$(mktemp -d)
trap 'cd "$REPO"; git worktree remove --force "$WORK/diderot" 2> /dev/null || true; rm -rf "$WORK"' EXIT
git worktree add --quiet --detach "$WORK/diderot" "$COMMIT"
cd "$WORK/diderot"
echo "Checking $(git log -1 --format='%h %s'); log: Tools/.cache/check-app.log"

report() {
  gh api "repos/{owner}/{repo}/statuses/$COMMIT" -f state="$1" -f context="Mac check" \
    -f description="Tools/check-app.sh" --silent 2>> "$LOG"
}
step() {
  local name=$1
  shift
  if "$@" >> "$LOG" 2>&1; then
    echo "$(date +%H:%M:%S) $name: OK"
  else
    echo "$(date +%H:%M:%S) $name: FAILED" >&2
    grep -E "^✘|: error:|FAILED" "$LOG" | sort -u | tail -30 >&2 || tail -30 "$LOG" >&2
    report failure || true
    exit 1
  fi
}
build() {
  xcodebuild -project Diderot.xcodeproj -destination "id=$UDID" -derivedDataPath "$WORK/DerivedData" -enableCodeCoverage YES "$@"
}
step "Project checks" Tools/check-project.sh
step "DocmostKit tests" swift test --package-path Packages/DocmostKit
# One simulator, no clones: CONTRIBUTING.md › Build and test the app.
step "Unit tests" build -scheme Diderot -only-testing:DiderotTests -parallel-testing-enabled NO test
step "Strings in the catalog" python3 Tools/localize.py --unimported "$WORK/DerivedData"
step "UI tests build" build -scheme DiderotUI build-for-testing
grep -E "Test run with" "$LOG" || true
echo "The commit passes."
if report success; then
  echo "GitHub has the result."
else
  echo "GitHub doesn't have the result: is the commit pushed, and gh signed in? Then report it with:" >&2
  echo "  gh api 'repos/{owner}/{repo}/statuses/$COMMIT' -f state=success -f context='Mac check'" >&2
  exit 1
fi
