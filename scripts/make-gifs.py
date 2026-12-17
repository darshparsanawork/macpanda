#!/usr/bin/env python3
"""Turns `MacPanda --demo <dir>` frame folders into the README's GIFs.

    make demo                       # renders frames to build/demo and runs this script
    python3 scripts/make-gifs.py build/demo docs/images

Each folder holds PNG frames and frames.txt ("file<TAB>milliseconds<TAB>caption"). Every frame is
placed on a soft gradient with a shadow and the caption in a pill, then ffmpeg builds an optimised GIF.
Needs Pillow (pip install pillow) and ffmpeg.
"""
import os, subprocess, sys, tempfile
from PIL import Image, ImageDraw, ImageFilter, ImageFont

WIDTH = 960                      # output size limits in pixels
MAX_HEIGHT = 960
SYMBOLS = set("⌘⌥⇧⌃⏎↑↓←→·…•→")

def font(paths, size):
    for p in paths:
        if os.path.exists(p):
            try: return ImageFont.truetype(p, size)
            except OSError: pass
    return ImageFont.load_default()

TEXT_FONTS = ["/usr/share/fonts/opentype/inter/Inter-SemiBold.otf", "/System/Library/Fonts/SFNS.ttf",
              "/Library/Fonts/Arial.ttf", "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf"]
SYMBOL_FONTS = ["/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf", "/System/Library/Fonts/Apple Symbols.ttf",
                "/System/Library/Fonts/SFNS.ttf"]

def gradient(w, h):
    top, bottom = (49, 46, 129), (157, 23, 77)       # indigo → raspberry
    g = Image.new("RGB", (1, h))
    for y in range(h):
        t = y / max(1, h - 1)
        g.putpixel((0, y), tuple(int(a + (b - a) * t) for a, b in zip(top, bottom)))
    return g.resize((w, h))

def runs(text):
    """Splits a caption into (is_symbol, text) runs so ⌘/⌥/arrows use a font that has them."""
    out = []
    for ch in text:
        s = ch in SYMBOLS
        if out and out[-1][0] == s: out[-1][1] += ch
        else: out.append([s, ch])
    return out

def draw_caption(canvas, caption, scale):
    if not caption: return
    size = int(26 * scale)
    tf, sf = font(TEXT_FONTS, size), font(SYMBOL_FONTS, size)
    d = ImageDraw.Draw(canvas)
    parts = [(sf if s else tf, t) for s, t in runs(caption)]
    widths = [d.textlength(t, font=f) for f, t in parts]
    tw = sum(widths)
    pad_x, pad_y = int(22 * scale), int(12 * scale)
    w, h = int(tw + 2 * pad_x), int(size + 2 * pad_y)
    x0 = (canvas.width - w) // 2
    y0 = canvas.height - h - int(26 * scale)
    pill = Image.new("RGBA", canvas.size, (0, 0, 0, 0))
    ImageDraw.Draw(pill).rounded_rectangle([x0, y0, x0 + w, y0 + h], radius=h // 2, fill=(15, 15, 20, 215))
    canvas.alpha_composite(pill)
    x = x0 + pad_x
    for (f, t), tw_ in zip(parts, widths):
        d.text((x, y0 + pad_y + size * 0.05), t, font=f, fill=(255, 255, 255, 255))
        x += tw_

def needs_backing(img):
    """Free-standing views (no window) render with a transparent background: give them a dark card."""
    small = img.getchannel("A").resize((48, 48))
    return sum(1 for v in list(small.tobytes()) if v < 10) / (48 * 48) > 0.3

def compose(frame, caption, max_w, max_h):
    img = Image.open(frame).convert("RGBA")
    if needs_backing(img):
        card = Image.new("RGBA", img.size, (0, 0, 0, 0))
        ImageDraw.Draw(card).rounded_rectangle([0, 0, img.width - 1, img.height - 1], radius=28, fill=(38, 38, 42, 255))
        card.alpha_composite(img)
        img = card
    # Fit every frame of one animation into the same box.
    s = min(1.0, max_w / img.width, max_h / img.height)
    if s < 1: img = img.resize((int(img.width * s), int(img.height * s)), Image.LANCZOS)
    margin = 60
    cw = max_w + 2 * margin
    cap_space = int(cw * 0.12)
    ch = max_h + margin + cap_space
    canvas = gradient(cw, ch).convert("RGBA")
    x, y = (cw - img.width) // 2, margin + (max_h - img.height) // 2
    shadow = Image.new("RGBA", canvas.size, (0, 0, 0, 0))
    ImageDraw.Draw(shadow).rounded_rectangle([x + 4, y + 18, x + img.width - 4, y + img.height + 18], radius=30, fill=(0, 0, 0, 120))
    canvas.alpha_composite(shadow.filter(ImageFilter.GaussianBlur(28)))
    canvas.alpha_composite(img, (x, y))
    draw_caption(canvas, caption, cw / 1000)
    out = Image.new("RGB", canvas.size)
    out.paste(canvas, mask=canvas.getchannel("A"))
    scale = min(WIDTH / out.width, MAX_HEIGHT / out.height)
    return out.resize((int(out.width * scale) // 2 * 2, int(out.height * scale) // 2 * 2), Image.LANCZOS)

def build(folder, dest):
    rows = [l.split("\t") for l in open(os.path.join(folder, "frames.txt"), encoding="utf-8").read().splitlines() if l.strip()]
    sizes = [Image.open(os.path.join(folder, r[0])).size for r in rows]
    max_w, max_h = max(s[0] for s in sizes), max(s[1] for s in sizes)
    with tempfile.TemporaryDirectory() as tmp:
        listing = []
        for i, r in enumerate(rows):
            name, ms, cap = r[0], int(r[1]), (r[2] if len(r) > 2 else "")
            f = os.path.join(tmp, f"{i:04d}.png")
            compose(os.path.join(folder, name), cap, max_w, max_h).save(f)
            listing += [f"file '{f}'", f"duration {ms / 1000:.3f}"]
        listing.append(f"file '{os.path.join(tmp, f'{len(rows) - 1:04d}.png')}'")   # concat needs the last frame twice
        lst = os.path.join(tmp, "list.txt")
        open(lst, "w").write("\n".join(listing))
        vf = "fps=20,split[a][b];[a]palettegen=max_colors=200:stats_mode=diff[p];[b][p]paletteuse=dither=bayer:bayer_scale=4:diff_mode=rectangle"
        subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-f", "concat", "-safe", "0", "-i", lst, "-vf", vf, "-loop", "0", dest], check=True)
    print(f"{os.path.basename(dest)}: {len(rows)} frames, {os.path.getsize(dest) // 1024} KB")

if __name__ == "__main__":
    src, out = (sys.argv[1:3] + ["build/demo", "docs/images"])[:2] if len(sys.argv) >= 3 else ("build/demo", "docs/images")
    os.makedirs(out, exist_ok=True)
    for name in sorted(os.listdir(src)):
        d = os.path.join(src, name)
        if os.path.isfile(os.path.join(d, "frames.txt")):
            build(d, os.path.join(out, f"demo-{name}.gif"))
