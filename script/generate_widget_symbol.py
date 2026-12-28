"""Generate the fffilm.viewfinder custom symbol for the widget extension.

The glyph is a viewfinder (four rounded corner brackets) around the three
"time slices" of the app icon, measured from design/icon/source. It is an
SF Symbols v3 interpolatable template: Ultralight-S, Regular-S and Black-S
share one contour structure, and the other weights and scales are derived
by the asset compiler. At 100 pt it occupies the same box, stroke and
baseline as the system "viewfinder" symbol.

Usage:
    python3 script/generate_widget_symbol.py \
        FFFilmWidgets/Assets.xcassets/fffilm.viewfinder.symbolset/fffilm.viewfinder.svg
"""
import sys

K = 0.5522847498  # cubic approximation of a quarter circle

BOX = 75.0           # outer size of the viewfinder at the Small scale, 100 pt
CENTER_Y = -35.2295  # cap-height midline (capline at -70.459)
SIDE = 8.0           # side bearing
ADVANCE = BOX + 2 * SIDE
ARM = 20.2           # bracket arm, outer corner to cap centre
RC = 6.7             # bracket centreline corner radius
SLAB_H = 42.3        # height of the brand mark inside the frame

# Brand slabs measured from design/icon/source (1024 px), normalised to 100 wide x 112 tall.
# Each slab: (x0, x1, top line (x_ref, y_ref, slope), bottom line (x_ref, y_ref, slope))
SLAB_LINES = [
    ((0.0, 35.1, -0.5414), (0.0, 112.0, -0.4936)),
    ((35.1, 25.1, -0.5503), (35.1, 106.8, -0.4866)),
    ((68.3, 17.7, -0.5584), (68.3, 103.1, -0.5237)),
]

WEIGHTS = {  # stroke, slab gap (brand units)
    "Ultralight": (2.0, 12.0),
    "Regular": (6.8, 8.0),
    "Black": (12.3, 5.0),
}
COLUMNS = {"Ultralight": 559.711, "Regular": 1449.84, "Black": 2933.4}

def f(v):
    s = f"{v:.4f}".rstrip("0").rstrip(".")
    return "0" if s in ("-0", "") else s

def bracket(t):
    """Top-left bracket in box space (y down, origin at the frame's outer corner)."""
    h = t / 2
    c = h + RC                 # arc centre (c, c)
    ro, ri = RC + h, max(RC - h, 0.4)
    pts = []
    # outer edge
    pts.append(("M", (0.0, ARM)))
    pts.append(("L", (0.0, c)))
    pts.append(("C", (0.0, c - ro * K), (c - ro * K, 0.0), (c, 0.0)))
    pts.append(("L", (ARM, 0.0)))
    # round cap at the end of the horizontal arm, centred (ARM, h)
    pts.append(("C", (ARM + h * K, 0.0), (ARM + h, h - h * K), (ARM + h, h)))
    pts.append(("C", (ARM + h, h + h * K), (ARM + h * K, t), (ARM, t)))
    # inner edge back to the vertical arm
    pts.append(("L", (c, t)))
    pts.append(("C", (c - ri * K, t), (t, c - ri * K), (t, c)))
    pts.append(("L", (t, ARM)))
    # round cap at the end of the vertical arm, centred (h, ARM)
    pts.append(("C", (t, ARM + h * K), (h + h * K, ARM + h), (h, ARM + h)))
    pts.append(("C", (h - h * K, ARM + h), (0.0, ARM + h * K), (0.0, ARM)))
    pts.append(("Z",))
    return pts

def transform(pts, fn):
    out = []
    for p in pts:
        if p[0] == "Z":
            out.append(p)
        else:
            out.append((p[0],) + tuple(fn(q) for q in p[1:]))
    return out

def reverse_if_mirrored(pts, mirrored_once):
    # Keep every contour in the same winding so a nonzero fill never cancels.
    if not mirrored_once:
        return pts
    # Rebuild the contour in reverse order.
    segs = []
    cur = pts[0][1]
    for p in pts[1:]:
        if p[0] == "Z":
            break
        segs.append((cur, p))
        cur = p[-1]
    rev = [("M", cur)]
    for start, p in reversed(segs):
        if p[0] == "L":
            rev.append(("L", start))
        else:
            rev.append(("C", p[2], p[1], start))
    rev.append(("Z",))
    return rev

def slabs(gap):
    s = SLAB_H / 112.0
    w = (100.0 - 2 * gap) / 3
    out = []
    for i, (top, bot) in enumerate(SLAB_LINES):
        x0 = i * (w + gap)
        x1 = x0 + w
        def yat(line, x):
            xr, yr, m = line
            return yr + m * (x - xr)
        quad = [(x0, yat(top, x0)), (x1, yat(top, x1)), (x1, yat(bot, x1)), (x0, yat(bot, x0))]
        mapped = [(BOX / 2 + (x - 50.0) * s, BOX / 2 + (y - 56.0) * s) for x, y in quad]
        out.append([("M", mapped[0]), ("L", mapped[1]), ("L", mapped[2]), ("L", mapped[3]), ("Z",)])
    return out

def contours(t, gap):
    base = bracket(t)
    cs = []
    for mx, my in [(False, False), (True, False), (True, True), (False, True)]:
        fn = lambda q, mx=mx, my=my: ((BOX - q[0]) if mx else q[0], (BOX - q[1]) if my else q[1])
        c = transform(base, fn)
        c = reverse_if_mirrored(c, mx != my)
        cs.append(c)
    cs.extend(slabs(gap))
    return cs

def to_glyph(cs):
    """Box space (y down from frame top) -> glyph space (x from left margin, y up negative from baseline)."""
    top = CENTER_Y - BOX / 2
    return [transform(c, lambda q: (SIDE + q[0], top + q[1])) for c in cs]

def path_d(cs):
    parts = []
    for c in cs:
        for p in c:
            if p[0] == "Z":
                parts.append("Z")
            else:
                parts.append(p[0] + " ".join(f"{f(x)} {f(y)}" for x, y in p[1:]))
    return "".join(parts)

def template():
    groups, margins = [], []
    for name in ["Black", "Regular", "Ultralight"]:
        t, gap = WEIGHTS[name]
        left = COLUMNS[name] - ADVANCE / 2
        d = path_d(to_glyph(contours(t, gap)))
        groups.append(f'  <g id="{name}-S" transform="matrix(1 0 0 1 {f(left)} 696)">\n   <path d="{d}"/>\n  </g>')
        margins.append(f'  <line id="right-margin-{name}-S" style="fill:none;stroke:#00AEEF;stroke-width:0.5;opacity:1.0;" x1="{f(left + ADVANCE)}" x2="{f(left + ADVANCE)}" y1="600.785" y2="720.121"/>')
        margins.append(f'  <line id="left-margin-{name}-S" style="fill:none;stroke:#00AEEF;stroke-width:0.5;opacity:1.0;" x1="{f(left)}" x2="{f(left)}" y1="600.785" y2="720.121"/>')
    href = "M0.993654 0L3.63775 0L29.3281-67.1323L30.0303-67.1323L30.0303-70.459L28.1226-70.459ZM11.6885-24.4799L46.9815-24.4799L46.2315-26.7285L12.4385-26.7285ZM55.1196 0L57.7637 0L30.6382-70.459L29.4326-70.459L29.4326-67.1323Z"
    guides = []
    for scale, base in [("S", 696), ("M", 1126), ("L", 1556)]:
        guides.append(f'  <g id="H-reference" style="fill:#27AAE1;stroke:none;" transform="matrix(1 0 0 1 339 {base})">\n   <path d="{href}"/>\n  </g>')
        guides.append(f'  <line id="Baseline-{scale}" style="fill:none;stroke:#27AAE1;opacity:1;stroke-width:0.5;" x1="263" x2="3036" y1="{base}" y2="{base}"/>')
        guides.append(f'  <line id="Capline-{scale}" style="fill:none;stroke:#27AAE1;opacity:1;stroke-width:0.5;" x1="263" x2="3036" y1="{f(base - 70.459)}" y2="{f(base - 70.459)}"/>')
    weights = [("Ultralight", 559.711), ("Thin", 856.422), ("Light", 1153.13), ("Regular", 1449.84), ("Medium", 1746.56), ("Semibold", 2043.27), ("Bold", 2339.98), ("Heavy", 2636.69), ("Black", 2933.4)]
    notes = ['  <rect height="2200" id="artboard" style="fill:white;opacity:1" width="3300" x="0" y="0"/>',
             '  <line style="fill:none;stroke:black;opacity:1;stroke-width:0.5;" x1="263" x2="3036" y1="292" y2="292"/>',
             '  <text style="stroke:none;fill:black;font-family:sans-serif;font-size:13;font-weight:bold;" transform="matrix(1 0 0 1 263 322)">Weight/Scale Variations</text>']
    for n, x in weights:
        notes.append(f'  <text style="stroke:none;fill:black;font-family:sans-serif;font-size:13;text-anchor:middle;" transform="matrix(1 0 0 1 {x} 322)">{n}</text>')
    notes += ['  <text style="stroke:none;fill:black;font-family:sans-serif;font-size:13;" transform="matrix(1 0 0 1 263 726)">Small</text>',
              '  <text style="stroke:none;fill:black;font-family:sans-serif;font-size:13;" transform="matrix(1 0 0 1 263 1156)">Medium</text>',
              '  <text style="stroke:none;fill:black;font-family:sans-serif;font-size:13;" transform="matrix(1 0 0 1 263 1586)">Large</text>',
              '  <line style="fill:none;stroke:black;opacity:1;stroke-width:0.5;" x1="263" x2="3036" y1="1903" y2="1903"/>',
              '  <text id="template-version" style="stroke:none;fill:black;font-family:sans-serif;font-size:13;text-anchor:end;" transform="matrix(1 0 0 1 3036 1933)">Template v.3.0</text>',
              '  <text style="stroke:none;fill:black;font-family:sans-serif;font-size:13;text-anchor:end;" transform="matrix(1 0 0 1 3036 1951)">Requires Xcode 13 or greater</text>',
              '  <text id="descriptive-name" style="stroke:none;fill:black;font-family:sans-serif;font-size:13;text-anchor:end;" transform="matrix(1 0 0 1 3036 1969)">FFFilm viewfinder with time slices</text>',
              '  <text style="stroke:none;fill:black;font-family:sans-serif;font-size:13;text-anchor:end;" transform="matrix(1 0 0 1 3036 1987)">Typeset at 100 points</text>']
    return "\n".join([
        '<?xml version="1.0" encoding="UTF-8"?>',
        '<!DOCTYPE svg',
        'PUBLIC "-//W3C//DTD SVG 1.1//EN"',
        '       "http://www.w3.org/Graphics/SVG/1.1/DTD/svg11.dtd">',
        '<svg version="1.1" xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="3300" height="2200">',
        ' <!--glyph: "fffilm.viewfinder", point size: 100.0, template writer version: "FFFilm script/generate_widget_symbol.py"-->',
        ' <g id="Notes">', *notes, ' </g>',
        ' <g id="Guides">', *guides, *margins, ' </g>',
        ' <g id="Symbols">', *groups, ' </g>',
        '</svg>', ''])

if __name__ == "__main__":
    with open(sys.argv[1], "w") as fh:
        fh.write(template())
