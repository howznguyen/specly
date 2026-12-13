"""Final Specly mark: B2 Flush, bottle green. Run from logo/: uv run --with fonttools python final/build_final.py <InterDisplay-SemiBold.ttf>"""
import sys, os, json, shutil
sys.path.insert(0, "concepts-r2")
from build import rr_poly, R
from fontTools.ttLib import TTFont
from fontTools.pens.svgPathPen import SVGPathPen
from fontTools.pens.boundsPen import BoundsPen
r = 4
SPEC = [(40,40,R),(120,40,r),(120,92,r),(164,92,r),(164,164,r),(120,164,r),(120,216,r),(40,216,R)]
RESP = [(136,40,r),(216,40,R),(216,216,R),(136,216,r),(136,180,r),(180,180,r),(180,76,r),(136,76,r)]
SP, RP = rr_poly(SPEC, 0), rr_poly(RESP, 0)
BOTTLE, BOTTLE_TOP, MINT, MID = "#14532D", "#1E6B45", "#B4E9C9", "#2E8B57"
def svg(w, h, body, title, vb=None):
    return f'<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" viewBox="{vb or f"0 0 {w} {h}"}"><title>{title}</title>{body}</svg>\n'
def mark(spec, resp): return f'<path d="{SP}" fill="{spec}"/><path d="{RP}" fill="{resp}"/>'
out = "final"
files = {
 "mark-light.svg": svg(256,256, mark(BOTTLE, MID), "Specly mark, for light backgrounds"),
 "mark-dark.svg": svg(256,256, mark("#FFFFFF", MINT), "Specly mark, for dark backgrounds"),
 "mark-mono-black.svg": svg(256,256, mark("#111111", "#111111"), "Specly mark, one colour"),
 "mark-mono-white.svg": svg(256,256, mark("#FFFFFF", "#FFFFFF"), "Specly mark, one colour reversed"),
 "tile.svg": svg(256,256,
    f'<defs><linearGradient id="f" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="{BOTTLE_TOP}"/><stop offset="1" stop-color="{BOTTLE}"/></linearGradient></defs>'
    f'<rect width="256" height="256" rx="58" fill="url(#f)"/>' + f'<g transform="translate(25.6 25.6) scale(0.8)">{mark("#FFFFFF", MINT)}</g>',
    "Specly tile (flat, for UI and web; the app icon is AppIcon.icon)"),
}
# wordmark: InterDisplay SemiBold outlines, mark height 256, cap height ~ 0.5 of mark
font = TTFont(sys.argv[1]); gs = font.getGlyphSet(); cmap = font.getBestCmap(); upm = font["head"].unitsPerEm
cap = font["OS/2"].sCapHeight
scale = 112 / cap  # cap height 112 units on the 256 mark
track = -0.012 * upm
x = 0; paths = []
for ch in "Specly":
    g = cmap[ord(ch)]; pen = SVGPathPen(gs); gs[g].draw(pen)
    paths.append(f'<path transform="translate({x*scale:.2f} 0) scale({scale:.5f} {-scale:.5f})" d="{pen.getCommands()}"/>')
    x += gs[g].width + track
textw = (x - track) * scale
gap = 64; W = 256 + gap + textw + 8; base = 128 + 112/2  # baseline so caps centre on the mark
def wordmark(spec, resp, ink, title):
    return svg(round(W), 256, mark(spec, resp) + f'<g fill="{ink}" transform="translate({256+gap} {base})">' + "".join(paths) + "</g>", title)
files["wordmark-light.svg"] = wordmark(BOTTLE, MID, "#16181D", "Specly wordmark, light backgrounds")
files["wordmark-dark.svg"] = wordmark("#FFFFFF", MINT, "#F4F5F7", "Specly wordmark, dark backgrounds")
files["wordmark-mono-black.svg"] = wordmark("#111111", "#111111", "#111111", "Specly wordmark, one colour")
files["wordmark-mono-white.svg"] = wordmark("#FFFFFF", "#FFFFFF", "#FFFFFF", "Specly wordmark, one colour reversed")
for n, s in files.items(): open(os.path.join(out, n), "w").write(s)
# AppIcon.icon: same layer setup as the approved bottle concept, refined geometry
src = "concepts-r2/flush-bottle/Specly.icon"; dst = os.path.join(out, "AppIcon.icon")
shutil.rmtree(dst, ignore_errors=True); os.makedirs(dst + "/Assets")
shutil.copy(src + "/icon.json", dst + "/icon.json")
for k, d in (("spec", SP), ("resp", RP)):
    open(f"{dst}/Assets/{k}.svg", "w").write(f'<svg xmlns="http://www.w3.org/2000/svg" width="512" height="512" viewBox="0 0 256 256"><path d="{d}" fill="#000000"/></svg>\n')
print("ok", round(W))
