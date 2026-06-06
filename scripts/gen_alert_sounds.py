#!/usr/bin/env python3
"""Generate the bundled POS "new online order" alert tones.

Outputs 16-bit mono 44.1kHz WAV files into ../assets/sounds/. Each tone is
designed to loop cleanly (short fades at the edges + a trailing silence cadence)
so it can be played on repeat as the alarm, and to sound clearly distinct from
its neighbours in the settings picker.

`classic` (assets/sounds/new_order_alert.wav) is shipped as-is and NOT generated
here. Re-run after editing:  python3 scripts/gen_alert_sounds.py
"""
import math
import os
import struct
import wave

SR = 44100
OUT = os.path.normpath(os.path.join(os.path.dirname(__file__), '..', 'assets', 'sounds'))


def write_wav(name, samples):
    path = os.path.join(OUT, name)
    with wave.open(path, 'w') as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(SR)
        buf = bytearray()
        for s in samples:
            v = max(-1.0, min(1.0, s))
            buf += struct.pack('<h', int(v * 32767))
        w.writeframes(bytes(buf))
    print(f'  {name:18s} {len(samples) / SR:0.2f}s')


def silence(dur):
    return [0.0] * int(SR * dur)


def fade_edges(samples, ms=6):
    """Linear fade in/out so looped playback never clicks at the seam."""
    n = min(int(SR * ms / 1000), len(samples) // 2)
    for i in range(n):
        g = i / n
        samples[i] *= g
        samples[-1 - i] *= g
    return samples


def tone(freq, dur, amp=0.75, decay=0.0, partials=(1.0,), square=False):
    """One note. `partials` are relative amplitudes of harmonics 1..N;
    `decay` is an exponential amplitude decay (bell-like) in 1/sec."""
    n = int(SR * dur)
    norm = sum(abs(p) for p in partials) or 1.0
    out = []
    for i in range(n):
        t = i / SR
        v = 0.0
        for k, p in enumerate(partials, start=1):
            v += p * math.sin(2 * math.pi * freq * k * t)
        v /= norm
        if square:
            v = 1.0 if v >= 0 else -1.0
        env = math.exp(-decay * t) if decay else 1.0
        out.append(v * amp * env)
    return fade_edges(out)


def seq(notes, gap=0.0, **kw):
    out = []
    for f, d in notes:
        out += tone(f, d, **kw)
        if gap:
            out += silence(gap)
    return out


# Note frequencies (Hz)
C5, D5, E5, G5, A5, B5 = 523.25, 587.33, 659.25, 783.99, 880.00, 987.77
Gs5, C6, E6, G6 = 830.61, 1046.50, 1318.51, 1567.98


def main():
    os.makedirs(OUT, exist_ok=True)
    print(f'Writing alert tones to {OUT}')

    # Warm ascending 3-note chime.
    write_wav('chime.wav',
              seq([(E5, 0.16), (Gs5, 0.16), (B5, 0.20)], gap=0.01,
                  amp=0.75, decay=5.0, partials=(1.0, 0.5, 0.25))
              + silence(0.7))

    # Resonant bell with inharmonic partials and a long decay.
    write_wav('bell.wav',
              tone(A5, 1.4, amp=0.8, decay=3.2,
                   partials=(1.0, 0.6, 0.4, 0.25, 0.15))
              + silence(0.5))

    # Two-note doorbell (high then low).
    write_wav('ding_dong.wav',
              tone(E5, 0.45, amp=0.8, decay=4.0, partials=(1.0, 0.4, 0.2))
              + tone(C5, 0.75, amp=0.8, decay=3.2, partials=(1.0, 0.4, 0.2))
              + silence(0.6))

    # Urgent two-tone siren — loops as a continuous alarm.
    alarm = []
    for _ in range(4):
        alarm += tone(C6, 0.18, amp=0.7, square=True)
        alarm += tone(G5, 0.18, amp=0.7, square=True)
    write_wav('alarm.wav', alarm + silence(0.06))

    # Three crisp beeps.
    beeps = []
    for _ in range(3):
        beeps += tone(C6, 0.11, amp=0.75)
        beeps += silence(0.09)
    write_wav('beeps.wav', beeps + silence(0.7))

    # Retro ascending arpeggio.
    write_wav('arcade.wav',
              seq([(C5, 0.08), (E5, 0.08), (G5, 0.08), (C6, 0.10)],
                  amp=0.65, square=True)
              + silence(0.6))

    print('Done.')


if __name__ == '__main__':
    main()
