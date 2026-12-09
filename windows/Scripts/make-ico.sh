#!/bin/bash
# Builds SideLyrics/AppIcon.ico from the Mac app icon (Resources/AppIcon.icns, drawn by
# Scripts/make-icon.swift). Runs on macOS: needs sips and python3.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
sips -s format png ../Resources/AppIcon.icns --out "$tmp/full.png" >/dev/null
for size in 16 20 24 32 40 48 64 256; do
  sips -z $size $size "$tmp/full.png" --out "$tmp/$size.png" >/dev/null
done
python3 - "$tmp" SideLyrics/AppIcon.ico <<'PY'
import struct, sys, os
tmp, out = sys.argv[1], sys.argv[2]
sizes = [16, 20, 24, 32, 40, 48, 64, 256]
blobs = [open(os.path.join(tmp, f"{s}.png"), "rb").read() for s in sizes]
header = struct.pack("<HHH", 0, 1, len(sizes))
offset = 6 + 16 * len(sizes)
entries = b""
for s, b in zip(sizes, blobs):
    entries += struct.pack("<BBBBHHII", s % 256, s % 256, 0, 0, 1, 32, len(b), offset)
    offset += len(b)
open(out, "wb").write(header + entries + b"".join(blobs))
PY
rm -rf "$tmp"
echo "Wrote SideLyrics/AppIcon.ico"
