#!/usr/bin/env python3
"""Import the app's UI icons from Phosphor Icons (@phosphor-icons/core, MIT).

Phosphor (https://phosphoricons.com, Helena Zhang & Tobias Fried) ships
pre-outlined 256x256 SVGs that compile into crisp native template vectors in
Xcode's asset catalogue.

We import three matched optical variants per glyph:
- `UI-<glyph>`          Phosphor Bold (24/256): matches 1.4-1.5pt UI borders &
                        medium/semibold typography at 12-20pt.
- `UI-<glyph>-regular`  Phosphor Regular (16/256): refined weight for large
                        hero/card icons (>= 22pt) and airy Classic chrome.
- `UI-<glyph>-duotone`  Bold stroke paired with Phosphor's 20% duotone interior
                        fill for subtle two-tone depth on accented/active icons.

    npm pack @phosphor-icons/core@2.1.1 && tar -xzf phosphor-icons-core-2.1.1.tgz
    python3 desktop/scripts/ui-icons.py package
"""
import json
import re
import shutil
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
ASSETS = ROOT / "desktop/Agentman/Resources/Assets.xcassets"

# Maps each VectorGlyph rawValue -> (phosphor_name, optional_svg_transform).
ICONS: dict[str, tuple[str, str | None]] = {
    # Git & lineage
    "gitPullRequest": ("git-pull-request", None),
    "gitMerge": ("git-merge", None),
    "gitPullRequestClosed": ("git-diff", None),
    "gitBranch": ("git-branch", None),
    "gitFork": ("git-fork", None),
    "handoff": ("arrows-left-right", None),
    # Preview & annotation
    "inspectElement": ("cursor-click", None),
    "camera": ("camera", None),
    "externalLink": ("arrow-square-out", None),
    "viewportFill": ("frame-corners", None),
    "viewportDesktop": ("monitor", None),
    "viewportTablet": ("device-tablet", None),
    "viewportMobile": ("device-mobile", None),
    "annotateRect": ("rectangle", None),
    "annotateArrow": ("arrow-up-right", None),
    "annotatePen": ("pencil-simple", None),
    "undo": ("arrow-u-up-left", None),
    "trash": ("trash-simple", None),
    # Navigation & panels
    "search": ("magnifying-glass", None),
    "panelLeft": ("sidebar-simple", None),
    "panelRight": ("sidebar-simple", "translate(256 0) scale(-1 1)"),
    "panelBottom": ("browser", "translate(0 256) scale(1 -1)"),
    "maximize": ("arrows-out-simple", None),
    "minimize": ("arrows-in-simple", None),
    "columns": ("square-split-horizontal", None),
    "rows": ("square-split-vertical", None),
    "chevronsUpDown": ("arrows-out-line-vertical", None),
    "chevronsDownUp": ("arrows-in-line-vertical", None),
    "filter": ("funnel-simple", None),
    "layoutGrid": ("squares-four", None),
    "moreHorizontal": ("dots-three", None),
    "back": ("caret-left", None),
    "forward": ("caret-right", None),
    "reload": ("arrow-clockwise", None),
    "plus": ("plus", None),
    "close": ("x", None),
    # Commands
    "play": ("play", None),
    "stop": ("stop", None),
    "flask": ("flask", None),
    "hammer": ("hammer", None),
    "database": ("database", None),
    "package": ("package", None),
    "rocket": ("rocket-launch", None),
    "broom": ("broom", None),
    # Messaging, files & tools
    "sideChat": ("chat-circle-text", None),
    "newChat": ("note-pencil", None),
    "reply": ("arrow-bend-up-left", None),
    "stash": ("bookmark-simple", None),
    "quote": ("quotes", None),
    "paperclip": ("paperclip", None),
    "mic": ("microphone", None),
    "arrowUp": ("arrow-up", None),
    "copy": ("copy", None),
    "check": ("check", None),
    "globe": ("globe-simple", None),
    "terminal": ("terminal", None),
    "code": ("code", None),
    "folder": ("folder-simple", None),
    "fileText": ("file-text", None),
    "history": ("clock-counter-clockwise", None),
    "barChart": ("chart-bar", None),
    "settings": ("gear-six", None),
    "pin": ("push-pin-simple", None),
    "bell": ("bell-simple", None),
    "shieldCheck": ("shield-check", None),
    "book": ("book-open-text", None),
    "key": ("key", None),
    "braces": ("brackets-curly", None),
    "wrench": ("wrench", None),
    "users": ("users", None),
    "listChecks": ("list-checks", None),
    "sun": ("sun", None),
    "sparkles": ("sparkle", None),
    "layers": ("stack", None),
    "diff": ("plus-minus", None),
    "wrapText": ("arrow-u-down-left", None),
    "listTree": ("tree-view", None),
    "arrowUpRight": ("arrow-up-right", None),
    "arrowRight": ("arrow-right", None),
    "arrowDown": ("arrow-down", None),
    "chevronDown": ("caret-down", None),
    "chevronUp": ("caret-up", None),
    "lock": ("lock-simple", None),
    "unlock": ("lock-simple-open", None),
    "eye": ("eye", None),
    "eyeOff": ("eye-slash", None),
    "clock": ("clock", None),
    "upload": ("upload-simple", None),
    "checkCircle": ("check-circle", None),
    "xCircle": ("x-circle", None),
    "alertTriangle": ("warning", None),
    "filePlus": ("file-plus", None),
    "folderPlus": ("folder-simple-plus", None),
    "link": ("link-simple", None),
    "pilcrow": ("paragraph", None),
    "palette": ("palette", None),
    "info": ("info", None),
    "moon": ("moon", None),
    "image": ("image", None),
    "alignLeft": ("text-align-left", None),
    "returnKey": ("key-return", None),
    "qrCode": ("qr-code", None),
}


def inner_markup(raw: str) -> str:
    match = re.search(r"<svg[^>]*>(.*)</svg>", raw, re.S)
    if not match:
        raise ValueError("unexpected svg markup")
    return match.group(1).strip()


def wrap_svg(inner: str, transform: str | None) -> str:
    if transform:
        inner = f'<g transform="{transform}">{inner}</g>'
    return (
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 256 256" '
        f'width="24" height="24" fill="#000000">\n  {inner}\n</svg>\n'
    )


def duotone_fills(raw_duotone: str) -> str:
    """Extract only the translucent 0.2-opacity fill layer from a Phosphor duotone SVG."""
    parts = re.findall(r'<[^>]+opacity="0\.2"[^>]*/?>', raw_duotone)
    return "".join(p.replace('opacity="0.2"', 'opacity="0.22"') for p in parts)


def write_imageset(name: str, filename: str, svg: str) -> None:
    folder = ASSETS / f"{name}.imageset"
    folder.mkdir(parents=True)
    (folder / filename).write_text(svg)
    (folder / "Contents.json").write_text(json.dumps({
        "images": [{"filename": filename, "idiom": "universal"}],
        "info": {"author": "xcode", "version": 1},
        "properties": {
            "preserves-vector-representation": True,
            "template-rendering-intent": "template",
        },
    }, indent=2) + "\n")


def main(package: Path) -> None:
    bold_dir = package / "assets/bold"
    reg_dir = package / "assets/regular"
    duo_dir = package / "assets/duotone"

    missing = []
    for name, _ in ICONS.values():
        if not (bold_dir / f"{name}-bold.svg").exists():
            missing.append(f"bold/{name}")
        if not (reg_dir / f"{name}.svg").exists():
            missing.append(f"regular/{name}")
        if not (duo_dir / f"{name}-duotone.svg").exists():
            missing.append(f"duotone/{name}")
    if missing:
        sys.exit(f"missing in phosphor: {', '.join(missing)}")

    for old in ASSETS.glob("UI-*.imageset"):
        shutil.rmtree(old)

    for glyph, (name, transform) in sorted(ICONS.items()):
        bold_inner = inner_markup((bold_dir / f"{name}-bold.svg").read_text())
        reg_inner = inner_markup((reg_dir / f"{name}.svg").read_text())
        duo_fill = duotone_fills((duo_dir / f"{name}-duotone.svg").read_text())

        write_imageset(f"UI-{glyph}", f"{glyph}.svg", wrap_svg(bold_inner, transform))
        write_imageset(f"UI-{glyph}-regular", f"{glyph}-regular.svg", wrap_svg(reg_inner, transform))
        write_imageset(f"UI-{glyph}-duotone", f"{glyph}-duotone.svg", wrap_svg(duo_fill + bold_inner, transform))

    print(f"imported {len(ICONS)} Phosphor UI icons (bold, regular, duotone) into {ASSETS.relative_to(ROOT)}")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("usage: ui-icons.py <unpacked @phosphor-icons/core package directory>")
    main(Path(sys.argv[1]))
