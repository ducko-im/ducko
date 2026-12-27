#!/usr/bin/python3
"""Prints how loud a recording is and which beep it holds: tone.py FILE.wav [HZ ...]"""
import math, struct, sys, wave

path, wanted = sys.argv[1], [float(f) for f in sys.argv[2:]] or [440.0, 1000.0]
with wave.open(path) as w:
    rate, frames = w.getframerate(), w.readframes(1 << 30)
samples = struct.unpack("<%dh" % (len(frames) // 2), frames[: len(frames) // 2 * 2])
rms = math.sqrt(sum(s * s for s in samples) / max(1, len(samples)))
print(f"{path}: {len(samples) / rate:.1f} s, rms {rms:.0f}")


def power(block, hz):
    k = 2 * math.cos(2 * math.pi * hz / rate)
    a = b = 0.0
    for s in block:
        a, b = s + k * a - b, a
    return (a * a + b * b - k * a * b) * 2 / len(block)


size = rate // 10
blocks = [samples[i:i + size] for i in range(0, len(samples) - size, size)]
for hz in wanted:
    hits = sum(1 for b in blocks if (e := sum(s * s for s in b)) > len(b) * 900 and power(b, hz) > 0.5 * e)
    print(f"  {hz:g} Hz dominates {hits} of {len(blocks)} tenths of a second")
