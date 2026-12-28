#!/usr/bin/env bash
# App Store screenshots: the demo space (Tools/seed-demo.py) as its member Alex sees it, in English and German, on the
# iPhone 18 Pro Max (6.9") and the iPad Pro 13-inch (M5), the sizes App Store Connect asks for, with a clean status
# bar. The PNGs land in Tools/screenshots/<device>/<language>/ (git-ignored). Dev instance only: run
# Tools/seed-demo.py and Tools/seed-demo.py --language de first.
#
#   Tools/screenshots.sh
#   DEVICES="iPhone 18 Pro Max" LANGUAGES=de Tools/screenshots.sh
set -euo pipefail
cd "$(dirname "$0")/.."
# What the runs leave is this user's only, as with Tools/run-uitests.sh.
umask 077
mkdir -p Tools/.cache && chmod 700 Tools/.cache

# The demo member on the dev instance, as Tools/seed-demo.py creates it, with the password derived for it.
EMAIL="alex@docmost.local"
PASSWORD=$(DOCMOST_SEED_URL="http://localhost:3004" Tools/dev_api.py dev-password "$EMAIL")
DERIVED="Tools/.cache/DerivedData"
XCODEBUILD=(xcodebuild -project Diderot.xcodeproj -scheme DiderotUI -configuration Debug -derivedDataPath "$DERIVED")
"${XCODEBUILD[@]}" -destination "generic/platform=iOS Simulator" build-for-testing > Tools/.cache/screenshots-build.log 2>&1 ||
  { grep "error:" Tools/.cache/screenshots-build.log; exit 1; }
# The workspace's name shows in the demo space: not the dev instance's own in the App Store. It comes back at the end.
export DOCMOST_SEED_URL="http://localhost:3004"
WORKSPACE=$(Tools/dev_api.py call workspace/info --field name)
trap 'Tools/dev_api.py call workspace/update "name=$WORKSPACE" > /dev/null' EXIT
Tools/dev_api.py call workspace/update "name=Team Wiki" > /dev/null

IFS=',' read -ra DEVICE_LIST <<< "${DEVICES:-iPhone 18 Pro Max,iPad Pro 13-inch (M5)}"
IFS=',' read -ra LANGUAGE_LIST <<< "${LANGUAGES:-en,de}"

for language in "${LANGUAGE_LIST[@]}"; do
  # The demo pages' slug IDs, looked up as Alex (Tools/dev_api.py).
  pages=$(DOCMOST_API_EMAIL="$EMAIL" DOCMOST_API_PASSWORD="$PASSWORD" \
    PYTHONPATH="$PWD/Tools" python3 - "$language" <<'PY'
import json, sys
from dev_api import session
language = sys.argv[1]
call = session().call
space = call("spaces/info", {"spaceId": "produkt" if language == "de" else "product"})
items = call("pages/sidebar-pages", {"spaceId": space["id"], "limit": 50})
names = {"👋": "welcome", "🗺️": "roadmap", "📝": "sync", "🛠️": "engineering", "🎨": "brand"}
pages = {names[p["icon"]]: p["slugId"] for p in items["items"] if p.get("icon") in names}
pages.update({"tasks": p["slugId"] for p in items["items"] if p["title"] in ("Tasks", "Aufgaben")})
print(json.dumps(pages))
PY
)
  runs=()
  for device in "${DEVICE_LIST[@]}"; do
    (
    udid=$(Tools/simulator-udid.py "$device")
    out="Tools/screenshots/${device// /_}/$language"
    rm -rf "$out"
    mkdir -p "$out"
    xcrun simctl boot "$udid" 2>/dev/null || true
    xcrun simctl bootstatus "$udid" -b >/dev/null
    # The keyboard, and the date in the iPad's status bar, are in the simulator's language, not the app's; it takes a
    # restart. The last language stays, with the emoji keyboard the UI tests need.
    if [ "$language" = de ]; then locale=de_DE keyboard="de_DE@sw=QWERTZ-German;hw=Automatic"
    else locale=en_US keyboard="en_US@sw=QWERTY;hw=Automatic"; fi
    if [ "$(xcrun simctl spawn "$udid" defaults read -g AppleLocale)" != "$locale" ] ||
      ! grep -q "$locale" <<< "$(xcrun simctl spawn "$udid" defaults read -g AppleKeyboards | sed -n 2p)"; then
      xcrun simctl spawn "$udid" defaults write -g AppleLanguages -array "${locale/_/-}"
      xcrun simctl spawn "$udid" defaults write -g AppleLocale "$locale"
      xcrun simctl spawn "$udid" defaults write -g AppleKeyboards -array "$keyboard" "emoji@sw=Emoji"
      xcrun simctl shutdown "$udid"
      xcrun simctl bootstatus "$udid" -b >/dev/null
    fi
    # Alex signs in on a simulator without a saved session, and leaves none to the UI tests.
    xcrun simctl terminate "$udid" io.github.f1n3d.diderot 2>/dev/null || true
    xcrun simctl keychain "$udid" reset
    xcrun simctl ui "$udid" appearance light
    xcrun simctl status_bar "$udid" override --time 9:41 --dataNetwork wifi --wifiMode active --wifiBars 3 \
      --cellularMode active --cellularBars 4 --batteryState discharging --batteryLevel 100
    TEST_RUNNER_DOCMOST_DEBUG_SERVER="http://localhost:3004" \
    TEST_RUNNER_DOCMOST_DEBUG_EMAIL="$EMAIL" \
    TEST_RUNNER_DOCMOST_DEBUG_PASSWORD="$PASSWORD" \
    TEST_RUNNER_DOCMOST_UITEST_SCREENSHOTS="$language" \
    TEST_RUNNER_DOCMOST_UITEST_SCREENSHOT_PAGES="$pages" \
    TEST_RUNNER_DOCMOST_SHOTS_DIR="$(pwd)/$out" \
    "${XCODEBUILD[@]}" -destination "id=$udid" -only-testing:DiderotUITests/ScreenshotUITests test-without-building 2>&1 \
      | grep --line-buffered -E "Test Case .* (passed|failed)|error:|\*\* TEST" || true
    xcrun simctl keychain "$udid" reset
    echo "$out: $(find "$out" -name '*.png' | wc -l | tr -d ' ') screenshots"
    ) &
    runs+=($!)
  done
  # Each by itself: a bare `wait` hides a device that failed.
  for run in "${runs[@]}"; do wait "$run"; done
done
