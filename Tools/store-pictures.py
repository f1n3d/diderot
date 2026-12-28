#!/usr/bin/env python3
"""The App Store's pictures: each screenshot of Tools/screenshots.sh in a device's frame, under a headline. Every picture
has the color of one of the app's icon themes (`AppTheme`), and the app in it wears the same one. Google Chrome draws
them, in the sizes App Store Connect asks for, into Tools/screenshots/store/<device>/<language>/ (git-ignored).

    Tools/store-pictures.py
"""
import html
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SHOTS = ROOT / "Tools/screenshots"
ICONS = ROOT / "Diderot/Resources/Assets.xcassets"
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"

# Colors from Design/dezente_farbpaletten_f_r_diderot.html: the ground from its light to its dark end, lit from the top
# left like the icons, then the headline and the line below it. [[…]] in a headline is drawn as a selection.
PICTURES = {
    "1-page": (("#5E7A6B", "#354C3F", "#1F352A"), "#F4F2EE", "#CFE9D8", {
        "en": ("Your Docmost wiki\nas a native app", "Read and write pages, live with everyone on the web and offline too."),
        "de": ("Dein Docmost-Wiki\nals native App", "Seiten lesen und schreiben, live mit allen im Web und auch offline.")}),
    "2-selection": (("#DDECF8", "#D1E5F5", "#B4CCDE"), "#20333E", "#364956", {
        "en": ("Select [[across]]\n[[several]] blocks", "Copy, type over and format, from the middle of one line to the middle of another."),
        "de": ("Markiere [[über]]\n[[mehrere]] Blöcke", "Kopieren, überschreiben und formatieren, von mitten im Satz bis mitten im Satz.")}),
    "3-share": (("#4E616E", "#364956", "#20333E"), "#F4F2EE", "#D1E5F5", {
        "en": ("Share a page\nwith anyone", "Turn on a public link, and people read the page in their browser, without signing in."),
        "de": ("Teile Seiten,\nmit wem du willst", "Schalte einen öffentlichen Link ein, und alle lesen die Seite im Browser, ohne Anmeldung.")}),
    "4-roadmap": (("#F4F2EE", "#EDEAE4", "#DCD2CA"), "#362F2A", "#655D57", {
        "en": ("Tables, diagrams\nand much more", "Tasks, callouts, code, formulas, images and files, edited right on the page."),
        "de": ("Tabellen, Code\nund Diagramme", "Aufgaben, Hinweise, Formeln, Bilder und Dateien, direkt auf der Seite bearbeitet.")}),
    "5-comments": (("#75697C", "#4D4352", "#362D3B"), "#F4F2EE", "#ECDEF0", {
        "en": ("Talk it over\nwhere it’s written", "Comments on the passage itself, with replies and mentions."),
        "de": ("Besprecht es dort,\nwo es steht", "Kommentare direkt an der Textstelle, mit Antworten und Erwähnungen.")}),
    "6-board": (("#E9EDE9", "#DEE4DE", "#C2CBC3"), "#171D19", "#424844", {
        "en": ("Your team’s tasks\non one board", "Boards, tables and calendars from Docmost databases. Needs a Docmost license with databases."),
        "de": ("Team-Aufgaben\nauf einem Board", "Boards, Tabellen und Kalender aus Docmost-Datenbanken. Braucht eine Docmost-Lizenz mit Datenbanken.")}),
    "7-icons": (("#3A7D58", "#1F5C3D", "#123A26"), "#F4F2EE", "#CFE9D8", {
        "en": ("Six icons,\nsix colors", "Pick an app icon in Settings, and the whole app takes its colors."),
        "de": ("Sechs Symbole,\nsechs Farben", "Wähle in den Einstellungen ein App-Symbol, und die ganze App nimmt seine Farben an.")}),
}

# Width and height of the picture, side margin, top margin, headline, line below it, frame, corner of the screen.
DEVICES = {
    "iPhone_18_Pro_Max": dict(w=1320, h=2868, side=96, top=150, title=124, sub=50, bezel=26, corner=152, island=True),
    "iPad_Pro_13-inch_(M5)": dict(w=2064, h=2752, side=170, top=150, title=150, sub=58, bezel=50, corner=48, island=False),
}

PAGE = """<!doctype html><meta charset="utf-8"><style>
* {{ margin: 0; box-sizing: border-box }}
body {{ width: {w}px; height: {h}px; overflow: hidden; padding: {top}px {side}px 0;
  background: linear-gradient(150deg, {light}, {base} 45%, {deep}); }}
h1 {{ font: 600 {title}px/1.08 Baskerville; letter-spacing: -0.015em; color: {ink}; white-space: pre }}
p {{ font: 400 {sub}px/1.36 system-ui; color: {soft}; margin-top: {gap}px; text-wrap: balance }}
mark {{ position: relative; color: inherit; background: #4E616E40; padding: .02em .05em .02em; margin: 0 -.05em }}
mark::before {{ content: ""; position: absolute; top: 0; bottom: 0; width: .045em; background: #4E616E }}
mark::after {{ content: ""; position: absolute; width: .2em; height: .2em; border-radius: 50%; background: #4E616E }}
mark.from::before {{ left: -.02em }} mark.from::after {{ left: -.0975em; top: -.13em }}
mark.to::before {{ right: -.02em }} mark.to::after {{ right: -.0975em; bottom: -.13em }}
.device {{ position: relative; margin-top: {drop}px; padding: {bezel}px; border-radius: {outer}px; background: #101211;
  box-shadow: 0 0 0 3px #6f7672, 0 40px 90px #0000004d }}
.device img {{ display: block; width: 100%; border-radius: {corner}px }}
.island {{ position: absolute; left: 50%; top: {island_top}px; width: {island_w}px; height: {island_h}px;
  transform: translateX(-50%); border-radius: 99px; background: #000 }}
.icons {{ display: flex; justify-content: space-between; margin-top: {drop}px }}
.icons img {{ width: 13.6%; border-radius: 23% }}
</style><h1>{headline}</h1><p>{line}</p>{icons}<div class="device"><img src="{shot}">{island_box}</div>"""


def headline(text):
    """The selection's first line begins it and its last one ends it, each with iOS's handle."""
    first, _, rest = html.escape(text).partition("[[")
    if not rest:
        return first
    return first + '<mark class="from">' + rest.replace("]]", "</mark>").replace("[[", '<mark class="to">')


def draw(device, language, name, folder):
    d = DEVICES[device]
    (light, base, deep), ink, soft, texts = PICTURES[name]
    title, line = texts[language]
    shot = SHOTS / device / language / f"{name}.png"
    if not shot.exists():
        sys.exit(f"{shot} is missing: run Tools/screenshots.sh")
    icons = "".join(f'<img src="{(ICONS / f"AppLogo-{t}.imageset/logo.png").as_uri()}">'
                    for t in ("Sage", "Slate", "Stone", "Plum", "Moss", "Classic")) if name == "7-icons" else ""
    scale = (d["w"] - 2 * d["side"] - 2 * d["bezel"]) / d["w"]  # of the screenshot, in which a point is 3 pixels
    page = Path(folder) / f"{device}-{language}-{name}.html"
    page.write_text(PAGE.format(
        **{k: d[k] for k in ("w", "h", "side", "top", "title", "sub", "bezel", "corner")},
        light=light, base=base, deep=deep, ink=ink, soft=soft, gap=d["sub"] * 0.7, drop=d["sub"] * 1.5,
        outer=d["corner"] + d["bezel"], headline=headline(title), line=html.escape(line), shot=shot.as_uri(),
        icons=f'<div class="icons">{icons}</div>' if icons else "",
        island_top=d["bezel"] + 42 * scale, island_w=288 * scale, island_h=111 * scale,
        island_box='<div class="island"></div>' if d["island"] else ""))
    out = SHOTS / "store" / device / language / f"{name}.png"
    out.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run([CHROME, "--headless", f"--user-data-dir={folder}/{page.stem}", "--hide-scrollbars",
                    "--force-device-scale-factor=1", f"--window-size={d['w']},{d['h']}", f"--screenshot={out}", page.as_uri()],
                   check=True, capture_output=True, timeout=60)
    print(out.relative_to(ROOT))


with tempfile.TemporaryDirectory() as folder, ThreadPoolExecutor(4) as pool:
    jobs = [pool.submit(draw, device, language, name, folder) for device in DEVICES for language in ("en", "de") for name in PICTURES]
    for job in jobs:
        job.result()
