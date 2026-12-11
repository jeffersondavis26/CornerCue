"""Draws the CornerCue app icon: a white cane tapping a yellow crosswalk, on black."""
from PIL import Image, ImageDraw
import math, sys

S = 2048                      # draw big, then shrink for smooth edges
Y = (255, 212, 0)             # CornerCue yellow
W = (250, 250, 250)
R = (214, 32, 39)

def icon(size=1024):
    im = Image.new("RGB", (S, S), (0, 0, 0))
    d = ImageDraw.Draw(im)
    # Crosswalk bars in perspective: they shrink toward a vanishing point above the picture.
    vx, vy = S * 0.5, -S * 0.7
    left, right, bottom = S * 0.02, S * 0.98, S * 1.0
    def edge_x(x_bottom, y):
        t = (bottom - y) / (bottom - vy)
        return x_bottom + (vx - x_bottom) * t
    bars = [(0.72, 0.96), (0.50, 0.625), (0.345, 0.42), (0.235, 0.28)]
    for top, bot in bars:
        y0, y1 = S * top, S * bot
        d.polygon([(edge_x(left, y1), y1), (edge_x(right, y1), y1),
                   (edge_x(right, y0), y0), (edge_x(left, y0), y0)], fill=Y)
    # Cane: comes in from the top right, tip resting on the nearest bar.
    tip = (S * 0.36, S * 0.86)
    top_end = (S * 1.05, S * -0.05)
    width = S * 0.052
    ang = math.atan2(top_end[1] - tip[1], top_end[0] - tip[0])
    nx, ny = -math.sin(ang) * width / 2, math.cos(ang) * width / 2
    def seg(a, b, color):
        d.polygon([(a[0] + nx, a[1] + ny), (b[0] + nx, b[1] + ny), (b[0] - nx, b[1] - ny), (a[0] - nx, a[1] - ny)], fill=color)
    length = math.dist(tip, top_end)
    def along(f): return (tip[0] + math.cos(ang) * length * f, tip[1] + math.sin(ang) * length * f)
    # Tap ripples spreading through the stripe from the cane tip.
    for rad in [S * 0.11, S * 0.18]:
        box = [tip[0] - rad, tip[1] - rad * 0.42, tip[0] + rad, tip[1] + rad * 0.42]
        d.arc(box, start=0, end=360, fill=(0, 0, 0), width=int(S * 0.016))
    # Redraw the cane over the ripples, with a dark tip.
    seg(along(0.03), top_end, W)
    seg(along(0.03), along(0.26), R)
    end = along(0.03)
    r = width * 0.5
    d.ellipse([end[0] - r, end[1] - r, end[0] + r, end[1] + r], fill=R)   # rounded tip
    return im.resize((size, size), Image.LANCZOS)

if __name__ == "__main__":
    out = sys.argv[1] if len(sys.argv) > 1 else "icon.png"
    icon(1024).save(out)
