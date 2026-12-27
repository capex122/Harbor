"""Fails when a small BMP of the screen is black apart from the clock and the home bar."""
import struct, sys

try:
    d = open(sys.argv[1], "rb").read()
except OSError:
    sys.exit(1)
start, width, height, depth = *struct.unpack_from("<I", d, 10), *struct.unpack_from("<ii", d, 18), struct.unpack_from("<H", d, 28)[0]
size = depth // 8
row = (width * size + 3) // 4 * 4
rows = [d[start + y * row:start + y * row + width * size] for y in range(abs(height))]
# Rows run from the bottom up unless the height is negative. A fourth byte is transparency, not light.
if height > 0:
    rows.reverse()
light = [v for r in rows[len(rows) // 7:len(rows) * 14 // 15] for k, v in enumerate(r) if k % size < 3]
sys.exit(max(light, default=0) < 60)
