#!/usr/bin/env python3
"""Render the battery overlay tiles and the "please charge" screen.

eips can only print text in portrait orientation, but the schedule is shown
in landscape (the server rotates the image by 90 degrees). So the battery
display is assembled from small pre-rotated PNG tiles that schedule-loop.sh
draws with `eips -g tile`.

The Kindle 4 eips cannot place an image at a position, it always draws at
the panel origin, which is the bottom left corner in landscape. So every tile
is padded with white up to that corner. The loop draws the tiles from right
to left, so each one only paints white over the area left of itself.

Output goes to kindle/battery/, copy that folder to /mnt/us/schedule/battery.

Usage (needs Pillow and a monospace font):
  python3 make-battery-images.py [--font /path/to/mono.ttf]
"""

import argparse
import os

from PIL import Image, ImageDraw, ImageFont

# Battery line in landscape pixels: left edge and top of the text, measured
# from the top left corner (the passe-partout covers about 33 px at the left)
BATT_X = 43
BATT_Y = 552
# Character cell size
CELL_W = 10
CELL_H = 20
FONT_SIZE = 16

# Line layout: "Akku " + three digit cells (space padded) + "%" + suffix.
# Tile name -> (text, first cell). Digits get one tile per cell, named
# <cell>-<digit> or <cell>-sp, e.g. 6-4.png for a "4" in cell 6.
TILES = {
    'akku': ('Akku ', 0),
    'pct': ('%', 8),
    # Suffixes are padded to the same width so they fully cover each other
    'none': (' ' * 14, 9),
    'low': (' - bitte laden', 9),
    'charging': (' (lädt)'.ljust(14), 9),
}
for cell in (5, 6, 7):
    TILES['%d-sp' % cell] = (' ', cell)
    for d in range(10):
        TILES['%d-%d' % (cell, d)] = (str(d), cell)

DEFAULT_FONTS = [
    '/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf',
    '/System/Library/Fonts/Menlo.ttc',
]


def rotate(img):
    # Same as `magick -rotate 90` on the server (clockwise)
    return img.transpose(Image.Transpose.ROTATE_270)


def tile(text, cell, font):
    # Landscape image from the left edge to the end of the text and from the
    # top of the text to the bottom edge, text placed at its cell
    x0 = BATT_X + cell * CELL_W
    img = Image.new('L', (x0 + CELL_W * len(text), 600 - BATT_Y), 255)
    draw = ImageDraw.Draw(img)
    for i, ch in enumerate(text):
        draw.text((x0 + i * CELL_W + CELL_W / 2, CELL_H / 2), ch, font=font, fill=0, anchor='mm')
    return rotate(img)


def empty_screen(font_path):
    img = Image.new('L', (800, 600), 255)
    draw = ImageDraw.Draw(img)
    big = ImageFont.truetype(font_path, 72)
    small = ImageFont.truetype(font_path, 32)
    draw.text((400, 250), 'Akku leer', font=big, fill=0, anchor='mm')
    draw.text((400, 350), 'Bitte Kindle aufladen', font=small, fill=0, anchor='mm')
    return rotate(img)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--font', help='monospace TrueType font')
    args = parser.parse_args()
    font_path = args.font or next(f for f in DEFAULT_FONTS if os.path.exists(f))
    font = ImageFont.truetype(font_path, FONT_SIZE)

    out = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'battery')
    os.makedirs(out, exist_ok=True)
    for name, (text, cell) in TILES.items():
        tile(text, cell, font).save(os.path.join(out, name + '.png'))
    empty_screen(font_path).save(os.path.join(out, 'empty.png'))


if __name__ == '__main__':
    main()
