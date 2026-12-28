#!/usr/bin/env python3
"""Draw the driver's icons into www/icons. Needs Pillow. Only rerun to change the drawing."""
import os
from PIL import Image, ImageDraw

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "www", "icons")
WHITE, TILE = (255, 255, 255, 255), (43, 62, 84, 255)
# Every icon carries its own tile: the glyph alone vanished on Composer's white window.


def icon(size, name, color=WHITE):
    s = 1024
    im = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    d.rounded_rectangle((0, 0, s - 1, s - 1), 180, fill=TILE)
    d.rounded_rectangle((190, 240, 834, 610), 46, outline=color, width=52)
    d.line((512, 610, 512, 720), fill=color, width=52)
    d.line((300, 760, 724, 760), fill=color, width=48)
    d.polygon([(180, 760), (320, 670), (320, 850)], fill=color)
    d.polygon([(844, 760), (704, 670), (704, 850)], fill=color)
    im.resize((size, size), Image.LANCZOS).save(os.path.join(OUT, name), dpi=(96, 96))   # Composer needs 96 DPI


for n in (70, 90, 300, 512, 1024):
    icon(n, "mount_%d.png" % n)
icon(16, "device_sm.png")
icon(32, "device_lg.png")
