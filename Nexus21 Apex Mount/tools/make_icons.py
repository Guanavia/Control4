#!/usr/bin/env python3
"""Write the driver's icons into www/icons. Needs Pillow.

python3 tools/make_icons.py             draw the standard icon
python3 tools/make_icons.py image.png   use your own image instead, centred on a white tile
Then run build.py. This repo is public: only commit artwork you have permission to publish.
"""
import os
import sys
from PIL import Image, ImageDraw

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "www", "icons")
WHITE, TILE = (255, 255, 255, 255), (43, 62, 84, 255)
# Every icon carries its own tile: the glyph alone vanished on Composer's white window.


def icon(size, name, color=WHITE):
    if len(sys.argv) > 1:
        art = Image.open(sys.argv[1]).convert("RGBA")
        tile = Image.new("RGBA", (1024, 1024), (0, 0, 0, 0))
        ImageDraw.Draw(tile).rounded_rectangle((0, 0, 1023, 1023), 180, fill=WHITE)
        scale = 860 / max(art.size)
        art = art.resize((max(1, round(art.width * scale)), max(1, round(art.height * scale))), Image.LANCZOS)
        tile.alpha_composite(art, ((1024 - art.width) // 2, (1024 - art.height) // 2))
        tile.resize((size, size), Image.LANCZOS).save(os.path.join(OUT, name), dpi=(96, 96))
        return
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
