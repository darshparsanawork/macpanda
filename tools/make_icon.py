"""Generates Resources/AppIcon.icns — a panda face on a gradient squircle. Run: python3 tools/make_icon.py Resources/AppIcon.icns"""
import sys
from PIL import Image, ImageDraw, ImageFilter

S = 1024
SS = 2  # supersample for smooth edges
W = S * SS

def grad(w, h, top, bot):
    g = Image.new("RGBA", (w, h))
    px = g.load()
    for y in range(h):
        for x in range(w):
            t = (x * 0.3 + y * 0.7) / max(w, h)
            px[x, y] = tuple(int(top[i] + (bot[i] - top[i]) * t) for i in range(3)) + (255,)
    return g

base = Image.new("RGBA", (W, W), (0, 0, 0, 0))
m = 100 * SS
shadow = Image.new("RGBA", (W, W), (0, 0, 0, 0))
ImageDraw.Draw(shadow).rounded_rectangle([m, m + 18 * SS, W - m, W - m + 18 * SS], radius=185 * SS, fill=(0, 0, 0, 120))
base = Image.alpha_composite(base, shadow.filter(ImageFilter.GaussianBlur(22 * SS)))
mask = Image.new("L", (W, W), 0)
ImageDraw.Draw(mask).rounded_rectangle([m, m, W - m, W - m], radius=185 * SS, fill=255)
bg = grad(W // 8, W // 8, (52, 211, 153), (79, 70, 229)).resize((W, W), Image.BICUBIC)
base.paste(bg, (0, 0), mask)

d = ImageDraw.Draw(base)
cx, cy = W // 2, int(W * 0.54)
def circ(x, y, r, fill):
    d.ellipse([x - r, y - r, x + r, y + r], fill=fill)
black = (24, 24, 32, 255)
white = (255, 255, 255, 255)
# ears
circ(cx - int(W * 0.205), cy - int(W * 0.215), int(W * 0.095), black)
circ(cx + int(W * 0.205), cy - int(W * 0.215), int(W * 0.095), black)
# head
d.ellipse([cx - int(W * 0.255), cy - int(W * 0.235), cx + int(W * 0.255), cy + int(W * 0.215)], fill=white)
# eye patches (tilted ovals)
for sx in (-1, 1):
    patch = Image.new("RGBA", (W, W), (0, 0, 0, 0))
    pd = ImageDraw.Draw(patch)
    ex, ey = cx + sx * int(W * 0.1), cy - int(W * 0.025)
    pd.ellipse([ex - int(W * 0.065), ey - int(W * 0.085), ex + int(W * 0.065), ey + int(W * 0.07)], fill=black)
    patch = patch.rotate(sx * -28, center=(ex, ey), resample=Image.BICUBIC)
    base = Image.alpha_composite(base, patch)
d = ImageDraw.Draw(base)
for sx in (-1, 1):
    ex, ey = cx + sx * int(W * 0.095), cy - int(W * 0.03)
    circ(ex, ey, int(W * 0.024), white)
    circ(ex + sx * int(W * 0.004), ey + int(W * 0.004), int(W * 0.012), black)
# nose + mouth
d.ellipse([cx - int(W * 0.038), cy + int(W * 0.065), cx + int(W * 0.038), cy + int(W * 0.105)], fill=black)
d.arc([cx - int(W * 0.06), cy + int(W * 0.07), cx, cy + int(W * 0.15)], 20, 160, fill=black, width=int(W * 0.012))
d.arc([cx, cy + int(W * 0.07), cx + int(W * 0.06), cy + int(W * 0.15)], 20, 160, fill=black, width=int(W * 0.012))

img = base.resize((S, S), Image.LANCZOS)
img.save(sys.argv[1], sizes=[(16, 16), (32, 32), (64, 64), (128, 128), (256, 256), (512, 512), (1024, 1024)])
img.resize((256, 256), Image.LANCZOS).save("/tmp/macpanda_icon_preview.png")
