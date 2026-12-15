"""Generates docs/images/banner.png for the README. Run: python3 tools/make_banner.py (needs Pillow + the Inter font)."""
import sys
from PIL import Image, ImageDraw, ImageFont, ImageFilter

W, H = 1600, 560
FONT = "/usr/share/fonts/opentype/inter/"
def font(name, size):
    try: return ImageFont.truetype(FONT + name, size)
    except OSError: return ImageFont.load_default()

# Background: deep indigo → teal diagonal with two soft glows.
bg = Image.new("RGB", (W, H))
px = bg.load()
a, b = (17, 19, 38), (12, 46, 52)
for y in range(H):
    for x in range(W):
        t = (x / W) * 0.65 + (y / H) * 0.35
        px[x, y] = tuple(int(a[i] + (b[i] - a[i]) * t) for i in range(3))
glow = Image.new("RGBA", (W, H), (0, 0, 0, 0))
g = ImageDraw.Draw(glow)
g.ellipse([120, 40, 620, 540], fill=(79, 70, 229, 110))
g.ellipse([1100, 260, 1700, 760], fill=(52, 211, 153, 70))
bg = Image.alpha_composite(bg.convert("RGBA"), glow.filter(ImageFilter.GaussianBlur(120)))

icon = Image.open(sys.argv[1] if len(sys.argv) > 1 else "/tmp/mp.icns")  # render it first: python3 tools/make_icon.py /tmp/mp.icns
icon = icon.convert("RGBA").resize((330, 330), Image.LANCZOS)
bg.alpha_composite(icon, (110, 115))

d = ImageDraw.Draw(bg)
d.text((480, 150), "MacPanda", font=font("InterDisplay-Bold.otf", 112), fill=(255, 255, 255))
d.text((484, 285), "The free, open-source toolbox in your Mac's menu bar.", font=font("Inter-Medium.otf", 34), fill=(200, 205, 230))

pills = [("Screenshots + OCR", (99, 102, 241)), ("File Tools", (33, 179, 135)), ("Link Cleaner", (51, 140, 250)), ("Battery limit", (245, 158, 26))]
x, y = 484, 360
f = font("Inter-SemiBold.otf", 26)
for label, c in pills:
    w = int(d.textlength(label, font=f)) + 64
    d.rounded_rectangle([x, y, x + w, y + 52], radius=26, fill=c + (46,), outline=c + (200,), width=2)
    d.ellipse([x + 20, y + 20, x + 32, y + 32], fill=c)
    d.text((x + 42, y + 11), label, font=f, fill=(240, 242, 250))
    x += w + 14

out = "docs/images/banner.png"
bg.convert("RGB").save(out, optimize=True)
print(out)
