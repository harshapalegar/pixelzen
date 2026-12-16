#!/usr/bin/env python3
"""Prints how many pixels differ between two same-size screen captures (PNG), by colour only.

Raw bytes can't be compared: sips's BMP header and colour profile change between captures of the same pixels.
Usage: Scripts/pixel-diff.py a.png b.png
"""
import os
import struct
import subprocess
import sys
import tempfile


def pixels(path):
    out = os.path.join(tempfile.mkdtemp(), "image.bmp")
    subprocess.run(["sips", "-s", "format", "bmp", path, "--out", out], capture_output=True, check=True)
    data = open(out, "rb").read()
    offset = struct.unpack_from("<I", data, 10)[0]
    width, height = struct.unpack_from("<ii", data, 18)
    depth = struct.unpack_from("<H", data, 28)[0] // 8
    row = ((width * depth + 3) // 4) * 4
    return width, abs(height), [data[offset + y * row: offset + y * row + width * depth] for y in range(abs(height))], depth


wa, ha, a, da = pixels(sys.argv[1])
wb, hb, b, db = pixels(sys.argv[2])
if (wa, ha) != (wb, hb):
    print(wa * ha)
    sys.exit(0)
count = 0
for ra, rb in zip(a, b):
    if ra == rb:
        continue
    for x in range(wa):
        if ra[x * da: x * da + 3] != rb[x * db: x * db + 3]:
            count += 1
print(count)
