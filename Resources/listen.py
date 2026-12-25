"""Reads short recordings with Whisper for Tappy, and exits when Tappy does.

Each request on stdin is a line of JSON, {"samples": n, "hint": "..."}, then n
32-bit floats at 16 kHz. Each reply on stdout is a line of JSON. Nothing goes
online and no sound is written to disk.
"""
import json
import os
import sys

os.environ["HF_HUB_OFFLINE"] = os.environ["TRANSFORMERS_OFFLINE"] = "1"
# Libraries may print, so replies get a channel of their own.
replies = os.fdopen(os.dup(1), "w")
os.dup2(2, 1)


def reply(**what):
    replies.write(json.dumps(what) + "\n")
    replies.flush()


if __name__ == "__main__":
    import numpy as np
    from mlx_audio.stt.utils import load

    model = load(sys.argv[1])

    def read(sound, hint):
        return model.generate(sound, language="en", temperature=0.0, condition_on_previous_text=False, initial_prompt=hint or None).text.strip()

    read(np.zeros(16000, dtype=np.float32), "Tappy.")  # The first run is slow.
    reply(ready=True)
    while line := sys.stdin.buffer.readline():
        ask = json.loads(line)
        size = ask["samples"] * 4
        data = sys.stdin.buffer.read(size)
        if len(data) < size:
            break
        try:
            reply(text=read(np.frombuffer(data, dtype=np.float32), ask.get("hint")))
        except Exception as error:
            reply(error=type(error).__name__)
