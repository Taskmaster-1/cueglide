"""Mix a repeatable hum and hiss into a local 16 kHz speech fixture."""
from array import array
from math import pi, sin
from pathlib import Path
import random
import wave

root = Path("target/voice-fixtures")
with wave.open(str(root / "clean.wav"), "rb") as recording:
    assert recording.getparams()[:3] == (1, 2, 16000)
    samples = array("h", recording.readframes(recording.getnframes()))

for name, speech in (("room", [0] * 48000), ("noisy", samples)):
    rng = random.Random(21)
    data = array("h")
    for i, sample in enumerate(speech):
        noise = 1200 * sin(2 * pi * 60 * i / 16000) + rng.gauss(0, 85)
        data.append(max(-32768, min(32767, round(sample + noise))))
    with wave.open(str(root / (name + ".wav")), "wb") as output:
        output.setparams((1, 2, 16000, len(data), "NONE", "not compressed"))
        output.writeframes(data.tobytes())
