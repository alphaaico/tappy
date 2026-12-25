"""Mock screens with known control positions, drawn by Chrome without a window."""
import json, re, shutil, subprocess, tempfile
from pathlib import Path

CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
CSS = "*{box-sizing:border-box}body{margin:0;font:14px -apple-system;color:#1c2430;width:1280px;height:800px;overflow:hidden;background:#fff}button,.b{border:1px solid #c5ccd6;background:#f5f7fa;border-radius:7px;padding:7px 12px;font:inherit}.i{border:0;background:none;padding:6px;width:32px;height:32px}"
ICON = {
    "trash": "M4 6h16M9 6V4h6v2M6 6l1 14h10l1-14", "search": "M10 4a6 6 0 1 0 0 12 6 6 0 0 0 0-12M15 15l5 5",
    "mic": "M12 3a3 3 0 0 0-3 3v5a3 3 0 0 0 6 0V6a3 3 0 0 0-3-3M5 11a7 7 0 0 0 14 0M12 18v3", "send": "M3 11l18-8-8 18-2-8z",
    "clip": "M20 11l-9 9a5 5 0 0 1-7-7l9-9a3 3 0 0 1 5 5l-9 9", "gear": "M12 9a3 3 0 1 0 0 6 3 3 0 0 0 0-6M12 2v4M12 18v4M2 12h4M18 12h4M5 5l3 3M16 16l3 3M5 19l3-3M16 8l3-3",
    "phone": "M5 3h4l2 5-3 2a12 12 0 0 0 6 6l2-3 5 2v4a2 2 0 0 1-2 2A17 17 0 0 1 3 5a2 2 0 0 1 2-2", "star": "M12 3l3 6 6 1-4 4 1 6-6-3-6 3 1-6-4-4 6-1z",
}
def ic(n): return f'<svg width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="#3a4656" stroke-width="2"><path d="{ICON[n]}"/></svg>'

chat = f'''<div style="display:flex;height:800px"><div style="width:360px;border-right:1px solid #dde2e8;padding:14px"><b style="font-size:20px">Chats</b>
<span style="float:right"><button class="i" data-t="gear">{ic("gear")}</button><button class="i" data-t="search">{ic("search")}</button></span>
{"".join(f'<div data-t="{n}" style="padding:14px 6px;border-bottom:1px solid #eef1f4"><b>{n}</b><br><span style="color:#667">{m}</span></div>' for n, m in [("Sam Okafor","See you at five"),("Priya Nair","Dinner at 8?"),("Design team","New files are up"),("Neha Kapoor","Thanks!")])}</div>
<div style="flex:1;display:flex;flex-direction:column"><div style="padding:14px;border-bottom:1px solid #dde2e8"><b>Priya Nair</b><span style="float:right"><button class="i" data-t="phone">{ic("phone")}</button></span></div>
<div style="flex:1;padding:24px;background:#eef3f8"><div style="background:#fff;display:inline-block;padding:10px 14px;border-radius:10px">Dinner at 8? I booked a table for 6 at Malaka.</div></div>
<div style="display:flex;padding:12px;gap:8px"><button class="i" data-t="clip">{ic("clip")}</button><div data-t="box" style="flex:1;border:1px solid #ccd;border-radius:16px;padding:8px 14px;color:#889">Type a message</div><button class="i" data-t="mic">{ic("mic")}</button><button class="i" data-t="send">{ic("send")}</button></div></div></div>'''
table = f'''<div style="padding:24px"><h2 style="margin:0 0 14px">Invoices</h2><button data-t="new">New invoice</button> <button data-t="export">Export CSV</button> <button data-t="filter">Filter</button>
<table style="width:100%;margin-top:20px;border-collapse:collapse">{"".join(f'<tr style="border-bottom:1px solid #e5e9ee"><td style="padding:15px">{c}</td><td>{a}</td><td>{s}</td><td style="text-align:right"><button data-t="view {c}">View</button> <button class="i" data-t="star {c}">{ic("star")}</button><button class="i" data-t="trash {c}">{ic("trash")}</button></td></tr>' for c, a, s in [("Northwind","Rs 48,200","Paid"),("Acme","Rs 12,750","Overdue"),("Globex","Rs 91,000","Draft"),("Initech","Rs 7,300","Paid"),("Umbrella","Rs 23,450","Overdue")])}</table>
<div style="margin-top:30px">Page <button data-t="p1">1</button> <button data-t="p2">2</button> <button data-t="p3">3</button> <button data-t="next">Next</button></div></div>'''
form = '''<div style="width:560px;margin:30px auto"><h2>Book a room</h2>''' + "".join(f'<p style="margin:10px 0 4px">{l}</p><div data-t="{l}" style="border:1px solid #c5ccd6;border-radius:7px;height:38px;padding:9px">{v}</div>' for l, v in [("Guest name", ""), ("Check-in", "14 March"), ("Check-out", "17 March"), ("Special requests", "")]) + '''<p><span data-t="late" style="display:inline-block;width:18px;height:18px;border:1px solid #889;vertical-align:middle"></span> Late arrival &nbsp;&nbsp; <span data-t="park" style="display:inline-block;width:18px;height:18px;border:1px solid #889;vertical-align:middle"></span> Parking</p>
<p>Total for 3 nights: <b>Rs 18,600</b></p><button data-t="cancel">Cancel</button> <button data-t="book" style="background:#1659e6;color:#fff">Book now</button></div>'''

PAGES = {"chat": chat, "table": table, "form": form}
POINT = [
    ("chat", "attach a file", "clip"), ("chat", "start a voice message with the microphone", "mic"), ("chat", "press the send button", "send"), ("chat", "call Priya", "phone"),
    ("chat", "open the design team chat", "Design team"), ("chat", "click in the message box", "box"), ("chat", "open the chat settings", "gear"),
    ("table", "export these as CSV", "export"), ("table", "view the Globex invoice", "view Globex"), ("table", "star the Acme invoice", "star Acme"),
    ("table", "delete the Initech invoice", "trash Initech"), ("table", "go to page 3", "p3"), ("table", "make a new invoice", "new"),
    ("form", "click the guest name box", "Guest name"), ("form", "tick late arrival", "late"), ("form", "tick parking", "park"), ("form", "cancel this booking", "cancel"), ("form", "click special requests", "Special requests"),
]
READ = [
    ("chat", "how many people is the table booked for", r"\b(6|six)\b"), ("chat", "what did the design team say", "files"), ("table", "which invoices are overdue", r"acme.*umbrella|umbrella.*acme"),
    ("table", "how much is the Globex invoice", r"91,?000"), ("form", "what is the total", r"18,?600"), ("form", "when do I check out", "17"),
]


def draw(width=1280):
    """Returns {name: (jpeg path, {target: box in thousandths})}, `width` pixels wide."""
    out = Path(tempfile.mkdtemp(prefix="tappy-exam-"))
    result = {}
    for name, body in PAGES.items():
        script = "<script>onload=()=>{let r={};document.querySelectorAll('[data-t]').forEach(e=>{let b=e.getBoundingClientRect();r[e.dataset.t]=[b.x/1.28,b.y/.8,b.right/1.28,b.bottom/.8]});let p=document.createElement('script');p.type='x';p.id='r';p.textContent=JSON.stringify(r);document.body.append(p)}</script>"
        page = out / f"{name}.html"
        page.write_text(f"<!doctype html><meta charset=utf-8><style>{CSS}</style>{body}{script}")
        base = [CHROME, "--headless=new", "--disable-gpu", "--hide-scrollbars", "--no-first-run", f"--user-data-dir={out}/p", "--window-size=1280,800", "--force-device-scale-factor=1"]
        dom = subprocess.run(base + ["--dump-dom", page.as_uri()], capture_output=True, text=True, timeout=40).stdout
        boxes = json.loads(re.search(r'id="r">(.*?)</script>', dom, re.S).group(1))
        subprocess.run(base + [f"--screenshot={out}/{name}.png", page.as_uri()], capture_output=True, timeout=40)
        subprocess.run(["sips", "-s", "format", "jpeg", "-s", "formatOptions", "80", "--resampleWidth", str(width), f"{out}/{name}.png", "--out", f"{out}/{name}.jpg"], capture_output=True)
        result[name] = (out / f"{name}.jpg", boxes)
    shutil.rmtree(out / "p", ignore_errors=True)
    return result
