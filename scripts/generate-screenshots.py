#!/usr/bin/env python3
# generate-screenshots.py | Render synthetic public screenshots into docs/screenshots/ | v1 | 2026-12-01
import subprocess
import sys
import tempfile
import time
from datetime import datetime
from pathlib import Path

START_TS = time.time()
print(f"started {datetime.now().strftime('%H:%M:%S')}")

ROOT = Path(__file__).resolve().parent.parent
RENDERER = ROOT / "scripts" / "render-html.swift"
OUT_DIR = ROOT / "docs" / "screenshots"

ACTIVITY_HTML = """<!doctype html><html><head><meta charset="utf-8"><style>
body{margin:0;padding:16px;background:#eceef2;font-family:-apple-system,BlinkMacSystemFont,"SF Pro Text",sans-serif;color:#111827}
.win{border:1px solid rgba(15,23,42,.14);border-radius:14px;overflow:hidden;display:grid;grid-template-columns:260px 1fr;background:#fff;box-shadow:0 12px 32px rgba(15,23,42,.1)}
.side{background:#f4f5f7;border-right:1px solid rgba(15,23,42,.08);padding:14px;display:flex;flex-direction:column;gap:12px}
.dots{display:flex;gap:7px}.dot{width:11px;height:11px;border-radius:50%}.r{background:#ff5f57}.y{background:#febc2e}.g{background:#28c840}
.brand{display:flex;justify-content:space-between;align-items:center}.brand b{font-size:18px}
.pill{background:rgba(22,163,74,.14);color:#15803d;padding:3px 9px;border-radius:999px;font-size:11px;font-weight:700}
.card{background:#fff;border:1px solid rgba(15,23,42,.08);border-radius:12px;padding:12px}
.ring-row{display:flex;gap:12px;align-items:center}
.ring{width:76px;height:76px;border-radius:50%;background:conic-gradient(#0a7aff 0 28%,#4f46e5 28% 44%,#e5e7eb 44% 100%);display:grid;place-items:center}
.ring-in{width:60px;height:60px;border-radius:50%;background:#fff;display:flex;flex-direction:column;align-items:center;justify-content:center}
.ring-in b{font-size:18px}.ring-in span{font-size:10px;color:#6b7280}
.bars{display:flex;justify-content:space-between;align-items:flex-end;height:44px;margin-top:10px;padding-top:8px;border-top:1px solid rgba(15,23,42,.07)}
.bcol{display:flex;flex-direction:column;align-items:center;gap:3px;font-size:9px;color:#6b7280}
.bar{width:12px;border-radius:3px;background:#cbd5e1}.bar.t{background:#0a7aff}
.nav{display:flex;flex-direction:column;gap:3px}
.ni{display:flex;justify-content:space-between;padding:8px 10px;border-radius:8px;font-size:13px;font-weight:600}
.ni.act{background:#0a7aff;color:#fff}.nb{background:rgba(255,255,255,.22);padding:1px 7px;border-radius:999px;font-size:11px}
.nb.g{background:#dcfce7;color:#15803d}.nb.gr{background:#e5e7eb;color:#4b5563}
.foot{margin-top:auto;font-size:11px;color:#6b7280;border-top:1px solid rgba(15,23,42,.08);padding-top:10px}
.main{background:#fafbfc;display:flex;flex-direction:column}
.top{background:#fff;border-bottom:1px solid rgba(15,23,42,.08);padding:11px 16px;display:flex;justify-content:space-between;align-items:center}
.tabs{display:flex;gap:4px;background:#eef0f4;padding:3px;border-radius:8px}.tab{padding:4px 10px;border-radius:6px;font-size:12px;font-weight:600}.tab.act{background:#0a7aff;color:#fff}
.search{border:1px solid #cbd5e1;border-radius:7px;padding:4px 10px;font-size:12px;color:#9ca3af;width:180px}
.day{margin:14px;background:#fff;border:1px solid rgba(15,23,42,.08);border-radius:12px;overflow:hidden}
.dh{padding:10px 14px;border-bottom:1px solid rgba(15,23,42,.08);display:flex;justify-content:space-between;font-size:12.5px}
.row{padding:11px 14px;border-bottom:1px solid rgba(15,23,42,.07);display:flex;justify-content:space-between;gap:12px}.row:last-child{border-bottom:0}
.meta{display:flex;gap:6px;align-items:center;font-size:12px;margin-bottom:3px}
.c{padding:1px 7px;border-radius:999px;font-size:10.5px;font-weight:700}
.cm{background:#dbeafe;color:#1d4ed8}.ck{background:#dcfce7;color:#15803d}.ca{background:#e0f2fe;color:#0369a1}.cw{background:#e0e7ff;color:#4338ca}.cp{background:#f3f4f6;color:#4b5563}
.subj{font-size:13px;font-weight:600}.why{font-size:11.5px;color:#6b7280;margin-top:2px}
.rr{display:flex;flex-direction:column;align-items:flex-end;gap:5px;font-size:11px;color:#6b7280}
.btns{display:flex;gap:5px}.btn{border:1px solid rgba(15,23,42,.14);background:#fff;border-radius:6px;padding:3px 9px;font-size:11px;font-weight:600}
</style></head><body>
<div class="win">
  <aside class="side">
    <div class="dots"><span class="dot r"></span><span class="dot y"></span><span class="dot g"></span></div>
    <div class="brand"><b>MailFilter</b><span class="pill">● Auto</span></div>
    <div class="card">
      <div class="ring-row">
        <div class="ring"><div class="ring-in"><b>11</b><span>filtered</span></div></div>
        <div><b style="font-size:12.5px">Filtered Today</b><div style="font-size:11px;color:#6b7280;margin-top:2px">44% of 25 checked</div><div style="font-size:11px;margin-top:4px"><span style="color:#0a7aff">●</span> Work 7 &nbsp;<span style="color:#4f46e5">●</span> Personal 4</div></div>
      </div>
      <div class="bars">
        <div class="bcol"><div class="bar" style="height:18px"></div>W</div>
        <div class="bcol"><div class="bar" style="height:26px"></div>T</div>
        <div class="bcol"><div class="bar" style="height:22px"></div>F</div>
        <div class="bcol"><div class="bar" style="height:10px"></div>S</div>
        <div class="bcol"><div class="bar" style="height:12px"></div>S</div>
        <div class="bcol"><div class="bar" style="height:30px"></div>M</div>
        <div class="bcol"><div class="bar t" style="height:16px"></div><b style="color:#0a7aff">Today</b></div>
      </div>
    </div>
    <div class="nav">
      <div class="ni act"><span>Activity</span><span class="nb">142</span></div>
      <div class="ni"><span>AI Insights</span><span class="nb g">96%</span></div>
      <div class="ni"><span>Rules &amp; Accounts</span><span class="nb gr">4</span></div>
      <div class="ni"><span>Trained</span><span class="nb gr">38</span></div>
    </div>
    <div class="foot">● On-Device AI · 0 cloud calls</div>
  </aside>
  <main class="main">
    <div class="top">
      <div class="tabs"><span class="tab act">All (142)</span><span class="tab">Work (64)</span><span class="tab">Personal (78)</span></div>
      <div class="search">Filter messages…</div>
    </div>
    <div class="day">
      <div class="dh"><span><b>Today</b> <span style="color:#6b7280">Tue</span></span><span style="color:#6b7280">14 kept · 11 moved</span></div>
      <div class="row">
        <div><div class="meta"><span class="c cm">✓ Moved</span><span class="c cw">Work</span><span class="c ca">AI · 2140ms</span><b>Acme Cloud Sales</b></div><div class="subj">Quick 15-min demo of our Q4 enterprise suite?</div><div class="why">Moved to Filtered · Cold vendor sales &amp; product pitches (95%)</div></div>
        <div class="rr"><span>10:42 AM</span><div class="btns"><span class="btn">Why?</span><span class="btn">Keep &amp; Allow</span><span class="btn">Open</span></div></div>
      </div>
      <div class="row">
        <div><div class="meta"><span class="c ck">✓ Kept</span><span class="c cw">Work</span><span class="c cp">Rule · 0ms</span><b>Alex Chen</b></div><div class="subj">Re: Updated architecture notes for Friday review</div><div class="why">Kept in Inbox · Replied thread protected (100%)</div></div>
        <div class="rr"><span>10:18 AM</span><div class="btns"><span class="btn">Why?</span><span class="btn">Filter</span><span class="btn">Open</span></div></div>
      </div>
      <div class="row">
        <div><div class="meta"><span class="c cm">✓ Moved</span><span class="c cw">Personal</span><span class="c ca">AI · 1890ms</span><b>GreenLeaf Store</b></div><div class="subj">Flash Sale: 35% off seasonal gear ends tonight!</div><div class="why">Moved to Junk · Marketing promos, coupons &amp; retail blasts (96%)</div></div>
        <div class="rr"><span>9:51 AM</span><div class="btns"><span class="btn">Why?</span><span class="btn">Keep &amp; Allow</span><span class="btn">Open</span></div></div>
      </div>
      <div class="row">
        <div><div class="meta"><span class="c ck">✓ Kept</span><span class="c cw">Personal</span><span class="c ca">AI · 1720ms</span><b>Package Tracking</b></div><div class="subj">Your order #84920 has shipped — arriving Thursday</div><div class="why">Kept in Inbox · Shipping tracking update (92%)</div></div>
        <div class="rr"><span>9:12 AM</span><div class="btns"><span class="btn">Why?</span><span class="btn">Filter</span><span class="btn">Open</span></div></div>
      </div>
      <div class="row">
        <div><div class="meta"><span class="c cm">✓ Moved</span><span class="c cw">Personal</span><span class="c ca">AI · 2050ms</span><b>Daily Tech Digest</b></div><div class="subj">Weekly Roundup #218: Cloud trends &amp; webinars</div><div class="why">Moved to Filtered · Optional newsletters &amp; mass FYI digests (91%)</div></div>
        <div class="rr"><span>8:30 AM</span><div class="btns"><span class="btn">Why?</span><span class="btn">Keep &amp; Allow</span><span class="btn">Open</span></div></div>
      </div>
    </div>
  </main>
</div></body></html>
"""

INSIGHTS_HTML = """<!doctype html><html><head><meta charset="utf-8"><style>
body{margin:0;padding:16px;background:#eceef2;font-family:-apple-system,BlinkMacSystemFont,"SF Pro Text",sans-serif;color:#111827}
.win{border:1px solid rgba(15,23,42,.14);border-radius:14px;overflow:hidden;display:grid;grid-template-columns:240px 1fr;background:#fff;box-shadow:0 12px 32px rgba(15,23,42,.1)}
.side{background:#f4f5f7;border-right:1px solid rgba(15,23,42,.08);padding:14px;display:flex;flex-direction:column;gap:12px}
.ni{display:flex;justify-content:space-between;padding:8px 10px;border-radius:8px;font-size:13px;font-weight:600}
.ni.act{background:#0a7aff;color:#fff}.nb{background:rgba(255,255,255,.25);padding:1px 7px;border-radius:999px;font-size:11px}
.main{background:#f8fafc;padding:18px;display:flex;flex-direction:column;gap:14px}
.card{background:#fff;border:1px solid rgba(15,23,42,.08);border-radius:12px;padding:14px}
.badge{background:#dcfce7;color:#15803d;padding:5px 11px;border-radius:999px;font-size:12px;font-weight:700;white-space:nowrap}
.bar{height:14px;border-radius:999px;overflow:hidden;display:flex;margin:10px 0}.s1{width:28%;background:#9ca3af}.s2{width:62%;background:#06b6d4}.s3{width:10%;background:#a855f7}
.grid{display:grid;grid-template-columns:repeat(3,1fr);gap:10px}.box{background:#f8fafc;border:1px solid rgba(15,23,42,.06);border-radius:8px;padding:10px}
</style></head><body>
<div class="win">
  <aside class="side">
    <b style="font-size:17px">MailFilter</b>
    <div class="ni"><span>Activity</span><span>142</span></div>
    <div class="ni act"><span>AI Insights</span><span class="nb">96%</span></div>
    <div class="ni"><span>Rules &amp; Accounts</span><span>4</span></div>
    <div class="ni"><span>Trained</span><span>38</span></div>
  </aside>
  <main class="main">
    <div class="card" style="display:flex;justify-content:space-between;align-items:center">
      <div><b style="font-size:17px">AI Insights &amp; Learning Proof</b><div style="font-size:12px;color:#6b7280;margin-top:3px">Separates deterministic sender rules from genuine on-device Apple Intelligence decisions.</div></div>
      <span class="badge">On-Device · 100% Private</span>
    </div>
    <div class="card">
      <div style="display:flex;justify-content:space-between"><b style="font-size:13.5px">1. How Decisions Were Made (Last 7 Days)</b><span style="font-size:11.5px;color:#6b7280">Rules handle repeat mail · AI judges unknowns</span></div>
      <div class="bar"><div class="s1"></div><div class="s2"></div><div class="s3"></div></div>
      <div class="grid">
        <div class="box"><b style="font-size:12px">● 28% Exact Rules (40)</b><div style="font-size:11px;color:#6b7280;margin-top:3px">0ms deterministic Keep / Filter matches on known senders.</div></div>
        <div class="box"><b style="font-size:12px;color:#0891b2">● 62% Apple Intelligence (88)</b><div style="font-size:11px;color:#6b7280;margin-top:3px">~1850ms avg · Unseen senders judged fresh.</div></div>
        <div class="box"><b style="font-size:12px;color:#9333ea">● 10% AI + Smart Notes (14)</b><div style="font-size:11px;color:#6b7280;margin-top:3px">Nuanced senders reading Subject + Body.</div></div>
      </div>
    </div>
    <div class="card">
      <div style="display:flex;justify-content:space-between;align-items:center">
        <div><b style="font-size:13.5px">2. Is Apple Intelligence Getting Smarter on New Senders?</b><div style="font-size:11.5px;color:#6b7280">Agreement rate on AI-only calls (excludes exact repeat-sender rules)</div></div>
        <div style="text-align:right"><b style="font-size:22px;color:#16a34a">96%</b><div style="font-size:11px;color:#6b7280">4 overrides / 102 AI calls</div></div>
      </div>
    </div>
    <div class="card">
      <b style="font-size:13.5px">3. Active “Teach Why” Smart Notes (1)</b>
      <div class="box" style="margin-top:8px"><b style="font-size:12px">Weekly Digest (digest@example.org)</b><div style="font-size:11px;color:#6b7280;margin-top:2px">Keep only when subject mentions quarterly schedule updates; filter promotional recaps.</div></div>
    </div>
  </main>
</div></body></html>
"""

ALERTS_HTML = """<!doctype html><html><head><meta charset="utf-8"><style>
body{margin:0;padding:16px;background:#eceef2;font-family:-apple-system,BlinkMacSystemFont,"SF Pro Text",sans-serif;color:#111827}
.win{border:1px solid rgba(15,23,42,.14);border-radius:14px;overflow:hidden;display:grid;grid-template-columns:240px 1fr;background:#fff;box-shadow:0 12px 32px rgba(15,23,42,.1)}
.side{background:#f4f5f7;border-right:1px solid rgba(15,23,42,.08);padding:14px;display:flex;flex-direction:column;gap:12px}
.pill{background:rgba(217,119,6,.16);color:#b45309;border:1px solid rgba(217,119,6,.4);padding:3px 9px;border-radius:999px;font-size:11px;font-weight:700}
.ni{display:flex;justify-content:space-between;padding:8px 10px;border-radius:8px;font-size:13px;font-weight:600}.ni.act{background:#0a7aff;color:#fff}
.main{background:#fafbfc;display:flex;flex-direction:column}
.banner{margin:14px;background:#fffbeb;border:1.5px solid #fcd34d;border-radius:11px;padding:12px 14px;display:flex;justify-content:space-between;align-items:center;gap:12px}
.icon{width:28px;height:28px;border-radius:8px;background:rgba(217,119,6,.16);color:#b45309;display:grid;place-items:center;font-weight:800}
.btn{border:1px solid rgba(15,23,42,.14);background:#fff;border-radius:6px;padding:4px 10px;font-size:11.5px;font-weight:600}
.btn.amb{background:#d97706;border-color:#b45309;color:#fff}
</style></head><body>
<div class="win">
  <aside class="side">
    <div style="display:flex;justify-content:space-between;align-items:center"><b style="font-size:17px">MailFilter</b><span class="pill">⚠ Work Busy</span></div>
    <div class="ni act"><span>Activity</span><span>142</span></div>
    <div class="ni"><span>AI Insights</span><span>96%</span></div>
    <div class="ni"><span>Rules &amp; Accounts</span><span>4</span></div>
    <div class="ni"><span>Trained</span><span>38</span></div>
  </aside>
  <main class="main">
    <div class="banner">
      <div style="display:flex;gap:10px;align-items:flex-start">
        <div class="icon">!</div>
        <div><b style="font-size:13px;color:#78350f">Work Mail didn't respond (timed out)</b><div style="font-size:11.5px;color:#92400e;margin-top:2px">Mail.app is busy syncing or moving messages. Pending moves will retry automatically.</div></div>
      </div>
      <div style="display:flex;gap:6px"><span class="btn amb">Retry Now</span><span class="btn">Details</span><span class="btn">Log</span><span class="btn">✕</span></div>
    </div>
  </main>
</div></body></html>
"""


def main() -> int:
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    workdir = Path(tempfile.mkdtemp(prefix="mf-pub-shots-"))
    pages = [
        ("activity.png", ACTIVITY_HTML, 1080),
        ("insights.png", INSIGHTS_HTML, 1080),
        ("alerts.png", ALERTS_HTML, 1080),
    ]
    for name, html, width in pages:
        hfile = workdir / f"{name}.html"
        hfile.write_text(html, encoding="utf-8")
        out = OUT_DIR / name
        proc = subprocess.run(["swift", str(RENDERER), str(hfile), str(out), str(width), "light"], capture_output=True, text=True)
        if proc.returncode != 0 or not out.is_file() or out.stat().st_size == 0:
            print(f"FAIL {name}: {proc.stdout} {proc.stderr}")
            return 1
        print(f"OK {out} ({out.stat().st_size} bytes)")
        if hfile.is_file():
            hfile.unlink()
    return 0


if __name__ == "__main__":
    code = main()
    print(f"finished {datetime.now().strftime('%H:%M:%S')} (total {int((time.time() - START_TS)//60)} min)")
    sys.exit(code)
