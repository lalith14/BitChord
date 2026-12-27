// Renders a private, aggregate-only dashboard for BitChord's participating iOS installations.
const { timingSafeEqual } = require("node:crypto");
const { summary } = require(process.cwd() + "/server/usage.js");

function authorized(header) {
  const password = process.env.BITCHORD_DASHBOARD_PASSWORD;
  if (!password || !header) return false;
  const expected = Buffer.from("Basic " + Buffer.from("bitchord:" + password).toString("base64"));
  const supplied = Buffer.from(header);
  return supplied.length === expected.length && timingSafeEqual(supplied, expected);
}

function breakdown(title, counts) {
  const entries = Object.entries(counts).sort((a, b) => b[1] - a[1]);
  const rows = entries.map(([label, count]) =>
    `<li><span>${label.replace(/[^a-z\d.]/gi, "")}</span><strong>${count.toLocaleString("en")}</strong></li>`);
  return `<section><h2>${title}</h2><ul>${rows.join("") || "<li>No activity yet</li>"}</ul></section>`;
}

function render(data, simulator) {
  const metrics = [["Today", data.active[0]], ["7 days", data.active[6]],
    ["30 days", data.active[29]], ["New participants · 30 days", data.joined]];
  const peak = Math.max(1, ...data.daily.map(([active]) => active));
  const rows = data.daily.map(([active, joined], index) => {
    const date = new Date((data.today - index) * data.day * 1000).toISOString().slice(0, 10);
    return `<tr><th scope="row">${date}</th><td><meter aria-label="Active installations" value="${active}" max="${peak}"></meter>
      ${active.toLocaleString("en")}</td><td>${joined.toLocaleString("en")}</td></tr>`;
  });
  return `<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>BitChord · iOS activity</title>
<style>
*{box-sizing:border-box}body{color-scheme:dark;margin:0;background:#0b0b10;color:#f8f8fa;font:16px/1.5 system-ui}
main{max-width:1080px;margin:auto;padding:clamp(16px,4vw,44px)}header,li{display:flex;justify-content:space-between;gap:12px;align-items:center;flex-wrap:wrap}
header strong{letter-spacing:.05em}a{color:#ffb0ca}h1{letter-spacing:-.04em;line-height:1.1;margin:32px 0 10px}
h2{font-size:18px;margin:0 0 12px}p,small,th{color:#b9b9c6}p{margin:8px 0 22px;font-size:14px}
.grid{display:grid;gap:12px;grid-template-columns:repeat(auto-fit,minmax(154px,1fr));margin-bottom:12px}
section{background:#19191f;border:1px solid #303039;border-radius:18px;padding:clamp(12px,2vw,20px)}
b{font-size:32px;display:block;font-variant-numeric:tabular-nums}
ul{padding:0;margin:0}li{padding:5px 0}table{width:100%;border-collapse:collapse;font-size:14px;font-variant-numeric:tabular-nums}
td,th{text-align:right;padding:9px 2px;border-top:1px solid #303039}th{font-weight:500}th:first-child{text-align:left}
meter{width:50%;margin-right:10px} @media(max-width:540px){meter{display:none}.grid{grid-template-columns:1fr 1fr}.grid section:last-child:nth-child(odd){grid-column:1/-1}}
</style></head><body><main><header><strong>BitChord / iOS</strong>
<a href="?source=${simulator ? "ios" : "simulator"}">View ${simulator ? "devices" : "Simulator"}</a></header>
<h1>${simulator ? "Simulator activity" : "App activity"}</h1>
<p>Opted-in installations · UTC calendar days including today · Updated ${new Date(data.updated * 1000).toUTCString()}</p>
<div class="grid">${metrics.map(([label, count]) => `<section><small>${label}</small><b>${count.toLocaleString("en")}</b></section>`).join("")}</div>
<div class="grid">${breakdown("Device type · 30 days", data.devices)}${breakdown("Latest version · 30 days", data.versions)}</div>
<p>Live counting is paused. Totals refresh on request and may be cached for one minute. New participants first shared activity during this period. Reinstalling or opting back in can count again.</p>
<section><h2>Daily activity</h2><table><thead><tr><th>Date</th><th>Active</th><th>New</th></tr></thead>
<tbody>${rows.join("")}</tbody></table></section></main></body></html>`;
}

module.exports = async function stats(req, res) {
  res.setHeader("Cache-Control", "private, no-store");
  res.setHeader("X-Robots-Tag", "noindex, nofollow");
  res.setHeader("Content-Security-Policy", "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'");
  if (req.method !== "GET") return res.status(405).end();
  if (!authorized(req.headers.authorization)) {
    res.setHeader("WWW-Authenticate", 'Basic realm="BitChord iOS"');
    return res.status(401).end();
  }
  try {
    const simulator = req.query.source === "simulator";
    const data = await summary(simulator);
    res.setHeader("Content-Type", "text/html; charset=utf-8");
    return res.status(200).end(render(data, simulator));
  } catch (error) {
    console.error("Could not render activity dashboard", error.name);
    return res.status(503).end("Activity is unavailable. Please try again later.");
  }
};
