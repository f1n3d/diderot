# Diderot

<img src="Docs/icon.png" width="96" height="96" align="right" alt="Diderot app icon">

A native SwiftUI app (iPhone and iPad, iOS 27+) for self-hosted [Docmost](https://github.com/docmost/docmost) instances, tested with Docmost v0.96.0, v0.97.0, v0.98.0, v0.98.1 and v0.98.2. Diderot is an independent project, not affiliated with Docmost. It collects no data: see the [privacy policy](Docs/Privacy.md).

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

## Features

- Sign-in with a password, in the embedded browser (SSO, MFA) or via LDAP; manage device sessions. Passkeys at the identity provider work only in part, see [Sign-in](#sign-in).
- Several servers: add more instances from the workspace menu or the settings and switch between them there. Each sign-in stays, cache and history are kept per server, and links to another saved server switch to it.
- Tab bar app (Spaces, Favorites and search; a sidebar on the iPad):
  - Home with recently opened pages and spaces as cards or tiles (menu via "…" or a long press); archived spaces (Docmost 0.98) come last, marked "Archived".
  - A bell with the unread count that opens notifications in a popover (swipe left marks them read, "Unread only" like on the web).
  - A Search tab with the search field at the top and the home screen behind it (results replace the content as in a space).
  - A space view with search within the space at its top (on iPhone the Search tab hides there), the page tree and recently changed pages, and a "+" beside them for a new page.
  - The workspace menu: members, groups, workspace settings, profile, personal space, appearance, servers.
  - Your account ("Edit Account" in your profile and in Settings), as in the web's settings: picture, name, email, password, two-factor authentication with its backup codes (with a license that has it), and which emails Docmost sends you.
  - For admins, as in the web's settings: invite members, change their role, deactivate, activate or delete them; pending invitations with their link; groups; the workspace's icon, name, default language, and whether members may share publicly, export, create templates and have a personal space (each with a license that has it).
  - Spaces: make one, and in its settings change icon, name, address, description, home page, members and their rights, public sharing, export and comments by viewers; export, archive and delete it, and restore a deleted one.
  - For admins too, where the license has them: announcements, API keys, two-factor authentication for everyone, how long the trash keeps things, what the AI may do, and for owners the activity log. Everyone finds the verified pages in the workspace menu and their own API keys in their account.
  - Six app icons to choose from in Settings (Sage by default, the earlier one as "Classic"); the app takes its colors from the chosen icon, light and dark: buttons, backgrounds, cards, code blocks, table headers, headings and the editor's bars. A page stays white, or black in dark mode, and Classic keeps iOS's own greys.
  - Voluntary tips in Settings › Support Diderot: in-app purchases that unlock nothing.
- Page actions: copy link, share, favorite, export (Markdown or HTML, share sheet), duplicate, move or copy to another space, trash. "Share…" also makes a page public on the web, with its subpages and for search engines if chosen, as on the web; a page public through one above it says so. A public page has a badge beside its space, and "Shared Pages" in the workspace menu lists them all, as the web's settings do. The page's attachments as on the web: searchable, open in Quick Look (share, save); space admins delete them on Docmost 0.97. Reorder the page tree or nest pages by holding and dragging, with the web client's drop zones: a collapsed page opens while a page is held over it (positions by fractional indexing, like the web client). A trash per space to restore or delete for good. Deep links: `diderot://open?url=…`.
- A native reader for every Docmost content type (text, lists, code, callouts, tables, images, math, Mermaid, diagrams, video, PDF, attachments, subpages, synced blocks, footnotes; from Docmost 0.98 dates, a template's hints, which show dimmed, and SharePoint files and folders as cards that open in the browser; from Docmost 0.98.1 link previews as cards with the page's title and description, the lists "Recently updated" and "Pages by label", linked images and a subpages list's own heading), with the web layout as a fallback. Nested numbered lists count 1., a., i. by level, as on the web. Images and draw.io or Excalidraw diagrams open full screen as in the web's lightbox: swipe through the page's images, zoom up to 4×, share or save the file. Animated GIF, PNG and WebP images play as on the web, each frame as long and the whole as often as the file says, up to 200 frames (a longer one shows its first frame); a large or long one plays less sharp, so that its frames together take at most about 12 MB.
- Links open as from the web in a browser: pages and database entries in the app, web pages in the in-app browser, mail, phone and messages through the system, another app only after asking, scripts and files never. Links in comments, versions, database fields, PDFs, the web layout and the web editor leave the app the same way; the web editor itself stays on the server.
- Comments like on the web:
  - A button with the number of open comments, tabs for open and resolved ones.
  - Reply, edit, resolve and reopen (before Docmost 0.98 with a license that has it, as on the web), delete.
  - Comment on a text passage with "Comment" in the editor's selection menu; marked passages open their comment.
- Find on page ("…" menu or ⌘F) with matches in text, tables and code, also in collapsed toggles, which show their content while they hold a match (as on the web, without opening them), and in every tab of a Tabs block (Docmost 0.97; the tab with the current match shows), and "Aa" for case sensitivity.
- Presentation mode ("…" menu) as on the web: the title, then the page's blocks as slides in larger type (a heading 1 begins a slide, a divider ends one). Swiping, the bar below or an iPad keyboard's arrow keys move between slides; on an iPad a laser pointer follows the trackpad or mouse. The screen stays on meanwhile.
- Page history, new pages, title and icon, append notes, trash, web editor.
- Templates (with a Docmost license that has them), as on the web: holding the space's "+" makes a page from one; an empty page offers "Get started with" a template, or with a database or kanban board (database license). The templates themselves are made and edited on the web.
- Databases (Docmost "bases"):
  - **Views:** views as tabs. The table is a grid as in Notion or Airtable: it scrolls freely, column headers stay, and the view sets the columns, their order and widths. Docmost 0.98's forms stay hidden, as on the web while they are in beta.
  - **Kanban:** columns you swipe sideways, which snap to the middle so both neighbors peek out. The view sets grouping, column order, "No value" and card fields.
  - **Calendar** (Docmost 0.98): a month as the web shows it on a phone, a dot for each entry on the days it covers and the chosen day's entries below with the view's card fields; previous and next month and "Today". "New Entry" gives the chosen day. The week layout and dragging entries stay on the web.
  - **Values:** every property type including formulas and colors as on the web, with the view's filter and sort, loading more while scrolling, readable offline. Dates and date ranges show in the property's format (Docmost 0.98), a time in the reader's time zone.
  - **Editing in the detail sheet:** tapping a cell jumps to its field. This covers every writable type (the app adds `https://` to links without a scheme, the server takes only full URLs), new select options, people, page references and files. A date's picker sets its start, on Docmost 0.98 with the time where the property includes it; a range's end is set on the web.
  - **Rows and cards:** create and delete rows, and move cards by dragging (between and within columns) or with "Move to" in their menu.
  - Writing needs a Docmost license with databases (Business and up), as on the web; otherwise everything is read-only. Embedded databases appear as a card. Properties, views and filters are edited on the web.
- The document view is the editor. Pages are editable directly, without a mode:
  - Tapping a text block turns it into an editor. It moves to the middle of the space above the keyboard as the keyboard comes in, also for table cells and list items.
  - While typing, the line with the cursor stays visible, and the slash and mention menus move above the keyboard when needed. Switching blocks (tap, Return, Backspace, leaving a list) keeps the keyboard. Keys typed while editing is on its way to another line wait for it, so fast typing stays in order.
  - Several blocks or list items are selected at once by dragging a selection's handle out of its line, or with "Select Blocks" in the selection menu; the page scrolls along at the edges, and a tap on another block selects up to it. "Copy" (⌘C) takes them: pasted in the app they stay lists, tables and so on, items going into the list they are pasted in; the web editor and other apps get formatted text.
  - Backspace in an empty paragraph after a table jumps to the end of the text before it (in a table, to its last cell). Right after an image, a divider, a formula or another block without text, Backspace at the start of a line removes that block, as on the web; in an empty line the first Backspace marks it, where the web selects it, and the second removes it. A tap below the last block puts the cursor at the end; Return makes a new block, Backspace at the start joins. As on the web, Backspace at the start of a list's first item takes its line out of the list, and a quote's first line out of the quote; right after a list, quote or callout it joins the line with their last line; Return in an empty last item of a nested list makes it an item of the list around it; in an empty code block it makes a paragraph of it, an empty callout goes whole, an empty first line of a toggle's content goes, and at the start of a toggle's title the toggle dissolves into its title and its content. Beyond the web, Backspace also takes columns, tabs and a table that hold nothing: an empty line stands in their place.
  - Markdown marks typed at a paragraph's start turn the line into its block, as on the web: "# " to "### ", "- ", "* " or "+ ", "1. ", "[] ", "> ", "``` " and "---". The line stays the one being edited, so typing goes on at once.
  - A toolbar above the keyboard, with the web's icons as in the blocks' menus and the insert list, shows the active formats:
    - block type, including "Synced block" like "Turn into" on the web
    - "+" for the insert list below the block
    - in a list item, outdent and indent: the item one level out or in, as Shift-Tab and Tab on the web
    - in a paragraph or heading, outdent and indent: a step out or in, up to 8, as Shift-Tab and Tab on the web; and "Alignment": left, center or right, as the web's alignment menu (outside tables, which align their cells in "Table")
    - bold, italic, underline, strikethrough, inline code, highlight, link, code block; "Color" with the web's text colors and highlights (each with "Default" to take it away)
    - line break, undo and redo through the Yjs history like the web editor (⌘Z, ⌘⇧Z, shaking and the three-finger swipes too), duplicate, delete (the block with the cursor; in a list item's first line, the item: Delete takes it with its only line and the list with its last item, Duplicate copies it; where a line can't go alone, Delete takes the block around it, and its question says which: a toggle for its title, a callout for its only line, and columns, tabs, a table or a synced block for an empty line that is all there is in its place)
    - in a table, "Table" for the web's table and cell actions on the cell with the cursor: add, move and delete rows and columns, header row, column and cell, merge with the next cell or the one below and split again, sort a column A → Z or Z → A, duplicate and delete the table, and a row of its own for colors, alignment and clearing the cell, its row or its column. They stay while the cursor moves with them.
    - in a list, a checklist, a quote, a toggle, a callout, columns or tabs, a button of its own (one for each block around the cursor, a table's too, the nearest first) to duplicate and delete the whole block (a bullet or numbered list's copy joins it, as such lists next to each other do); a callout's also sets its emoji and type, the columns' their number and, side by side, their layout; a block with no line for the cursor, such as columns with only images, has these actions in the menu of a block in it
    - in a code block, its language
  - Formats stay while typing on and are visible in the editor.
  - With a hardware keyboard (iPad), the web editor's keys: Tab and Shift-Tab move a list item a level in or out, a paragraph or heading a step, through a table's cells, and indent code by two spaces; Shift-Return makes a line break; ⌘K link, ⌘⇧S strikethrough, ⌘E inline code, ⌘⇧H highlight, ⌘⌥0 to ⌘⌥3 text and headings, ⌘⇧7, ⌘⇧8 and ⌘⇧9 numbered, bullet and task list, ⌘⇧B quote, ⌘⌥C code block (the same key again turns a heading or code back into text and takes a list item out a level), ⌘⌥D the line into a new toggle (in a toggle, the toggle dissolves). ⌘B, ⌘I and ⌘U as in any text view. ↑ in a block's first line and ↓ in its last go to the block above or below, in a table to the cell above or below; ↓ at the end of a code block that ends the page adds a paragraph after it.
  - Three Returns at a code block's end leave it for a paragraph after it, as on the web (the empty lines go). Code blocks show in the web's syntax colors, when reading and when editing a page (highlight.js with the grammars Docmost's client registers; without a language it is guessed, as on the web). The block being typed in is one color until editing leaves it. A toggle has no card around it, as on the web: its arrow, its title and its indented content.
  - Images, videos, Draw.io or Excalidraw diagrams, PDFs, attachments, audio, embeds, dividers, page breaks, page lists, link and integration cards, SharePoint blocks and embedded databases have the web's menu: a tap selects one (editing ends, so the keyboard goes; a page list by a tap beside its pages) and shows it over the block, with duplicate and delete. A picture's aligns it left, center or right, sets its alt text, enlarges it (as a double tap does; a video's player has its own full screen) and downloads it (the share sheet); an image's also opens its link and replaces it with a photo, a diagram's opens the web editor to draw it (as a double tap on an empty one does). A PDF's converts it to an attachment, an attachment's embeds a PDF or an audio file as a PDF or an audio, and these and an audio's download it; a double tap opens an attachment. An embed's opens its page (as a double tap does), copies its link and changes it; one without a link adds one, as a double tap does. A card's opens its page, a SharePoint block's its file or folder and a database's the database, as a double tap does; an integration card's also shows it as a mention or a link, and a database's copies its link. Videos and diagrams take the width and alignment they have on the web; a diagram without a width shows as wide as it was drawn. Move blocks by holding and dragging, or with "Arrange Blocks" in the page's menu. A list's items (bullets, numbers, checkboxes) are elements of their own, as with the web's handle: each is dragged, arranged, duplicated and deleted alone. Dragged out of its list, an item starts a list of its kind (next to another such list, it joins that one), and a block dragged between two items splits the list; a numbered list's second half counts on. Bullet lists, and numbered lists, that come to lie next to each other become one, as on the web. While a block is being edited, holding belongs to the text, as in a text editor: the magnifier moves the cursor, and in another text block the cursor goes where the finger was. The title is inline, the icon comes from the emoji keyboard; status pill and collaborator avatars.
  - Everything is live through an invisible TipTap/Yjs engine (`Engine/`). It loads its own page only, no frames: a YouTube embed there contacts nobody.
- Every slash command of the web editor: "/" at the start of a block or after a space opens a scrollable list in the web's order. Search works in English and the app's language; Return picks the first match. In a table cell, the blocks a cell holds go into the cell, the others below the table. An empty line points at it with the web's placeholder ("Write anything. Enter “/” for commands"; "Heading 1" in an empty heading). It includes:
  - text blocks, divider, page break, subpages, table
  - columns (2–5; stacked when narrow, as on the web and in Notion)
  - toggle, callout, code, Mermaid (a code block; the page shows the diagram, a tap on it opens the code), Draw.io and Excalidraw (a placeholder; drawing happens in the app's web editor)
  - math block and inline math (LaTeX with a preview), status (text and color), date (on Docmost 0.98 a date in the reader's language, changed with a tap; on older servers the date as text), time, emoji (emoji keyboard)
  - footnotes (text at the end of the page, tapping the number jumps there)
  - database and Kanban (a new database as a subpage; needs the license)
  - image or video from the library, camera, audio, PDF or file attachments from the Files app (several at once); photos and videos upload without their location, which the photo picker otherwise passes on
  - synced blocks: edit, copy and paste into other pages (also from the web), unsync, open the original
  - 11 embeds: the link is checked, and the embed shows as a card that opens in the browser

  Status and math open their editor with a tap; a math block's also duplicates and deletes it. The floating "+" offers the same entries in groups.
- @-mentions of pages and people; links on the selection, on existing links or to pages; callout type and emoji (the emoji keyboard; its delete key takes the emoji away) and code language from the keyboard bar; tables with merged cells, colors and alignment as on the web.
- Offline reading from the cache; interface in English, French, German, Italian, Polish and Spanish.

## Sign-in

- **Email and password** work with every Docmost instance, also without a license. **LDAP** and **SSO** (OIDC, SAML) need a Docmost license from Business up.
- **SSO** runs in an in-app browser: signing in at the identity provider works as on the web, then the app takes over the Docmost session. It doesn't matter which identity provider is behind it.
- **Passkeys** at the identity provider aren't supported for now. In the in-app browser they would only work if its domain were associated with the app (an AASA file at the identity provider and an entry in the app). Accounts with another method such as TOTP choose that one when signing in. Accounts that can only sign in with a passkey can't get into the app. Google blocks sign-ins in embedded browsers altogether.

Details, background and decisions: [Docs/SignIn.md](Docs/SignIn.md).

## Reporting bugs

Please report bugs as a [GitHub issue](https://github.com/f1n3d/diderot/issues/new/choose); the form asks for what helps, such as the app version (Settings › About). Report security problems privately instead, as [SECURITY.md](SECURITY.md) describes.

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
| `Docs/` | Background documentation, e.g. [sign-in and authentication](Docs/SignIn.md); the [privacy policy](Docs/Privacy.md) and the [App Store texts](Docs/AppStore.md); and the images for GitHub: the icon above and the link preview (`social-preview.png`, uploaded by hand under Settings › General › Social preview). |
| `Tools/` | Scripts for the simulator, devices, dev content, the app icon, the project checks and the third-party notices. |
| `BACKLOG.md` | Open points for later. |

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
Tools/check-app.sh                  # HEAD, or: Tools/check-app.sh <commit>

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

### How a change goes in

- One change per pull request, small enough to read in one go.
- A bug fix comes with a test that fails without it; a feature with tests of what it promises.
- Before the pull request opens, someone reviews its diff: `/code-review` in Claude Code (medium for content, the engine or the session; low for small changes), or a person. What the review finds is fixed or answered in the pull request.
- The UI tests for what changed run (`AREA=auto Tools/run-uitests.sh`, or an area by name). The whole suite runs before a release, against the Docmost version of the demo instance for Apple's App Review (0.98.2 since 1.3.0: `PORT=3004 Tools/run-uitests.sh`).
- `Tools/check-app.sh` passes on the Mac for the commit to merge, and so does CI on GitHub. CI runs on Linux and checks the engine and the project files only: since December 22, 2026 it doesn't build the app any more, as GitHub had no Mac for it for hours that day. So a green CI doesn't mean that the app builds.
- A finding that waits goes to BACKLOG.md with why. A review of the whole code is for an occasion, such as a release or a big redesign, not for a schedule. Its document lives in `Docs/` while its fixes are open; once they are done it goes, and what waits is in BACKLOG.md.

## Notes on the Docmost API

- The sign-in token comes only as the HttpOnly cookie `authToken`; the app sends it as `Authorization: Bearer`. A cookie sent along would take precedence, so the API client stores no cookies.
- `POST` calls without parameters need `{}` as their body.
- "Append note" (`pages/update` with `operation: append`) needs Redis sync enabled on the server (`COLLAB_DISABLE_REDIS` not set). It inserts at the end of the document, also after a page's footnotes, which Docmost's schema keeps last (`block+ footnotes?`); editors can't hold such a page as it is. So the app appends to no page with footnotes and says why.
- The web client's page view crashes while `localStorage.currentUser` is missing, so the web editor loads the home page first.
- `search` applies `limit` and `offset` to the matches and only then leaves out the pages the user may not open (license feature `page:permissions`), so a page of results can come back short while more follow. The next page starts at `offset + limit`, and on a server whose entitlements list the feature only an empty page is the last. A server whose license ran out keeps the restrictions without listing the feature; there a short page still ends the results, as "Load More" after every short result would ask for nothing elsewhere.
- Database dates: Docmost 0.98 stores `{start, end?}`, a day as `YYYY-MM-DD` and with "include time" a UTC instant; older servers store one ISO string, which 0.98 still takes (midnight UTC for a day). `bases/rows` resolves date filters in the `timeZone`, `today` and `weekStart` the request names; older servers drop those fields. A sort cursor too large for its values names its row instead, and fails with `400 {code: "BASE_CURSOR_STALE"}` (without `statusCode`) once that row changed: the list starts again from its first page.
- Calendar views (0.98) load with `bases/rows/calendar`: the rows whose date property (a date, "Created" or "Last edited"; another type gets a 400) meets the days `from` to `to`, both included, with the view's filter, at most 1000 (`limit`). No sorts, no cursor: `meta` says how many there are (`total`, `truncated`) and the time zone the server read the dates in (`timeZone`, UTC for one it doesn't know).

## License

Diderot is licensed under the [MIT license](LICENSE). The third-party code it ships and its licenses: [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md); the app shows them under Settings › About › Licenses.
