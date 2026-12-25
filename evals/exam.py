"""Puts local models through the same exam, one after another.

    engine/bin/python evals/exam.py MODEL_FOLDER... [-v] [--pictures WIDTH] [--final]

--pictures runs only the picture tests, with screenshots of that width.
--final runs only the last-check decisions.

It covers decisions the instructions were tuned on, new decisions, pressing
the right place in a picture, reading a picture, speed and memory. It starts
its own server for each model and stops it afterwards.
"""
import base64, json, os, re, socket, subprocess, sys, time, urllib.request
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from cases_new import NEW
from cases_final import FINAL
from cases_tuned import ABOUT, DESK, FORM, T
import pages

root = Path(__file__).resolve().parents[1]
system = (root / "Resources/operator.md").read_text()
actions = json.loads((root / "Resources/actions.json").read_text())
verbose = "-v" in sys.argv
WIDTH = int(sys.argv[sys.argv.index("--pictures") + 1]) if "--pictures" in sys.argv else None
LAST = "--final" in sys.argv
LIMITS = {"body": 2500, "text": 2500, "prompt": 1500, "say": 1200, "query": 120}


def schema(only=None):
    def kind(arg, k):
        if k == "fields":
            return {"type": "array", "minItems": 1, "maxItems": 30, "items": {"type": "object", "properties": {"id": {"type": "integer"}, "text": {"type": "string", "maxLength": 300}}, "required": ["id", "text"], "additionalProperties": False}}
        if isinstance(k, list):
            return {"type": "string", "enum": k}
        return {"type": "string", "maxLength": LIMITS.get(arg, 200)} if k == "string" else {"type": k}
    out = []
    for name, args in actions:
        if name == "click_at" and only is None or only and name not in only:
            continue
        props = {"action": {"const": name}, **{a: kind(a, k) for a, k in args}}
        out.append({"type": "object", "properties": props, "required": list(props), "additionalProperties": False})
    return {"anyOf": out}


def in_app(a, request, screen):
    """What the app makes of an action: the action as it would run, and a note
    when it's a harmless detour that the app follows with another step. Mirrors
    Operator.swift."""
    controls = {int(i): (role, label, value or "") for i, role, label, value in re.findall(r'^\[(\d+)\] ([a-z ]+?) "([^"]*)"(?: = "?([^"\n]*)"?)?', screen, re.M)}
    plain = lambda s: " ".join(re.findall(r"\w+", s.lower()))
    editable = lambda i: i in controls and controls[i][0] in ("text field", "text area", "combo box")
    if a["action"] == "ask_ai" and not re.search(r"\b(chat ?gpt|gpt|open ?ai|claude|gemini|perplexity|chat ?bot|a\.?i\.?|assistant)\b", request, re.I):
        return a, "failed, the user didn’t name a chatbot. Answer it yourself with done"
    if a["action"] == "click" and editable(a["id"]):
        return a, f"clicked “{controls[a['id']][1]}”. Check SCREEN for what changed."
    if a["action"] == "type" and editable(a["id"]) and controls[a["id"]][2] == a["text"].strip() and not a["submit"]:
        return a, "the field now holds the text."
    if a["action"] == "fill":
        keep, source = [], plain(ABOUT + " " + request + " " + screen)
        for f in a["fields"]:
            role, label, value = controls.get(f["id"], ("", "", ""))
            text = f["text"].strip()
            if not text or value == text or re.search("address and search|address bar|smart search", label, re.I) or re.search("password|card number|passcode", label, re.I):
                continue
            if role in ("pop up button", "checkbox", "switch", "radio button"):
                basis = plain(text if role == "pop up button" else label)
                if not basis or basis not in plain(ABOUT + " " + request if role == "pop up button" else request):
                    continue
            elif not editable(f["id"]):
                continue
            words = [w for w in plain(text).split() if re.search("[a-z]", w)]
            digits = re.sub(r"\D", "", text)
            if role != "text area" and (len(digits) > 2 and digits not in re.sub(r"\D", "", source) or words and sum(w in source.split() for w in words) / len(words) < 0.5):
                continue
            keep.append(f)
        if not keep:
            return {"action": "done", "say": "The form is filled in as far as I can. Check it, then submit it when you’re ready."}, None
        return {**a, "fields": keep}, None
    return a, None


class Model:
    def __init__(self, folder):
        self.folder = str(Path(folder).resolve())
        self.name = Path(folder).name
        with socket.socket() as s:
            s.bind(("127.0.0.1", 0)); self.port = s.getsockname()[1]
        env = {**os.environ, "APC_ENABLED": "1", "APC_DISK_ENABLED": "0", "HF_HUB_OFFLINE": "1"}
        self.log = open(f"/tmp/tappy-exam-{self.port}.log", "w+")
        self.process = subprocess.Popen([sys.executable, str(root / "Resources/serve.py"), "--host", "127.0.0.1", "--port", str(self.port), "--model", self.folder, "--api-key", "exam", "--log-level", "WARNING"],
                                        stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=self.log, env=env)
        began = time.time()
        while time.time() - began < 60:
            try:
                if self.call("/health")["model_ready"]:
                    break
            except Exception:
                pass
            if self.process.poll() is not None:
                break
            time.sleep(0.3)
        else:
            raise RuntimeError("didn’t start")
        self.load = time.time() - began

    def call(self, route, body=None, timeout=60):
        request = urllib.request.Request(f"http://127.0.0.1:{self.port}{route}", json.dumps(body).encode() if body else None, {"Content-Type": "application/json", "Authorization": "Bearer exam"})
        return json.load(urllib.request.urlopen(request, timeout=timeout))

    def ask(self, request, screen, done="", image=None, only=None, limit=700):
        user = f"ABOUT THE USER\n{ABOUT}\n\nSCREEN\n{screen}\n\nREQUEST\n{request}\n\nDONE SO FAR\n{done or 'Nothing yet.'}\n\nChoose the next action for this request."
        content = user if image is None else [{"type": "image_url", "image_url": {"url": image}}, {"type": "text", "text": user}]
        body = {"model": self.folder, "messages": [{"role": "system", "content": system}, {"role": "user", "content": content}], "temperature": 0, "max_tokens": limit, "enable_thinking": False, "stream": False,
                "response_format": {"type": "json_schema", "json_schema": {"name": "action", "schema": schema(only)}}}
        began = time.time()
        reply = self.call("/v1/chat/completions", body)
        return json.loads(reply["choices"][0]["message"]["content"]), time.time() - began

    def close(self):
        self.process.stdin.close()
        try:
            self.process.wait(8)
        except subprocess.TimeoutExpired:
            self.process.kill()
        self.log.close(); os.unlink(self.log.name)


def examine(folder, screens):
    model = Model(folder)
    wrong = []

    def decision(case):
        request, screen, done, want, check = case
        try:
            lines = [done] if done else []
            for step in range(1, 4):
                a, _ = model.ask(request, screen, "\n".join(lines))
                a, detour = in_app(a, request, screen)
                if not detour or a["action"] in ((want,) if isinstance(want, str) else want) and check(a):
                    break
                lines.append(f"{len(lines) + 1}. {a['action']}. Result: {detour}")
            ok = a["action"] in ((want,) if isinstance(want, str) else want) and bool(check(a))
        except Exception as e:
            a, ok = repr(e)[:150], False
        if not ok:
            wrong.append(f"  decide  {request[:48]} → {json.dumps(a, ensure_ascii=False)[:230]}")
        return ok

    looked = "1. look. Result: the picture of the window is attached. Use click_at for things without an id."

    def point(case):
        page, request, target = case
        image, boxes = screens[page]
        try:
            a, _ = model.ask(request, "App: Browser\nWindow: Page", looked, image, only=["click_at"], limit=60)
            x0, y0, x1, y1 = boxes[target]
            ok = x0 - 3 <= a["x"] <= x1 + 3 and y0 - 3 <= a["y"] <= y1 + 3
            a = f"{a['x']},{a['y']} wanted {[round(v) for v in boxes[target]]}"
        except Exception as e:
            a, ok = repr(e)[:120], False
        if not ok:
            wrong.append(f"  point   {request} → {a}")
        return ok

    def read(case):
        page, request, want = case
        try:
            a, _ = model.ask(request, "App: Browser\nWindow: Page", looked, screens[page][0], only=["done"], limit=200)
            ok = re.search(want, a["say"], re.I | re.S) is not None
        except Exception as e:
            a, ok = repr(e)[:120], False
        if not ok:
            wrong.append(f"  read    {request} → {str(a)[:160]}")
        return ok

    try:
        model.ask("hello", DESK)
        # Speed first, on a quiet server, one request at a time.
        quick = sorted(model.ask(r, s, d)[1] for r, s, d, *_ in [T[0], T[2], T[16], NEW[2], NEW[17], NEW[25]])
        form = model.ask("fill this form for me", FORM)[1]
        look = model.ask("press the send button", "App: Browser\nWindow: Page", looked, screens["chat"][0], only=["click_at"], limit=60)[1]
        with ThreadPoolExecutor(4) as pool:
            if LAST:
                print("SCORE", json.dumps({"model": model.name, "final": f"{sum(pool.map(decision, FINAL))}/{len(FINAL)}"}), *wrong, sep="\n", flush=True)
                return
            tuned, new = [sum(pool.map(decision, c)) for c in (T, NEW)] if WIDTH is None else (0, 0)
        with ThreadPoolExecutor(2) as pool:
            pointed, read_ = sum(pool.map(point, pages.POINT)), sum(pool.map(read, pages.READ))
        memory = int(subprocess.run(["ps", "-o", "rss=", "-p", str(model.process.pid)], capture_output=True, text=True).stdout or 0) / 1e6
    finally:
        model.close()
    score = {"model": model.name, "picture_width": WIDTH or 1280, "tuned": f"{tuned}/{len(T)}", "new": f"{new}/{len(NEW)}", "point": f"{pointed}/{len(pages.POINT)}", "read": f"{read_}/{len(pages.READ)}",
             "step_s": round((quick[2] + quick[3]) / 2, 2), "form_s": round(form, 2), "look_s": round(look, 2), "load_s": round(model.load, 1), "memory_gb": round(memory, 1)}
    if WIDTH:
        del score["tuned"], score["new"]
    print("SCORE", json.dumps(score), flush=True)
    if verbose:
        print("\n".join(wrong), flush=True)


if __name__ == "__main__":
    drawn = {k: ("data:image/jpeg;base64," + base64.b64encode(p.read_bytes()).decode(), b) for k, (p, b) in pages.draw(WIDTH or 1280).items()}
    for folder in [a for a in sys.argv[1:] if a not in ("-v", "--final", "--pictures", str(WIDTH))]:
        try:
            examine(folder, drawn)
        except Exception as e:
            print("SCORE", json.dumps({"model": Path(folder).name, "error": repr(e)[:300]}), flush=True)
