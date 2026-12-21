#!/usr/bin/env python3
"""Build a realistic noise test fixture: a constant noise bed running
throughout the whole file with speech mixed on top. Concatenating speech
and noise naively creates a digital-silence gap between them that resets
the noise floor tracker, which real continuous noise (fans, AC) never does.
Usage: make-noise-fixture.py speech.wav out.wav [noise_ratio] [tail_seconds]
"""
import struct, random, sys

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

speech = read_samples(sys.argv[1])
ratio = float(sys.argv[3]) if len(sys.argv) > 3 else 4.5
tail = float(sys.argv[4]) if len(sys.argv) > 4 else 8.0
peak = max(abs(x) for x in speech)
random.seed(7)
noise_amp = int(peak / ratio)
total = len(speech) + int(16000 * tail)
out = []
for i in range(total):
    n = random.randint(-noise_amp, noise_amp)
    s = speech[i] if i < len(speech) else 0
    out.append(s + n)
write_wav(out, sys.argv[2])
print(f"wrote {sys.argv[2]}: {total/16000:.2f}s, noise at 1/{ratio} of speech peak")
