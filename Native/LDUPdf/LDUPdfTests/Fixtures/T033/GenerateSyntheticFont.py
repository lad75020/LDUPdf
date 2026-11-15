"""Generate an original synthetic TrueType fixture using only Python stdlib.
No installed fonts, user data or runtime font lookup. Box glyphs deliberately
exercise shaping positions/cmap/embedding rather than typography quality.
Run only to author the fixture, never as a production dependency.
"""
import pathlib
import struct

pack = struct.pack
u16 = lambda *x: pack('>' + 'H' * len(x), *x)
s16 = lambda *x: pack('>' + 'h' * len(x), *x)
u32 = lambda *x: pack('>' + 'I' * len(x), *x)
chars = sorted(set(range(32, 127)) | set(map(ord, 'שלום עולם日本語のテキスト')))
nglyphs = len(chars) + 1
# One rectangular closed contour. Space has an empty glyph and the same advance.
rectangle = s16(1, 50, 0, 550, 700) + u16(3, 0) + bytes([1, 1, 1, 1]) + s16(50, 500, 0, -500) + s16(0, 0, 700, 0)
glyf = bytearray()
locations = [0]
for char in [0] + chars:
    glyf.extend(b'\0' * 10 if char == 32 else rectangle)
    while len(glyf) % 4:
        glyf.append(0)
    locations.append(len(glyf))
head = u32(0x10000, 0x10000, 0, 0x5F0F3CF5) + u16(3, 1000) + b'\0' * 16 + s16(0, 0, 600, 800) + u16(0, 8) + s16(2, 1, 0)
hhea = u32(0x10000) + s16(800, -200, 0) + u16(600) + s16(0, 0, 600, 1, 0, 0) + b'\0' * 8 + s16(0) + u16(nglyphs)
maxp = u32(0x10000) + u16(nglyphs, 4, 1, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0)
# Format 4 maps one codepoint per segment with an explicit delta.
segments = [(c, c, (i + 1 - c) % 65536) for i, c in enumerate(chars)] + [(65535, 65535, 1)]
nseg = len(segments)
power = 2 ** (nseg.bit_length() - 1)
format4 = u16(4, 16 + nseg * 8, 0, nseg * 2, power * 2, power.bit_length() - 1, nseg * 2 - power * 2)
format4 += u16(*(e for s, e, d in segments)) + u16(0) + u16(*(s for s, e, d in segments)) + u16(*(d for s, e, d in segments)) + u16(*([0] * nseg))
cmap = u16(0, 1, 3, 1) + u32(12) + format4
strings = [(1, 'T033Synthetic'), (2, 'Regular'), (4, 'T033Synthetic'), (6, 'T033Synthetic')]
name_data = bytearray(); name_records = bytearray()
for name_id, value in strings:
    encoded = value.encode('utf-16-be')
    name_records.extend(u16(3, 1, 0x409, name_id, len(encoded), len(name_data)))
    name_data.extend(encoded)
name = u16(0, len(strings), 6 + len(strings) * 12) + name_records + name_data
# Version 0 OS/2, fsType=0 (fixture permits full embedding).
os2 = u16(0) + s16(600) + u16(400, 5, 0) + s16(*([0] * 11)) + bytes(10) + u32(1, 0, 0, 0) + b'T033' + u16(0x40, min(chars), max(chars)) + s16(800, -200, 0) + u16(800, 200)
post = u32(0x30000, 0) + s16(-100, 50) + u32(0, 0, 0, 0, 0)
tables = {'head': head, 'hhea': hhea, 'maxp': maxp, 'hmtx': (u16(600) + s16(0)) * nglyphs,
          'loca': u32(*locations), 'glyf': bytes(glyf), 'cmap': cmap, 'name': bytes(name), 'OS/2': os2, 'post': post}
def checksum(data):
    padded = data + bytes((-len(data)) % 4)
    return sum(struct.unpack('>' + 'I' * (len(padded) // 4), padded)) % (2 ** 32)
n = len(tables); power = 2 ** (n.bit_length() - 1)
header = u32(0x10000) + u16(n, power * 16, power.bit_length() - 1, n * 16 - power * 16)
records = bytearray(); payload = bytearray(); offset = 12 + n * 16; head_offset = None
for tag, data in sorted(tables.items()):
    if tag == 'head': head_offset = offset
    records.extend(tag.encode('ascii') + u32(checksum(data), offset, len(data)))
    payload.extend(data)
    while len(payload) % 4: payload.append(0)
    offset = 12 + n * 16 + len(payload)
font = bytearray(header + records + payload)
font[head_offset + 8:head_offset + 12] = u32((0xB1B0AFBA - checksum(bytes(font))) % (2 ** 32))
pathlib.Path(__file__).with_name('T033Synthetic.ttf').write_bytes(font)
