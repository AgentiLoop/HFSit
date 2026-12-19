#!/bin/zsh
# Regenerates the HFS test fixtures with hfsutils (brew install hfsutils).
# Produces raw.img (fragmented file using the extents overflow tree, resource fork, nested folders,
# Mac Roman and "/" names), dc42.img (DiskCopy 4.2 wrapper) and cd.iso (Apple partition map, 2048-byte blocks).
set -euo pipefail
cd "${0:A:h}/../Tests/HFSCoreTests/Fixtures"
work=$(mktemp -d)
trap 'humount >/dev/null 2>&1 || true; rm -rf $work' EXIT

dd if=/dev/zero of=raw.img bs=1k count=1600 2>/dev/null
hformat -l "Test Disk" raw.img >/dev/null
hmount raw.img >/dev/null

print -n "Hello, HFS!\r" > $work/hello.txt
hcopy -t $work/hello.txt ":Read Me"
hattrib -t TEXT -c ttxt ":Read Me"

hmkdir ":System Folder"
hmkdir ":System Folder:Extensions"
print -n "deep" > $work/deep
hcopy -r $work/deep ":System Folder:Extensions:Deep File"

# MacBinary II file with a resource fork: data "DATAFORK", resource fork = 300 bytes of pattern.
python3 - "$work/rsrc.bin" <<'EOF'
import struct, sys
name = b"Resourceful"
data = b"DATAFORK"
rsrc = bytes((i * 7) & 0xFF for i in range(300))
h = bytearray(128)
h[1] = len(name); h[2:2+len(name)] = name
h[65:69] = b"APPL"; h[69:73] = b"RSED"
struct.pack_into(">I", h, 83, len(data)); struct.pack_into(">I", h, 87, len(rsrc))
h[122] = 129; h[123] = 129
crc = 0
for b in h[:124]:
    crc ^= b << 8
    for _ in range(8):
        crc = ((crc << 1) ^ 0x1021) & 0xFFFF if crc & 0x8000 else (crc << 1) & 0xFFFF
struct.pack_into(">H", h, 124, crc)
pad = lambda b: b + bytes(-len(b) % 128)
open(sys.argv[1], "wb").write(bytes(h) + pad(data) + pad(rsrc))
EOF
hcopy -m $work/rsrc.bin ":Resourceful"

# Names that need Mac Roman and the "/" -> ":" mapping.
print -n "cafe" > $work/c
hcopy -r $work/c ":x"
hrename ":x" ":Caf"$'\x8e'" "$'\xc4\xaa'   # "Café ƒ™" in Mac Roman
hcopy -r $work/c ":y"
hrename ":y" ":A/B"

# Fragment the free space, then write a big file so it needs more than 3 extents (overflow tree).
python3 -c "import sys; sys.stdout.buffer.write(bytes(range(256))*4*8)" > $work/small   # 8 KiB
hmkdir ":Filler"
for i in {1..160}; do hcopy -r $work/small ":Filler:frag$i" 2>/dev/null || break; done
for i in {1..160..2}; do hdel ":Filler:frag$i" 2>/dev/null || true; done
python3 -c "import sys; sys.stdout.buffer.write(bytes((i*31+i//256)&0xFF for i in range(300000)))" > $work/big
hcopy -r $work/big ":Big File"
humount >/dev/null

# DiskCopy 4.2: 84-byte header + data (checksums are not verified by the reader).
python3 - <<'EOF'
import struct
data = open("raw.img", "rb").read()
h = bytearray(84)
name = b"Test Disk"; h[0] = len(name); h[1:1+len(name)] = name
struct.pack_into(">II", h, 64, len(data), 0)
h[80] = 3; h[81] = 0x22; struct.pack_into(">H", h, 82, 0x0100)
open("dc42.img", "wb").write(bytes(h) + data)
EOF

# CD-style image: DDM with 2048-byte blocks, map entries 2048 bytes apart, HFS partition starting at block 16.
python3 - <<'EOF'
import struct
hfs = open("raw.img", "rb").read()
B = 2048
start = 16
img = bytearray(start * B) + hfs + bytes(-len(hfs) % B)
total = len(img) // B
img[0:2] = b"ER"; struct.pack_into(">HI", img, 2, B, total)
def entry(i, name, typ, s, n):
    o = B * i
    struct.pack_into(">2sHIII", img, o, b"PM", 0, 2, s, n)
    img[o+16:o+16+len(name)] = name; img[o+48:o+48+len(typ)] = typ
entry(1, b"Apple", b"Apple_partition_map", 1, 2)
entry(2, b"MacOS", b"Apple_HFS", start, (len(hfs) + B - 1) // B)
open("cd.iso", "wb").write(img)
EOF
ls -l raw.img dc42.img cd.iso
