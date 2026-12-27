// Stores opt-in iOS activity as expiring daily records in the production Redis integration.
const { createHmac } = require("node:crypto");

const day = 86400;
const days = 30;
const maxRecorded = 4096;

function digest(value) {
  const salt = process.env.BITCHORD_ANALYTICS_SALT;
  if (!salt) throw new Error("Analytics unavailable");
  return createHmac("sha256", salt).update(value).digest("hex").slice(0, 32);
}

async function redis(command) {
  try {
    const url = process.env.KV_REST_API_URL;
    const token = process.env.KV_REST_API_TOKEN;
    if (!url || !token) throw new Error("Missing configuration");
    const response = await fetch(url, {
      method: "POST", redirect: "error", signal: AbortSignal.timeout(6000),
      headers: { Authorization: "Bearer " + token, "Content-Type": "application/json" },
      body: JSON.stringify(command),
    });
    if (!response.ok) throw new Error("Redis request failed");
    const reply = await response.json();
    if (reply.error || !Object.hasOwn(reply, "result")) throw new Error("Redis command failed");
    return reply.result;
  } catch (error) {
    console.error("Activity storage unavailable", error.name);
    throw error;
  }
}

// Keep the original daily hash format, first-report bit and absolute expiry.
// Redis serializes concurrent writes even when different workers receive the same report.
const record = `
  local rate = redis.call('INCR', KEYS[2])
  if rate == 1 then redis.call('EXPIRE', KEYS[2], 60) end
  if rate > 120 then return 0 end
  local old = redis.call('HGET', KEYS[1], ARGV[1])
  local first = old and string.sub(old, 1, 1) or ARGV[2]
  local value = first .. ARGV[3]
  if value ~= old then
    redis.call('HSET', KEYS[1], ARGV[1], value)
    if not old then redis.call('EXPIREAT', KEYS[1], ARGV[4]) end
  end
  return 1
`;

// Remember only confirmed daily records in this worker. A cold start or eviction
// simply checks Redis again. The existing app can keep sending its usual reports.
const recorded = new Map();
let recordedDay;

async function recordUsage(report, address) {
  try {
    if (!report.open) return 1;
    const today = Math.floor(Date.now() / 1000 / day);
    if (recordedDay !== today) {
      recorded.clear();
      recordedDay = today;
    }
    const prefix = report.simulator ? "sim:" : "ios:";
    const id = digest(prefix + report.id.toLowerCase());
    const info = report.device + "/" + report.version;
    if (recorded.get(id) === info) return 1;

    const accepted = await redis(["EVAL", record, 2, prefix + today,
      "rate:" + digest("network:" + address), id, Number(report.first), info, (today + days) * day]);
    if (accepted && recordedDay === today) {
      if (recorded.size >= maxRecorded) recorded.delete(recorded.keys().next().value);
      recorded.set(id, info);
    }
    return accepted;
  } catch (error) {
    console.error("Activity write failed", error.name);
    throw error;
  }
}

// Return aggregates only. Read newest days first so each participant's latest version wins.
const aggregate = `
  local seen, versions, devices, active, daily = {}, {}, {}, {}, {}
  local total, joined = 0, 0
  for i = 1, #KEYS do
    local entries = redis.call('HGETALL', KEYS[i])
    local new = 0
    for j = 1, #entries, 2 do
      local id, value = entries[j], entries[j+1]
      if string.sub(value, 1, 1) == '1' then new = new + 1 end
      if not seen[id] then
        local device, version = string.match(value, '^.([^/]+)/(.+)$')
        devices[device] = (devices[device] or 0) + 1
        versions[version] = (versions[version] or 0) + 1
        seen[id] = true
        total = total + 1
      end
    end
    joined = joined + new
    daily[i] = {#entries / 2, new}
    active[i] = total
  end
  return cjson.encode({daily=daily, active=active, versions=versions, devices=devices, joined=joined})
`;

// Share in-flight reads and short-lived totals only within an authenticated dashboard's
// server instance. Never serve yesterday's snapshot after the UTC day rolls over.
const snapshots = new Map();

async function summary(simulator) {
  const now = Math.floor(Date.now() / 1000);
  const today = Math.floor(now / day);
  const cached = snapshots.get(simulator);
  if (cached && cached.today === today && now < cached.until) return cached.result;

  const entry = { today, until: now + 60 };
  try {
    const prefix = simulator ? "sim:" : "ios:";
    const keys = Array.from({ length: days }, (_, i) => prefix + (today - i));
    entry.result = redis(["EVAL", aggregate, keys.length, ...keys])
      .then(data => ({ ...JSON.parse(data), today, day, updated: now }));
    snapshots.set(simulator, entry);
    return await entry.result;
  } catch (error) {
    if (snapshots.get(simulator) === entry) snapshots.delete(simulator);
    console.error("Activity summary unavailable", error.name);
    throw error;
  }
}

module.exports = { recordUsage, summary };
