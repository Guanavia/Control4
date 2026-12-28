#!/usr/bin/env python3
"""Write the driver's icons into www/icons. Needs Pillow.

python3 tools/make_icons.py             draw the standard icon
python3 tools/make_icons.py image.png   use your own image instead, centred on a white tile
Then run build.py. This repo is public: only commit artwork you have permission to publish.
"""
import os
import sys
from PIL import Image, ImageDraw, ImageFont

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



def button(size, kind):
    """One-touch buttons: a house, a memory number, or a stop square. Always drawn."""
    im = Image.new("RGBA", (1024, 1024), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    d.rounded_rectangle((0, 0, 1023, 1023), 180, fill=TILE)
    if kind == "home":
        d.polygon([(512, 200), (860, 520), (164, 520)], fill=WHITE)
        d.rectangle((270, 500, 754, 820), fill=WHITE)
        d.rectangle((442, 610, 582, 820), fill=TILE)
    elif kind == "stop":
        d.rounded_rectangle((270, 270, 754, 754), 50, fill=WHITE)
    else:
        d.rounded_rectangle((150, 200, 874, 824), 60, outline=WHITE, width=52)
        d.text((512, 512), kind[-1], font=ImageFont.load_default(size=480), fill=WHITE, anchor="mm",
               stroke_width=14, stroke_fill=WHITE)
    im.resize((size, size), Image.LANCZOS).save(os.path.join(OUT, "%s_%d.png" % (kind, size)), dpi=(96, 96))


for n in (70, 90, 300, 512, 1024):
    icon(n, "mount_%d.png" % n)
    for kind in ("home", "mem1", "mem2", "mem3", "stop"):
        button(n, kind)
icon(16, "device_sm.png")
icon(32, "device_lg.png")
