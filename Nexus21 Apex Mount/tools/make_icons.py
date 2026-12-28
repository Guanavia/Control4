#!/usr/bin/env python3
"""Draw the driver's icons into www/icons. Needs Pillow. Only rerun to change the drawing."""
import os
from PIL import Image, ImageDraw

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "www", "icons")
LIGHT, INK = (238, 241, 244, 255), (40, 44, 52, 255)   # Navigator tiles; Composer's white tree


def icon(size, name, color):
    s = 1024
    im = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    d.rounded_rectangle((110, 190, 914, 660), 50, outline=color, width=52)
    d.line((512, 660, 512, 760), fill=color, width=52)
    d.line((250, 800, 774, 800), fill=color, width=48)
    d.polygon([(130, 800), (270, 710), (270, 890)], fill=color)
    d.polygon([(894, 800), (754, 710), (754, 890)], fill=color)
    im.resize((size, size), Image.LANCZOS).save(os.path.join(OUT, name))


for n in (70, 90, 300, 512):
    icon(n, "mount_%d.png" % n, LIGHT)
icon(16, "device_sm.png", INK)
icon(32, "device_lg.png", INK)
