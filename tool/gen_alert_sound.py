#!/usr/bin/env python3
"""Generate the KDS "new order" alert tone.

Produces a loud, attention-grabbing two-tone klaxon (alternating high/low
beeps) as a 16-bit mono WAV. The KDS plays this on loop until acknowledged,
so the clip is kept short (~1.6s = four beeps) and loops seamlessly.

Run from foodbase-mobile/:  python3 tool/gen_alert_sound.py
Output: assets/sounds/new_order_alert.wav
"""
import math
import os
import struct
import wave

SAMPLE_RATE = 44100
BEEP = 0.18          # seconds of tone per beep
GAP = 0.04           # seconds of silence between beeps
TONES = [988, 740, 988, 740]  # B5 / F#5 alternating — siren-like
AMP = 0.92           # near full-scale for maximum loudness


def beep(freq):
    n = int(SAMPLE_RATE * BEEP)
    out = []
    for i in range(n):
        t = i / SAMPLE_RATE
        # Square-ish wave (fundamental + odd harmonics) = harsher, louder.
        s = (
            math.sin(2 * math.pi * freq * t)
            + 0.5 * math.sin(2 * math.pi * 3 * freq * t)
            + 0.25 * math.sin(2 * math.pi * 5 * freq * t)
        ) / 1.75
        # 5ms fade in/out to avoid clicks at loop/segment boundaries.
        fade = int(SAMPLE_RATE * 0.005)
        if i < fade:
            s *= i / fade
        elif i > n - fade:
            s *= (n - i) / fade
        out.append(s * AMP)
    return out


def silence(seconds):
    return [0.0] * int(SAMPLE_RATE * seconds)


def main():
    samples = []
    for f in TONES:
        samples += beep(f)
        samples += silence(GAP)

    here = os.path.dirname(os.path.abspath(__file__))
    path = os.path.join(here, "..", "assets", "sounds", "new_order_alert.wav")
    path = os.path.normpath(path)
    with wave.open(path, "w") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(SAMPLE_RATE)
        frames = b"".join(
            struct.pack("<h", max(-32767, min(32767, int(s * 32767))))
            for s in samples
        )
        w.writeframes(frames)
    print(f"wrote {path} ({len(samples) / SAMPLE_RATE:.2f}s)")


if __name__ == "__main__":
    main()
