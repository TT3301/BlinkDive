#!/usr/bin/env python3
"""Build a two-command rotation fixture: speech, a silence gap, then a second
command — the continuous-listening scenario. Usage:
make-rotation-fixture.py cmd1.wav cmd2.wav out.wav [gap_seconds]
Input wavs must be 16kHz mono 16-bit."""
import struct, sys

def read_samples(path):
    data = open(path, "rb").read()
    idx = data.find(b"data")
    size = struct.unpack("<I", data[idx+4:idx+8])[0]
    return list(struct.unpack(f"<{size//2}h", data[idx+8:idx+8+size]))

def write_wav(samples, path):
    payload = struct.pack(f"<{len(samples)}h", *[max(-32768, min(32767, int(x))) for x in samples])
    with open(path, "wb") as f:
        f.write(b"RIFF" + struct.pack("<I", 36 + len(payload)) + b"WAVE")
        f.write(b"fmt " + struct.pack("<IHHIIHH", 16, 1, 1, 16000, 32000, 2, 16))
        f.write(b"data" + struct.pack("<I", len(payload)) + payload)

a = read_samples(sys.argv[1])
b = read_samples(sys.argv[2])
gap = float(sys.argv[4]) if len(sys.argv) > 4 else 1.9
out = a + [0] * int(16000 * gap) + b + [0] * 16000 * 2
write_wav(out, sys.argv[3])
print(f"wrote {sys.argv[3]}: {len(out)/16000:.2f}s, gap {gap}s")
