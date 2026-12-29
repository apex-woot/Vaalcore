"""Render the logo and the GitHub social preview. usage: make_assets.py <Inter ttf folder> <out folder>
Needs rsvg-convert (librsvg) and Pillow."""
import os
import subprocess
import sys

from PIL import Image, ImageDraw, ImageFilter, ImageFont

fonts, out = sys.argv[1], sys.argv[2]
here = os.path.dirname(os.path.abspath(__file__))
subprocess.run(["rsvg-convert", "-w", "1024", "-h", "1024", f"{here}/logo.svg", "-o", f"{out}/logo.png"], check=True)
icon = Image.open(f"{out}/logo.png").convert("RGBA")

# GitHub social preview, 1280x640: the icon and the name on the tile's dark grey, as PoE2 Mac Controller's.
W, H = 1280, 640
bg = Image.new("RGBA", (W, H), (30, 30, 31, 255))
glow = Image.new("RGBA", (W, H), (0, 0, 0, 0))
ImageDraw.Draw(glow).ellipse((60, 60, 580, 580), fill=(102, 181, 244, 46))
bg.alpha_composite(glow.filter(ImageFilter.GaussianBlur(90)))
bg.alpha_composite(icon.resize((440, 440), Image.LANCZOS), (100, 100))
d = ImageDraw.Draw(bg)
title = ImageFont.truetype(f"{fonts}/InterDisplay-Bold.ttf", 76)
sub = ImageFont.truetype(f"{fonts}/Inter-Medium.ttf", 28)
small = ImageFont.truetype(f"{fonts}/Inter-Regular.ttf", 26)
d.text((600, 196), "PoE2 Mac", font=title, fill=(242, 238, 230))
d.text((600, 282), "Boost", font=title, fill=(102, 181, 244))
d.text((602, 392), "Boost FPS for Path of Exile 2 on macOS:", font=sub, fill=(206, 204, 200))
d.text((602, 432), "about +90% in town on an M3 Max.", font=sub, fill=(206, 204, 200))
d.text((602, 506), "Unofficial · open source", font=small, fill=(140, 138, 134))
bg.convert("RGB").save(f"{out}/social-preview.png", optimize=True)
