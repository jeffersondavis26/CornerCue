"""Builds App Store screenshots (1320x2868, 6.9-inch) and a wide banner for CornerCue."""
from PIL import Image, ImageDraw, ImageFont
import sys, os
SHOTS = sys.argv[1]; OUT = sys.argv[2]; ICON = sys.argv[3]
Y = (255, 212, 0); K = (0, 0, 0)
F = "/System/Library/Fonts/SFNS.ttf"
def font(n, w=700):
    f = ImageFont.truetype(F, n)
    try: f.set_variation_by_axes([100, min(96, max(17, n // 2)), 400, w])
    except Exception: pass
    return f
def rounded(im, r):
    m = Image.new("L", im.size, 0); ImageDraw.Draw(m).rounded_rectangle([0, 0, *im.size], r, fill=255)
    o = Image.new("RGBA", im.size); o.paste(im, (0, 0), m); return o
def wrap(d, text, f, width):
    lines, cur = [], ""
    for w in text.split():
        t = (cur + " " + w).strip()
        if d.textlength(t, font=f) <= width: cur = t
        else: lines.append(cur); cur = w
    return lines + [cur]
pages = [("main.png", "Hear every corner before you reach it", "Street names, signals and crosswalks, read from OpenStreetMap."),
         ("bus.png", "Alerts along the way", "Bus stops, parking entrances, and a buzz if you drift while crossing."),
         ("camera.png", "A camera that reads the street", "Walk signals, crosswalk aim, tactile mats, signs and cars."),
         ("places.png", "\"Hey Siri, take me home\"", "Spoken directions to your saved places, plus Share Location."),
         ("card.png", "Every walk counts", "A log of your walks with share cards that describe themselves.")]
W, H = 1320, 2868
for i, (src, head, sub) in enumerate(pages, 1):
    im = Image.new("RGB", (W, H), K); d = ImageDraw.Draw(im)
    fh, fs = font(104, 800), font(52, 500)
    y = 150
    for ln in wrap(d, head, fh, W - 160):
        d.text((W / 2, y), ln, font=fh, fill=Y, anchor="ma"); y += 122
    y += 20
    for ln in wrap(d, sub, fs, W - 200):
        d.text((W / 2, y), ln, font=fs, fill=(255, 255, 255), anchor="ma"); y += 66
    y += 60
    shot = Image.open(os.path.join(SHOTS, src)).convert("RGB")
    sw = 1000; sh = int(shot.height * sw / shot.width)
    shot = rounded(shot.resize((sw, sh), Image.LANCZOS), 90)
    frame = Image.new("RGBA", (sw + 36, sh + 36)); ImageDraw.Draw(frame).rounded_rectangle([0, 0, sw + 35, sh + 35], 108, fill=Y)
    frame.alpha_composite(shot, (18, 18))
    im.paste(frame, ((W - frame.width) // 2, y), frame)   # runs off the bottom edge on purpose
    im.save(os.path.join(OUT, f"screenshot-{i}.png"))
# Banner 2400x1200: icon left, name and tagline right.
B = Image.new("RGB", (2400, 1200), K); d = ImageDraw.Draw(B)
ic = rounded(Image.open(ICON).convert("RGB").resize((760, 760), Image.LANCZOS), 170)
B.paste(ic, (170, 220), ic)
d.text((1060, 300), "CornerCue", font=font(230, 800), fill=Y)
yy = 620
for ln in ["Hear every corner.", "Walk with confidence."]:
    d.text((1070, yy), ln, font=font(96, 600), fill=(255, 255, 255)); yy += 120
d.text((1070, 900), "Free, for blind and low-vision walkers", font=font(46, 500), fill=Y)
B.save(os.path.join(OUT, "banner-2400x1200.png"))
B.resize((1200, 600), Image.LANCZOS).save(os.path.join(OUT, "banner-1200x600.png"))
