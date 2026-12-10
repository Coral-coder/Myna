"""The dashboard page: what the models are doing and how the computer is
holding up. It reads /ops/stats.json every second and shows no user data."""

DASHBOARD = r"""<!doctype html>
<html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Myna Server</title>
<style>
:root{color-scheme:dark;--bg:#0f1012;--card:#17191c;--line:#ffffff14;--text:#ecece9;--dim:#8d9093;--faint:#5f6265;
--ok:#5fd38d;--warn:#f0b44c;--bad:#ff6b6b;--accent:#7fb2ff}
*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--text);font:14px/1.45 system-ui,-apple-system,"Segoe UI",sans-serif}
header{display:flex;align-items:center;gap:14px;padding:16px 22px;border-bottom:1px solid var(--line);position:sticky;top:0;background:var(--bg);z-index:2}
header h1{font-size:18px;font-weight:600;margin:0}header .meta{color:var(--dim);font-size:12px}
header .sp{flex:1}
.btn{font:13px system-ui,sans-serif;color:var(--text);text-decoration:none;padding:7px 14px;border-radius:999px;background:#ffffff12;border:1px solid var(--line)}
.btn:hover{background:#ffffff20}
main{display:grid;grid-template-columns:repeat(auto-fit,minmax(340px,1fr));gap:14px;padding:18px 22px 40px}
.card{background:var(--card);border:1px solid var(--line);border-radius:14px;padding:14px 16px;min-width:0}
.card.wide{grid-column:1/-1}
.card h2{font-size:11px;letter-spacing:.12em;text-transform:uppercase;color:var(--dim);margin:0 0 10px;font-weight:600}
.big{font-size:26px;font-weight:300}.dim{color:var(--dim)}.faint{color:var(--faint)}
.row{display:flex;justify-content:space-between;gap:12px;padding:5px 0;border-bottom:1px solid var(--line)}.row:last-child{border:0}
.row .l{color:var(--dim);white-space:nowrap}.row .v{text-align:right;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.bar{height:6px;border-radius:3px;background:#ffffff12;overflow:hidden;margin:4px 0 10px}.bar i{display:block;height:100%;background:var(--accent)}
.dot{display:inline-block;width:8px;height:8px;border-radius:50%;margin-right:6px;vertical-align:1px}
.ok{background:var(--ok)}.warn{background:var(--warn)}.bad{background:var(--bad)}.idle{background:var(--faint)}
table{width:100%;border-collapse:collapse;font-variant-numeric:tabular-nums}
th{font-size:11px;font-weight:600;color:var(--dim);text-align:left;padding:4px 6px;border-bottom:1px solid var(--line)}
td{padding:5px 6px;border-bottom:1px solid var(--line);white-space:nowrap;overflow:hidden;text-overflow:ellipsis;max-width:280px}
td.n,th.n{text-align:right}
.job{display:flex;align-items:center;gap:10px;padding:8px 0;border-bottom:1px solid var(--line)}.job:last-child{border:0}
.job .what{flex:1;min-width:0}.job .what div{overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.job .t{font-variant-numeric:tabular-nums;font-size:16px}
.spin{width:14px;height:14px;border:2px solid #ffffff22;border-top-color:var(--accent);border-radius:50%;animation:s 1s linear infinite;flex:none}
@keyframes s{to{transform:rotate(360deg)}}
#err{display:none;margin:12px 22px 0;padding:10px 14px;border-radius:10px;background:#3a1c1c;color:#ffb3b3}
</style>
<header><h1>Myna Server</h1><span class="meta" id="meta"></span><span class="sp"></span>
<a class="btn" href="/data">Data</a><a class="btn" href="/">Settings</a></header>
<div id="err"></div>
<main>
  <section class="card wide"><h2>Working on now</h2><div id="now"></div></section>
  <section class="card"><h2>Processor and memory</h2><div id="sys"></div></section>
  <section class="card"><h2>Graphics card</h2><div id="gpu"></div></section>
  <section class="card"><h2>Models</h2><div id="models"></div></section>
  <section class="card"><h2>Totals since start</h2><div id="totals"></div></section>
  <section class="card wide"><h2>Server processes</h2><div id="procs"></div></section>
  <section class="card wide"><h2>Recent jobs</h2><div id="recent"></div></section>
</main>
<script>
const NA = '<span class="faint">not available</span>';
const esc = s => String(s ?? '').replace(/[&<>"]/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;'}[c]));
const secs = s => s == null ? NA : s === 0 ? '0 s' : s < 1 ? (s * 1000).toFixed(0) + ' ms' : s < 60 ? s.toFixed(1) + ' s' : s < 3600 ? Math.floor(s / 60) + ' m ' + Math.round(s % 60) + ' s' : Math.floor(s / 3600) + ' h ' + Math.floor(s % 3600 / 60) + ' m';
const gb = mb => mb == null ? null : (mb / 1024).toFixed(1);
const row = (l, v) => `<div class="row"><span class="l">${esc(l)}</span><span class="v">${v ?? NA}</span></div>`;
const bar = p => p == null ? '' : `<div class="bar"><i style="width:${Math.min(100, Math.max(0, p))}%"></i></div>`;
const clock = t => new Date(t * 1000).toLocaleTimeString();
const KIND = {transcribe: 'Speech to text', generate: 'Writing', embed: 'Indexing', answer: 'Answering', background: 'Background', stream: 'Live audio'};

function render(d, launcher) {
  const meta = [`version ${esc(d.version)}`, `up ${secs(d.uptime_seconds)}`];
  if (launcher) {
    if (launcher.version) meta[0] = `version ${esc(launcher.version)}`;
    meta.push('Tailscale: ' + esc(launcher.tailnet || 'unknown'));
  }
  document.getElementById('meta').innerHTML = meta.join(' · ');

  const jobs = d.jobs, now = [];
  for (const s of jobs.streams) now.push(`<div class="job"><span class="spin"></span><div class="what"><div>Live audio from the Omi app${s.codec ? ' (' + esc(s.codec) + ')' : ''}</div><div class="dim">${secs(s.audio_seconds)} of audio received</div></div><span class="t">${secs(s.elapsed)}</span></div>`);
  for (const j of jobs.running) now.push(`<div class="job"><span class="spin"></span><div class="what"><div>${esc(j.label)}</div><div class="dim">${esc(KIND[j.kind] || j.kind)}${j.model ? ' · ' + esc(j.model) : ''}</div></div><span class="t">${secs(j.elapsed)}</span></div>`);
  if (jobs.queued) now.push(`<div class="job"><span class="dot warn"></span><div class="what">${jobs.queued} waiting to start</div></div>`);
  document.getElementById('now').innerHTML = now.length ? now.join('') : '<div class="job"><span class="dot idle"></span><div class="what dim">Idle. Nothing is running.</div></div>';

  const s = d.system;
  document.getElementById('sys').innerHTML =
    row('Processor', s.cpu_percent == null ? null : `${s.cpu_percent.toFixed(0)}% of ${s.cpu_count} cores`) + bar(s.cpu_percent) +
    row('Memory', s.memory_used_mb == null ? null : `${gb(s.memory_used_mb)} of ${gb(s.memory_total_mb)} GB`) + bar(s.memory_percent) +
    row('Disk free', s.disk_free_gb == null ? null : `${s.disk_free_gb} of ${s.disk_total_gb} GB`) +
    row('Model memory (graphics card)', esc(d.models.memory.gpu)) + row('Model memory (RAM)', esc(d.models.memory.ram));

  document.getElementById('gpu').innerHTML = !s.gpus ? row('Graphics card', null) : s.gpus.map(g =>
    row('Card', esc(g.name)) +
    row('Busy', g.utilization == null ? null : g.utilization + '%') + bar(g.utilization) +
    row('Video memory', g.memory_used_mb == null ? null : `${gb(g.memory_used_mb)} of ${gb(g.memory_total_mb)} GB`) +
    bar(g.memory_total_mb ? 100 * g.memory_used_mb / g.memory_total_mb : null) +
    row('Temperature', g.temperature_c == null ? null : g.temperature_c + ' °C') +
    row('Power', g.power_w == null ? null : g.power_w.toFixed(0) + ' W')).join('');

  const m = d.models;
  const model = (label, name, status) => row(label, name ? `${esc(name)}${status ? ' <span class="dim">· ' + esc(status) + '</span>' : ''}` : '<span class="faint">off</span>');
  document.getElementById('models').innerHTML =
    model('Speech to text', m.transcriber, m.transcriber_status) + model('Writer', m.writer, m.writer_status) +
    model('Helper', m.helper, m.helper_status) + model('Summaries', m.summary, m.summary_status) +
    model('Second recognizer', m.partner, m.partner_status) +
    row('Loaded now', m.memory.loaded && m.memory.loaded.length ? esc(m.memory.loaded.join(', ')) : '<span class="faint">none</span>') +
    row('Audio source', esc(m.source));

  const totals = Object.keys(jobs.counts).sort().map(k => row(KIND[k] || k, `${jobs.counts[k]} done${jobs.average_seconds[k] != null ? ' · avg ' + secs(jobs.average_seconds[k]) : ''}`));
  document.getElementById('totals').innerHTML = row('Audio received live', secs(jobs.audio_seconds)) + (totals.join('') || row('Jobs', '<span class="faint">none yet</span>'));

  document.getElementById('procs').innerHTML = !s.processes.length ? row('Processes', null) :
    '<table><tr><th>Process</th><th class="n">PID</th><th class="n">CPU</th><th class="n">Memory</th><th class="n">Threads</th></tr>' +
    s.processes.map(p => `<tr><td>${esc(p.name)}</td><td class="n">${p.pid}</td><td class="n">${p.cpu}%</td><td class="n">${p.memory_mb >= 1024 ? gb(p.memory_mb) + ' GB' : p.memory_mb.toFixed(0) + ' MB'}</td><td class="n">${p.threads}</td></tr>`).join('') + '</table>';

  document.getElementById('recent').innerHTML = !jobs.recent.length ? '<div class="dim">No jobs yet.</div>' :
    '<table><tr><th>Finished</th><th>Job</th><th>Kind</th><th>Model</th><th class="n">Took</th><th>Result</th></tr>' +
    jobs.recent.map(j => `<tr><td>${clock(j.ended)}</td><td>${esc(j.label)}</td><td>${esc(KIND[j.kind] || j.kind)}</td><td>${esc(j.model)}</td><td class="n">${secs(j.seconds)}</td><td><span class="dot ${j.ok ? 'ok' : 'bad'}"></span>${j.ok ? 'ok' : 'failed'}</td></tr>`).join('') + '</table>';
}

let launcher = null;
async function tick() {
  const err = document.getElementById('err');
  try {
    const reply = await fetch('/ops/stats.json', {cache: 'no-store'});
    if (!reply.ok) throw new Error('The server answered ' + reply.status);
    render(await reply.json(), launcher);
    err.style.display = 'none';
  } catch (e) {
    err.textContent = "Can't read the server's status right now. It may be restarting; this page keeps trying.";
    err.style.display = 'block';
  }
}
async function launcherState() {
  try { const r = await fetch('/state', {cache: 'no-store'}); if (r.ok) launcher = await r.json(); } catch (e) {}
}
launcherState(); setInterval(launcherState, 5000);
tick(); setInterval(tick, 1000);
</script>
</html>
"""
