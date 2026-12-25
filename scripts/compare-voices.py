"""Reads the voice test's recordings with Whisper and sets it beside Parakeet.
Usage: compare-voices.py WHISPER_FOLDER OUT.json ROWS.json [ROWS.json ...]
Nothing goes online."""
import json, os, re, sys, time
os.environ["HF_HUB_OFFLINE"] = "1"; os.environ["TRANSFORMERS_OFFLINE"] = "1"
from mlx_audio.stt.utils import load

NUMBERS = {"10": "ten", "8": "eight", "8:00": "eight"}
def words(text):
    text = text.lower().replace("’", "'").replace("i'm", "i am").replace("i'll", "i will").replace("what's", "what is")
    text = text.replace("one note", "onenote").replace("you tube", "youtube").replace("chat gpt", "chatgpt").replace("whats app", "whatsapp")
    return [NUMBERS.get(w, w) for w in re.findall(r"[a-z0-9:']+", text)]
def wrong(said, heard):
    a, b = words(said), words(heard); row = list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        last, row[0] = row[0], i
        for j, y in enumerate(b, 1):
            last, row[j] = row[j], min(row[j] + 1, row[j - 1] + 1, last + (x != y))
    return row[-1], len(a)

model = load(sys.argv[1])
rows = sorted((r for p in sys.argv[3:] for r in json.load(open(p))), key=lambda r: r["id"])
HINT = "Hey Tappy, open WhatsApp, ChatGPT, OneNote, Zoho Mail."
def read(path, **more):
    began = time.time(); text = model.generate(path, language="en", temperature=0.0, condition_on_previous_text=False, **more).text.strip()
    return text, time.time() - began
if rows: read(rows[0]["file"])  # The first run is slow.
total = {"parakeet": [0, 0, 0, 0.0], "whisper": [0, 0, 0, 0.0], "whisperHint": [0, 0, 0, 0.0]}
for r in rows:
    r["whisper"], r["whisperTook"] = read(r["file"]); r["whisperHint"], r["whisperHintTook"] = read(r["file"], initial_prompt=HINT)
    print(f"\n{r['id']:2} {r['kind']:5} {r['said']}")
    for name in total:
        bad, count = wrong(r["said"], r[name]); r[name + "Wrong"] = bad; t = total[name]
        t[0] += bad; t[1] += count; t[2] += bad == 0; t[3] += r[name + "Took"]
        if bad: print(f"     {name:11} {bad} wrong: {r[name]}")
    print(f"     tappy heard “{r['heard']}”, woke {r['woke']}, {r['wait']:.1f} s after the voice; would: {r['does'][:150]}")
print()
for name, (bad, count, right, took) in total.items():
    print(f"{name:11} {right} of {len(rows)} exactly right, {bad} of {count} words wrong, {took / max(1, len(rows)) * 1000:.0f} ms each")
json.dump(rows, open(sys.argv[2], "w"), indent=1)
