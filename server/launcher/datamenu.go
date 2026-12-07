package main

// dataMenu is the Data screen: the one place the server's records are shown,
// laid out like an iPhone's Settings. The dashboard (the default) shows none
// of it; this opens only when chosen there.
const dataMenu = `<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Myna Server · Data</title>
<style>
:root{color-scheme:dark}
*{box-sizing:border-box}
body{margin:0;background:#000;color:#fff;font:17px/1.3 -apple-system,"SF Pro Text","Segoe UI",system-ui,sans-serif}
.top{display:flex;align-items:center;padding:14px 18px 4px;max-width:640px;margin:0 auto}
.top a{color:#0a84ff;text-decoration:none;font-size:17px}
h1{font-size:34px;font-weight:700;margin:6px auto 18px;padding:0 20px;max-width:640px}
.group{max-width:640px;margin:0 auto 26px;padding:0 16px}
.caption{font-size:13px;text-transform:uppercase;color:#8e8e93;margin:0 0 7px 16px;letter-spacing:.02em}
.list{background:#1c1c1e;border-radius:12px;overflow:hidden}
.list a{display:flex;align-items:center;gap:13px;padding:11px 16px;color:#fff;text-decoration:none;position:relative}
.list a:not(:last-child)::after{content:"";position:absolute;left:60px;right:0;bottom:0;height:1px;background:#38383a}
.list a:hover{background:#2c2c2e}
.icon{width:30px;height:30px;border-radius:7px;display:grid;place-items:center;font-size:16px;flex:none}
.label{flex:1}.sub{color:#8e8e93;font-size:13px}
.chev{color:#5a5a5e;font-size:20px}
.foot{font-size:13px;color:#8e8e93;margin:8px 16px 0}
</style>
<div class="top"><a href="/ops">‹ Dashboard</a></div>
<h1>Data</h1>
<div class="group"><div class="caption">What you said</div><div class="list">
<a href="/browse?kind=utterance"><span class="icon" style="background:#0a84ff">🎙</span><span class="label">Transcript</span><span class="chev">›</span></a>
<a href="/browse?kind=conversation"><span class="icon" style="background:#30d158">💬</span><span class="label">Conversations</span><span class="chev">›</span></a>
<a href="/browse?kind=daily"><span class="icon" style="background:#ff9f0a">📅</span><span class="label">Days</span><span class="chev">›</span></a>
</div></div>
<div class="group"><div class="caption">What Myna keeps</div><div class="list">
<a href="/browse?kind=note"><span class="icon" style="background:#ffd60a">📝</span><span class="label">Notes</span><span class="chev">›</span></a>
<a href="/browse?kind=memory"><span class="icon" style="background:#bf5af2">🧠</span><span class="label">Memories</span><span class="chev">›</span></a>
<a href="/browse?kind=item"><span class="icon" style="background:#64d2ff">☑︎</span><span class="label">Lists</span><span class="chev">›</span></a>
<a href="/browse?kind=person"><span class="icon" style="background:#ff375f">👤</span><span class="label">People</span><span class="chev">›</span></a>
<a href="/browse?kind=song"><span class="icon" style="background:#ff453a">♪</span><span class="label">Music</span><span class="chev">›</span></a>
</div></div>
<div class="group"><div class="caption">Tools</div><div class="list">
<a href="/browse/ask"><span class="icon" style="background:#5e5ce6">✦</span><span class="label">Ask</span><span class="chev">›</span></a>
<a href="/browse/live"><span class="icon" style="background:#30d158">●</span><span class="label">Live<div class="sub">What was just transcribed, with the words</div></span><span class="chev">›</span></a>
<a href="/browse/compare"><span class="icon" style="background:#8e8e93">⇄</span><span class="label">Compare models</span><span class="chev">›</span></a>
<a href="/browse/experiment"><span class="icon" style="background:#ac8e68">⚗︎</span><span class="label">Experiment</span><span class="chev">›</span></a>
<a href="/browse/models"><span class="icon" style="background:#636366">⚙︎</span><span class="label">Models</span><span class="chev">›</span></a>
</div></div>
<div class="foot" style="max-width:640px;margin:0 auto 40px;padding:0 32px">Everything here stays on this computer. The dashboard never shows it.</div>
</html>`
