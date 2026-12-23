# Write a small BDF font for run.sh: ASCII, the cursor, a glyph with only 4
# rows and two wide characters, rendered from GNU Unifont.
from PIL import Image, ImageDraw, ImageFont
font = ImageFont.truetype('/usr/share/fonts/opentype/unifont/unifont.otf', 16)
codes = list(range(32, 127)) + [0xb7, 0x2581, 0x4f60, 0x597d]
print(f"""STARTFONT 2.1
FONT -test-fixed-medium-r-normal--16-160-75-75-c-80-iso10646-1
SIZE 16 75 75
FONTBOUNDINGBOX 8 16 0 -2
STARTPROPERTIES 1
DEFAULT_CHAR 32
ENDPROPERTIES
CHARS {len(codes)}""")
for c in codes:
    w = 16 if c >= 0x3000 else 8
    img = Image.new('1', (w, 16), 0)
    ImageDraw.Draw(img).text((0, 14), chr(c), font=font, fill=1, anchor='ls')
    h = 4 if c == 0xb7 else 16
    print(f"STARTCHAR U+{c:04X}\nENCODING {c}\nSWIDTH 500 0\nDWIDTH {w} 0\nBBX {w} {h} 0 -2\nBITMAP")
    for y in range(h):
        v = sum(0x8000 >> x for x in range(w) if img.getpixel((x, y)))
        print(f"{v:04X}" if w == 16 else f"{v >> 8:02X}")
    print("ENDCHAR")
print("ENDFONT")
