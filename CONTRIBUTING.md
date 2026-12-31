# Contributing to Diderot

How the app is built, tested and changed. What it does is in [Docs/Features.md](Docs/Features.md), what to know about Docmost's API in [Docs/DocmostAPI.md](Docs/DocmostAPI.md).

- [Goals](#goals)
- [How a change goes in](#how-a-change-goes-in)
- [Development](#development)
- [Structure](#structure)

## Goals

A safe, stable app with an editor as simple and robust as possible that still covers everything Docmost offers on the web. Every change is measured against these goals:

- **No data loss:** every input reaches the server or stays safe on the device, also without a network, after a crash or when signing out.
- **Unknown content stays intact:** what the app doesn't know, such as blocks of a newer Docmost version, stays unchanged when editing; opening and closing a page changes nothing.
- **Collaboration without surprises:** changes by others appear live without moving the caret or overwriting the wrong block.
- **iOS features work as in any app:** capitalization, autocorrect, dictation, text replacements, Writing Tools, copying with formatting, undo by shaking or swiping, hardware keyboards on the iPad.
- **Security and privacy:** credentials only in the Keychain, no content or tokens in logs, no tracking; nothing leaves the device except to the own server (and to Apple, for a tip). Unencrypted HTTP only deliberately, such as at home, and with a notice.
- **Visible errors:** when something can't be saved, the app says so right away and understandably; nothing fails silently.
- **Smooth on large pages:** pages with hundreds of blocks open and scroll without stutter, and typing has no noticeable delay.
- **Testable:** fast tests without a simulator check the editor's core (Return, Backspace, lists, formatting); the slower UI tests check how the parts work together.
- **Accessible:** VoiceOver and larger text sizes work throughout.

## How a change goes in

- One change per pull request, small enough to read in one go.
- A bug fix comes with a test that fails without it; a feature with tests of what it promises.
- Before the pull request opens, someone reviews its diff: `/code-review` in Claude Code (medium for content, the engine or the session; low for small changes), or a person. What the review finds is fixed or answered in the pull request.
- The UI tests for what changed run (`AREA=auto Tools/run-uitests.sh`, or an area by name). The whole suite runs before a release, against the Docmost version of the demo instance for Apple's App Review (0.98.2 since 1.3.0: `PORT=3004 Tools/run-uitests.sh`).
- `Tools/check-app.sh` passes on the Mac for the commit to merge, and so does CI on GitHub. CI runs on Linux and checks the engine and the project files only: since December 22, 2026 it doesn't build the app any more, as GitHub had no Mac for it for hours that day. So a green CI doesn't mean that the app builds. `Tools/check-app.sh` reports its result to GitHub as "Mac check", and `main` takes no merge without it: push the commit first, then run the script.
- A finding that waits goes to BACKLOG.md with why. A review of the whole code is for an occasion, such as a release or a big redesign, not for a schedule. Its document lives in `Docs/` while its fixes are open; once they are done it goes, and what waits is in BACKLOG.md.

## Development

You need:

- **Xcode 27**, and **XcodeGen** if you change `project.yml`.
- **For devices:** a signing team. Copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` and enter your Apple team ID. The simulator doesn't need it.
- **A local Docmost 0.96 instance** at `http://localhost:3000` for debug builds, UI tests and seed scripts:
  1. Run it with Docker as described in [Docmost's installation guide](https://docmost.com/docs/installation), using the image `docmost/docmost:0.96.0`.
  2. Create the workspace and its admin.
  3. Copy `.env.example` to `.env`, enter that admin's email and password, and make it readable only by you (`chmod 600 .env`).

  The scripts read `.env` and talk to the instance through `Tools/dev_api.py`, which keeps the password and the sign-in token off command lines (where `ps` shows them to every user of the Mac) and caches the token in `Tools/.cache`, readable only by you. The users the scripts create (the tests' colleague, the demo people) get passwords derived from the admin's: for tests on a device the instance can be reached from the network, so a password in the repository would let anyone there sign in as them.

  For tests on an iPhone, the instance must be reachable on the network: set its `APP_URL` to `http://<your-mac>.local:3000`. The database tests need a Docmost license with databases.
- **A second instance with Docmost 0.97** (the image `docmost/docmost:0.97.0`, e.g. a copy of the first one's database with the workspace renamed: the server menu tells the two apart by name) at `http://localhost:3001` for the tests of content 0.97 introduced (`PORT=3001 Tools/run-uitests.sh`); on 0.96 they are skipped. Block GitHub in its container (Compose: `extra_hosts: ['api.github.com:127.0.0.1']`): Docmost tells its version only when its check of GitHub's latest release succeeds or can't connect at all, and GitHub refuses after 60 requests an hour from one address, fewer than the app starts of a test run; without the version the 0.97 tests skip or fail.
- **A third instance with Docmost 0.98** (the image `docmost/docmost:0.98.0`, a copy of the second one's database with the workspace renamed) at `http://localhost:3002` (`PORT=3002 Tools/run-uitests.sh`). From 0.98 the official image has no shell and no `curl`, so a health check runs with `node`. 0.98 names its version without asking anyone; `DISABLE_VERSION_CHECK=true` keeps it from asking for the latest release too.
- **A fourth instance with Docmost 0.98.1** (the image `docmost/docmost:0.98.1`, a copy of the third one's database with the workspace renamed "Docmost Dev 0.98.1") at `http://localhost:3003` (`PORT=3003 Tools/run-uitests.sh`), set up like the third. 0.98.1 changed the document format in a patch release, so the third stays on 0.98.0.
- **A fifth instance with Docmost 0.98.2** (the image `docmost/docmost:0.98.2`, a copy of the fourth one's database with the workspace renamed "Docmost Dev 0.98.2") at `http://localhost:3004` (`PORT=3004 Tools/run-uitests.sh`), set up like the fourth. 0.98.2 kept 0.98.1's format.
- **A sixth instance with Docmost 0.99.0** (the image `docmost/docmost:0.99.0`, a copy of the fifth one's database with the workspace renamed "Docmost Dev 0.99") at `http://localhost:3005` (`PORT=3005 Tools/run-uitests.sh`), set up like the fifth.
- **Node 24 with Corepack**, only to rebuild the editor engine.

```sh
# Test the core package (fast, without a simulator)
swift test --package-path Packages/DocmostKit

# Build and test the app, in one simulator: the clones of parallel testing made it no faster (December 2026)
xcodebuild -project Diderot.xcodeproj -scheme Diderot \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' test -only-testing:DiderotTests -parallel-testing-enabled NO

# While working: the same without the five suites that wait for web views, the engine and sign-ins: about 35 s of tests
# instead of 170 s. Not instead of the whole run before a merge.
xcodebuild -project Diderot.xcodeproj -scheme Diderot \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' test -only-testing:DiderotTests -parallel-testing-enabled NO \
  -skip-testing:DiderotTests/{MediaBlockViewTests,AppSessionRaceTests,MarkInTheEditorTests,WebEditorViewTests,WebNavigationLimitTests}

# Before a merge: everything that needs a Mac, from a fresh checkout of the commit (project checks, DocmostKit and unit
# tests, the strings, the UI tests' build). Not while UI tests run on the same simulator: DEVICE=… takes another.
Tools/check-app.sh                  # HEAD, or: Tools/check-app.sh <commit>; pushed, as GitHub gets the result

# Start the app in the simulator, signed in to the dev instance automatically, and take a screenshot
Tools/run-sim.sh
DEVICE="iPad Pro 11-inch (M5)" APPEARANCE=dark Tools/run-sim.sh
LAUNCH_ARGS='-AppleLanguages (de) -AppleLocale de_DE' Tools/run-sim.sh   # German interface

# Jump straight into a space, a page or a view (debug builds only)
DOCMOST_DEBUG_SPACE=demo DOCMOST_DEBUG_EXPAND=1 Tools/run-sim.sh
DOCMOST_DEBUG_PAGE=<pageId|slugId> DOCMOST_DEBUG_ROUTE=comments Tools/run-sim.sh   # also: history, webeditor, search, favorites, recent, notifications (bell popover)
DOCMOST_DEBUG_ROUTE=search DOCMOST_DEBUG_QUERY=Tabelle Tools/run-sim.sh            # search tab with a query
DOCMOST_DEBUG_BROWSER_LOGIN=1 RESET_KEYCHAIN=1 Tools/run-sim.sh   # test the browser sign-in

# Open a page and check the write path live (focus block 3, list item 1, append text; append a paragraph)
DOCMOST_DEBUG_PAGE=<pageId> DOCMOST_DEBUG_FOCUS=3#1 DOCMOST_DEBUG_TYPE=" (bearbeitet)" Tools/run-sim.sh
DOCMOST_DEBUG_PAGE=<pageId> DOCMOST_DEBUG_EDIT="Neuer Absatz" Tools/run-sim.sh

# UI tests with real taps in the document view (simulator, or UDID=<udid> for an iPhone). The script makes the test page
# "Editor-Test" in the space "demo" anew each run (an earlier run's goes for good) and checks it through the API
# afterwards; screenshots go to Tools/.cache/uitests-attachments/, the app's own log of the run to
# Tools/.cache/uitests-app.log. The server switch test signs in to the dev instance
# under a second address (127.0.0.1, or the Mac's LAN address: DOCMOST_UITEST_ALT_SERVER).
# For the bell tests the script first creates two mentions of the admin (Tools/seed-notifications.py), for the database
# tests the test database and a page embedding it (Tools/seed-bases.py), for the two-client test the page "Fixture:
# Zwei Clients" (a PDF between two paragraphs), and on Docmost 0.98.1 the page "Fixture: Spaltenreihenfolge", whose
# table shows its columns in another order (Engine/tools/seed-child-order.ts writes it as a collab client). It also stands in for a colleague: a test writes a page update into the
# folder DOCMOST_UITEST_COLLEAGUE, and the script sends it as another client. On a simulator it turns the keyboard's
# automatic minimization off, so the on-screen keyboard stays up while a test types, and sets the text size to medium.
# With it up, iOS doesn't pass the first ⌘ key the text view handles itself (⌘Z, ⌘B) after a launch on: a test repeats
# such a key until its effect shows (test2, test101).
# A failed run keeps its recording (Tools/.cache/uitests-failed-<stamp>.xcresult) and runs what failed once more: passing
# then it counts as flaky, and the run ends with 2. Two runs at once need a checkout (git worktree), a server (PORT) and a
# simulator (DEVICE) each.
Tools/run-uitests.sh
ONLY=TypingUITests/test16_ExitListKeepsKeyboard,HomeUITests Tools/run-uitests.sh   # selected tests and their API checks
AREA=auto Tools/run-uitests.sh      # the tests for the files changed since origin/main (Tools/uitest_areas.py)
AREA=schnell Tools/run-uitests.sh   # one area: schnell (10 core tests), editor, bloecke, seiten, datenbanken, server
PORT=3001 Tools/run-uitests.sh      # against a second dev instance with a newer Docmost (tests of its content skip on older servers)
PORT=3002 Tools/run-uitests.sh      # against a third with Docmost 0.98
PORT=3003 Tools/run-uitests.sh      # against a fourth with Docmost 0.98.1
PORT=3004 Tools/run-uitests.sh      # against a fifth with Docmost 0.98.2
PORT=3005 Tools/run-uitests.sh      # against a sixth with Docmost 0.99.0

# Check the editor engine against Docmost's format, type-check it and rebuild it
Tools/build-engine.sh

# The project checks CI runs too: translations, shellcheck, and on a Mac project.yml against the Xcode project
Tools/check-project.sh
# Keys in the code that never got into the String Catalog, from a build's extracted strings (Tools/check-app.sh runs it)
python3 Tools/localize.py --unimported Tools/.cache/DerivedData

# Install on the connected iPhone (developer mode, Apple ID in Xcode)
AUTOLOGIN=1 Tools/run-device.sh

# Call the dev instance's API as the admin from .env (key=value sends a string, key:=value JSON)
Tools/dev_api.py call pages/info pageId=<pageId> --field title
Tools/dev_api.py call pages/sidebar-pages spaceId=<spaceId> limit:=5

# Create demo content in the dev instance
Tools/seed-dev.sh                 # the space "Demo" with nested pages (--reset recreates it)
Tools/seed-fixtures.py            # fixture pages with every node type (--reset recreates them)
DOCMOST_SEED_URL=http://localhost:3001 Tools/seed-fixtures.py --reset   # the same on the second dev instance, with the Docmost 0.97 fixture
DOCMOST_SEED_URL=http://localhost:3002 Tools/seed-fixtures.py --reset   # and on the third, with the 0.98 fixture too
Tools/seed-notifications.py <pageId> [--count 3]   # "Test-Kollegin" mentions the admin in comments (notifications)
Tools/seed-bases.py <pageId>      # databases "Kanban-Test" (three cards), "Datenbank-Test" (every property type, 30 rows, table and board) and on Docmost 0.98 "Kalender-Test" (entries around today), page "Datenbank-Einbettung" (needs the license)
DOCMOST_DEBUG_PAGE=<baseId> DOCMOST_DEBUG_BASE_VIEW=Board Tools/run-sim.sh   # open a database in a given view
Tools/seed-demo.py [--language de] [--reset]   # space "Product Team" by the demo people Alex and Sam: pages, tasks, comments (screenshots)
Tools/seed-demo.py --env .env.demo              # the same on the demo instance for Apple's App Review (settings in .env.demo, see the script)
Tools/screenshots.sh                            # App Store screenshots of the demo space, iPhone 18 Pro Max and iPad Pro 13-inch, English and German, in Tools/screenshots/

# Rebuild KaTeX and Mermaid for the islands (Mermaid without ELK), then the notices
node Tools/build-islands.mjs

# Copy the editor's icons, listed in the script, from the npm package @tabler/icons, then the notices
Tools/tabler-icons.py <folder of the package>

# Rewrite THIRD_PARTY_NOTICES.md and the app's licenses page after changing bundled libraries
node Tools/third-party-notices.mjs
```

The paste test of integration links (Docmost 0.97) needs an installed GitHub integration. A stand-in without credentials is enough: add the row `insert into integrations (workspace_id, type, settings) values ('<workspace id>', 'github', '{}');` to the dev database. The server then lists it and, for a GitHub link, asks to connect an account, without contacting GitHub.

Debug builds and tests talk to the dev instance (`http://localhost:3000`, from an iPhone `http://<mac>.local:3000`). A debug launch with `DOCMOST_DEBUG_SERVER` (scripts, UI tests) picks that server on start, even if another saved server was active in the app, and returns to it after signing out, so tests never reach another server.

## Structure

| Path | Contents |
|---|---|
| `project.yml` | XcodeGen spec. Run `xcodegen generate` after changing it; `Diderot.xcodeproj` is checked in. |
| `Config/` | `Info.plist` (among others `NSAllowsLocalNetworking` for the dev instance and the `diderot://` URL scheme), build settings, and `Local.xcconfig.example` for your signing team. |
| `Diderot/` | The app target (SwiftUI). A synced folder: new files are part of the project automatically. `App/MainTabView` is the frame (one navigation stack per tab); `Features/` holds home, spaces, reader, editor, search, favorites, notifications and settings. |
| `Diderot/Resources/Localizable.xcstrings` | String catalog (English as the base; French, German, Italian, Polish and Spanish translated). |
| `Diderot/Resources/Islands/` | KaTeX and Mermaid for the web view islands, built by `Tools/build-islands.mjs` from their npm packages (versions in `Tools/islands.mjs`): KaTeX's fonts as woff2 only, Mermaid without the ELK layout engine; a diagram asking for ELK is laid out with Mermaid's default, dagre. |
| `Diderot/Resources/Assets.xcassets/Tabler/` | The icons of the editor's menus and bar, the same as in Docmost's web editor: [Tabler Icons](https://tabler.io/icons) (MIT), copied by `Tools/tabler-icons.py`. |
| `Diderot/Resources/Engine/engine.js` | The bundled editor engine (TipTap, Yjs and the Hocuspocus provider with Docmost's document format), built from `Engine/` and checked in. |
| `Diderot/Resources/Engine/highlight.js` | The syntax colors of code blocks (lowlight with highlight.js and the grammars Docmost's client registers), built from `Engine/src/highlight.ts` and checked in. The app runs it in a JavaScript context of its own. |
| `Engine/` | The editor engine's sources (TypeScript, pnpm, esbuild), with its own extensions for Docmost's document format: [Engine/FORMAT.md](Engine/FORMAT.md). |
| `Packages/DocmostKit/` | The platform-neutral core: API client, models, content format, auth, cache. `swift test` runs it directly on the Mac. |
| `DiderotTests/` | App tests (Swift Testing). |
| `DiderotUITests/` | UI tests (XCTest) against the dev instance, in their own scheme `DiderotUI`. |
| `Design/` | The icons' sources: a light and a dark mockup per theme (`diderot_icon_final_*`, `diderot_icon_dark_*`), the classic `diderot_icon.png` and the color palette they come from (`dezente_farbpaletten_f_r_diderot.html`); `Tools/icon/prepare-icon.swift` makes the app icons, the in-app logos and the images for GitHub from them. |
| `Docs/` | Background documentation, e.g. [sign-in and authentication](Docs/SignIn.md); the [privacy policy](Docs/Privacy.md) and the [App Store texts](Docs/AppStore.md); the [features in full](Docs/Features.md) and the [notes on the Docmost API](Docs/DocmostAPI.md); and the images for GitHub: the README's icon and screenshots, and the link preview (`social-preview.png`, uploaded by hand under Settings › General › Social preview). |
| `Tools/` | Scripts for the simulator, devices, dev content, the app icon, the project checks and the third-party notices. |
| `BACKLOG.md` | Open points for later. |
