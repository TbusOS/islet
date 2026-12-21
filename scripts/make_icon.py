#!/usr/bin/env python3
"""Generate islet's app icon as Icon Composer documents (.icon) from code.

Output (committed to the repo, compiled by scripts/bundle.sh with actool):
  Support/AppIcon.icon      release icon: the islander sitting on its island, amber glow
  Support/AppIcon-Dev.icon  same picture with a green glow, so the dev build is easy to tell apart

Every layer is a plain SVG (solid fills only); Liquid Glass highlights, shadows and the
dark / clear / tinted appearances are rendered by the system from icon.json.

Usage:
  scripts/make_icon.py            regenerate both .icon folders
  scripts/make_icon.py --check    exit 1 if the committed folders differ from what this script makes
  scripts/make_icon.py --out DIR  write into DIR instead of Support/
Preview without opening Icon Composer:
  ictool Support/AppIcon.icon --export-image --output-file /tmp/a.png --platform macOS \
         --rendition Default --width 256 --height 256 --scale 2
  (ictool lives in Xcode.app/Contents/Applications/Icon Composer.app/Contents/Executables/)
"""
import filecmp, json, os, shutil, sys, tempfile

IVORY, INK, SPROUT, BLACK = "#F4F0E7", "#0F1C22", "#6EDEA2", "#000000"
AMBER = "#FFB334"
SEA = ("#11455A", "#3DB8A8")        # top -> bottom, default appearance
SEA_DARK = ("#071C26", "#1A6E6C")   # top -> bottom, dark appearance

BODY = ("M 512 240 C 652 240 752 382 752 574 C 752 722 676 796 512 796 "
        "C 348 796 272 722 272 574 C 272 382 372 240 512 240 Z")
ISLAND = "M 64 872 C 104 764 300 706 512 706 C 724 706 920 764 960 872 Z"


def srgb(hexs, a=1.0):
    h = hexs.lstrip("#")
    r, g, b = (int(h[i:i + 2], 16) / 255 for i in (0, 2, 4))
    return f"srgb:{r:.5f},{g:.5f},{b:.5f},{a:.5f}"


def svg(*shapes):
    return ('<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">\n'
            + "\n".join(shapes) + "\n</svg>\n")


def rect(x, y, w, h, r, c):
    return f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="{r}" ry="{r}" fill="{c}"/>'


def ellipse(cx, cy, rx, ry, c):
    return f'<ellipse cx="{cx}" cy="{cy}" rx="{rx}" ry="{ry}" fill="{c}"/>'


def circle(cx, cy, r, c):
    return f'<circle cx="{cx}" cy="{cy}" r="{r}" fill="{c}"/>'


def path(d, c):
    return f'<path d="{d}" fill="{c}"/>'


def layer(name, opacity=1.0, glass=True, tinted_white=None):
    d = {"image-name": f"{name}.svg", "name": name, "glass": glass, "hidden": False}
    if opacity < 1:
        d["opacity"] = opacity
    if tinted_white is not None:
        # Clear / tinted appearances drop colour; a black island would vanish there
        d["fill-specializations"] = [{"appearance": "tinted",
                                      "value": {"solid": srgb("#FFFFFF", tinted_white)}}]
    return d


def group(name, layers, translucent=False):
    return {"name": name, "layers": layers, "lighting": "individual",
            "shadow": {"kind": "neutral", "opacity": 0.5},
            "translucency": {"enabled": translucent, "value": 0.5}}


def icon(glow):
    assets = {
        "glow": svg(circle(838, 478, 40, glow)),
        "halo": svg(circle(838, 478, 78, glow)),
        "water": svg(rect(0, 842, 1024, 182, 0, IVORY)),
        "island": svg(path(ISLAND, BLACK)),
        "highlights": svg(circle(410, 506, 13, IVORY), circle(586, 506, 13, IVORY)),
        "eyes": svg(ellipse(424, 526, 40, 52, INK), ellipse(600, 526, 40, 52, INK)),
        "mouth": svg(path("M 492 598 Q 512 630 532 598 Z", INK)),
        "sprout": svg(rect(498, 192, 28, 70, 14, SPROUT),
                      path("M 512 206 Q 485 92 372 122 Q 399 236 512 206 Z", SPROUT),
                      path("M 512 206 Q 530 120 616 142 Q 598 228 512 206 Z", SPROUT)),
        "body": svg(path(BODY, IVORY)),
    }
    sea = {"linear-gradient": [srgb(SEA[0]), srgb(SEA[1])]}
    sea_dark = {"linear-gradient": [srgb(SEA_DARK[0]), srgb(SEA_DARK[1])]}
    doc = {
        "fill-specializations": [{"value": sea}, {"appearance": "dark", "value": sea_dark}],
        # Groups are listed top to bottom; the island sits above the islander and hides its base
        "groups": [
            group("light", [layer("glow", tinted_white=1.0), layer("halo", 0.28, glass=False)]),
            group("water", [layer("water", 0.22)], translucent=True),
            group("island", [layer("island", tinted_white=0.40)]),
            group("islander", [layer("highlights", glass=False), layer("eyes", glass=False),
                               layer("mouth", glass=False), layer("sprout"), layer("body")]),
        ],
        "supported-platforms": {"squares": "shared"},
    }
    return assets, doc


def write(dest, glow):
    assets, doc = icon(glow)
    if os.path.exists(dest):
        shutil.rmtree(dest)
    os.makedirs(os.path.join(dest, "Assets"))
    for name, content in assets.items():
        with open(os.path.join(dest, "Assets", f"{name}.svg"), "w", encoding="utf-8") as f:
            f.write(content)
    with open(os.path.join(dest, "icon.json"), "w", encoding="utf-8") as f:
        f.write(json.dumps(doc, indent=2) + "\n")


def generate(out_dir):
    write(os.path.join(out_dir, "AppIcon.icon"), AMBER)
    write(os.path.join(out_dir, "AppIcon-Dev.icon"), SPROUT)


def same_tree(a, b):
    cmp = filecmp.dircmp(a, b)
    if cmp.left_only or cmp.right_only or cmp.diff_files or cmp.funny_files:
        return False
    for sub in cmp.common_dirs:
        if not same_tree(os.path.join(a, sub), os.path.join(b, sub)):
            return False
    # dircmp compares shallowly by stat; compare bytes for the files it called equal
    return all(filecmp.cmp(os.path.join(a, f), os.path.join(b, f), shallow=False) for f in cmp.same_files)


def main():
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    args = sys.argv[1:]
    if args[:1] == ["--check"]:
        tmp = tempfile.mkdtemp(prefix="islet-icon-check.")
        try:
            generate(tmp)
            bad = [n for n in ("AppIcon.icon", "AppIcon-Dev.icon")
                   if not os.path.isdir(os.path.join(root, "Support", n))
                   or not same_tree(os.path.join(tmp, n), os.path.join(root, "Support", n))]
        finally:
            shutil.rmtree(tmp)
        if bad:
            print("icon out of date: " + ", ".join(bad) + " (run scripts/make_icon.py)", file=sys.stderr)
            return 1
        print("icon up to date")
        return 0
    out = args[1] if args[:1] == ["--out"] and len(args) > 1 else os.path.join(root, "Support")
    generate(out)
    print(f"wrote {out}/AppIcon.icon and {out}/AppIcon-Dev.icon")
    return 0


if __name__ == "__main__":
    sys.exit(main())
