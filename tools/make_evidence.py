"""Build docs/evidence.png: the browser proof on top, the bench numbers below.

Run with the bundled Pillow:
  python tools/make_evidence.py mw_hero.jpg bench.txt docs/evidence.png

The bench output mixes ASCII numbers with Chinese units, so each line is drawn
run by run: ASCII with a monospace face (columns stay aligned), CJK with a face
that actually has the glyphs.
"""

import re
import sys
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

BG = (15, 17, 21)
PANEL = (22, 26, 33)
FG = (226, 232, 240)
DIM = (148, 163, 184)
ACCENT = (129, 140, 248)
GREEN = (74, 222, 128)

MONO = r"C:\Windows\Fonts\consola.ttf"
MONO_BOLD = r"C:\Windows\Fonts\consolab.ttf"
CJK = r"C:\Windows\Fonts\msyh.ttc"

ANSI = re.compile(r"\x1b\[[0-9;]*[A-Za-z]")


def runs(text: str):
    """Split a line into (is_ascii, text) runs."""
    out = []
    for ch in text:
        ascii_ = ord(ch) < 0x2E80
        if out and out[-1][0] == ascii_:
            out[-1][1] += ch
        else:
            out.append([ascii_, ch])
    return out


def draw_line(draw, x, y, text, ascii_font, cjk_font, fill):
    for ascii_, chunk in runs(text):
        font = ascii_font if ascii_ else cjk_font
        draw.text((x, y), chunk, font=font, fill=fill)
        x += draw.textlength(chunk, font=font)


def main() -> int:
    hero_path, bench_path, out_path = sys.argv[1], sys.argv[2], sys.argv[3]
    width = 1400
    pad = 28

    hero = Image.open(hero_path).convert("RGB")
    keep_h = int(hero.height * 0.62)
    hero = hero.crop((0, 0, hero.width, keep_h))
    scale = (width - pad * 2) / hero.width
    hero = hero.resize((width - pad * 2, int(hero.height * scale)), Image.LANCZOS)

    bench_lines = []
    for raw in Path(bench_path).read_text(encoding="utf-8", errors="replace").splitlines():
        line = ANSI.sub("", raw).replace("\t", "    ").rstrip()
        if line.startswith("moon run"):
            continue
        bench_lines.append(line)
    while bench_lines and not bench_lines[-1].strip():
        bench_lines.pop()

    title_font = ImageFont.truetype(MONO_BOLD, 22)
    title_cjk = ImageFont.truetype(CJK, 20)
    body_font = ImageFont.truetype(MONO, 17)
    body_cjk = ImageFont.truetype(CJK, 17)
    line_h = 23

    term_top = pad + hero.height + pad
    term_h = 96 + line_h * len(bench_lines)
    height = term_top + term_h + pad

    img = Image.new("RGB", (width, height), BG)
    draw = ImageDraw.Draw(img)
    img.paste(hero, (pad, pad))

    draw.rounded_rectangle(
        [pad, term_top, width - pad, term_top + term_h], radius=14, fill=PANEL
    )
    draw_line(
        draw, pad + 22, term_top + 18, "moon run cmd/main -- bench", title_font, title_cjk, ACCENT
    )
    y = term_top + 58
    for line in bench_lines:
        color = FG
        if line.startswith(("benchmark", "encoding", "frame ")) or not line.strip():
            color = DIM
        if "hot paths" in line:
            color = GREEN
        draw_line(draw, pad + 22, y, line, body_font, body_cjk, color)
        y += line_h

    Path(out_path).parent.mkdir(parents=True, exist_ok=True)
    img.save(out_path, optimize=True)
    print(f"wrote {out_path} {img.width}x{img.height}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
