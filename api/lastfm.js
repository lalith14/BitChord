// Handles BitChord's Last.fm browser callback and signs only the connected listener's playback events.
const { createCipheriv, createDecipheriv, createHash, hkdfSync, randomBytes } = require("node:crypto");

const sessionPrefix = "bcfm1.";
const cookieName = "__Host-bitchord-lastfm";
const cookieFlags = "; Path=/; Secure; HttpOnly; SameSite=Lax";
const digest = value => createHash("sha256").update(value).digest("hex");
const hex = (value, length) => typeof value === "string" && value.length === length && /^[a-f0-9]+$/.test(value);

function failure(res, status, error, message) {
  return res.status(status).json({ error, message });
}

// Purpose-bound envelopes let the app use its own session without exposing the upstream key.
function envelopeKey(purpose) {
  return hkdfSync("sha256", process.env.LASTFM_API_SECRET, process.env.LASTFM_API_KEY, "bitchord:lastfm:" + purpose, 32);
}

function seal(purpose, fields) {
  const iv = randomBytes(12);
  const cipher = createCipheriv("aes-256-gcm", envelopeKey(purpose), iv);
  const data = Buffer.concat([cipher.update(JSON.stringify(fields)), cipher.final()]);
  return Buffer.concat([iv, cipher.getAuthTag(), data]).toString("base64url");
}

function open(purpose, value) {
  if (typeof value !== "string" || value.length > 2048 || !/^[\w-]+$/.test(value)) return null;
  try {
    const bytes = Buffer.from(value, "base64url");
    const decipher = createDecipheriv("aes-256-gcm", envelopeKey(purpose), bytes.subarray(0, 12));
    decipher.setAuthTag(bytes.subarray(12, 28));
    const data = Buffer.concat([decipher.update(bytes.subarray(28)), decipher.final()]);
    const fields = JSON.parse(data.toString());
    return fields.expires && fields.expires < Date.now() ? null : fields;
  } catch {
    return null;
  }
}

function redirect(res, target) {
  res.setHeader("Location", target.href);
  return res.status(302).end();
}

function browser(req, res, callback) {
  const { challenge, state, token } = req.query;
  const destination = new URL(process.env.LASTFM_RETURN_URL);
  if (hex(challenge, 64)) {
    const nonce = randomBytes(24).toString("hex");
    res.setHeader("Set-Cookie", cookieName + "=" + nonce + "; Max-Age=600" + cookieFlags);
    callback.searchParams.set("state", seal("state", { challenge, nonce, expires: Date.now() + 600000 }));
    const auth = new URL(process.env.LASTFM_AUTH_URL);
    auth.searchParams.set("api_key", process.env.LASTFM_API_KEY);
    auth.searchParams.set("cb", callback.href);
    return redirect(res, auth);
  }
  const flow = open("state", state);
  const cookie = req.cookies?.[cookieName];
  if (!flow || !cookie || cookie !== flow.nonce) {
    return failure(res, 400, 14, "Sign-in expired. Please return to BitChord and try again.");
  }
  res.setHeader("Set-Cookie", cookieName + "=; Max-Age=0" + cookieFlags);
  if (typeof token === "string" && /^[a-z0-9]{32}$/i.test(token)) {
    destination.searchParams.set("code", seal("grant", {
      challenge: flow.challenge, token, expires: Date.now() + 120000,
    }));
  } else {
    destination.searchParams.set("error", "denied");
  }
  return redirect(res, destination);
}

function playbackFields(body) {
  const queued = body.method === "track.scrobble";
  if (!queued && body.method !== "track.updateNowPlaying") return null;
  if (typeof body.session !== "string" || !body.session.startsWith(sessionPrefix)) return null;
  const session = open("session", body.session.slice(sessionPrefix.length));
  if (!session?.key) return null;
  const fields = { sk: session.key };
  const suffix = queued ? "[0]" : "";
  for (const name of ["artist", "track", "album", "duration", "trackNumber", ...(queued ? ["timestamp"] : [])]) {
    const value = body[name + suffix];
    if (value === undefined && ["album", "duration", "trackNumber"].includes(name)) continue;
    if (name === "album" && typeof value === "string" && !value.trim()) continue;
    if (typeof value !== "string" || !value.trim() || value.length > 1024) return null;
    if (["duration", "trackNumber", "timestamp"].includes(name) && !/^\d{1,12}$/.test(value)) return null;
    fields[name + suffix] = value;
  }
  return fields;
}

async function submit(req, res) {
  try {
    if (req.headers["content-type"]?.split(";")[0] !== "application/json") return res.status(415).end();
    if (Number(req.headers["content-length"]) > 16384) return res.status(413).end();
    const body = req.body;
    if (!body || typeof body.method !== "string") return failure(res, 400, 6, "Invalid request.");
    const login = body.method === "auth.getSession";
    let fields;
    if (login) {
      const grant = open("grant", body.code);
      if (!grant || !hex(body.verifier, 64) || digest(body.verifier) !== grant.challenge) {
        return failure(res, 400, 14, "Sign-in expired. Please try again.");
      }
      fields = { token: grant.token };
    } else {
      fields = playbackFields(body);
      if (!fields) return failure(res, 400, 9, "Invalid playback event or session.");
    }
    fields.method = body.method;
    fields.api_key = process.env.LASTFM_API_KEY;
    // Last.fm requires its legacy method signature over the sorted, unencoded fields.
    const source = Object.keys(fields).sort().map(key => key + fields[key]).join("");
    fields.api_sig = createHash("md5").update(source + process.env.LASTFM_API_SECRET).digest("hex");
    fields.format = "json";
    const response = await fetch(process.env.LASTFM_API_URL, {
      method: "POST", body: new URLSearchParams(fields), redirect: "error",
      headers: { "User-Agent": "BitChord-iOS" }, signal: AbortSignal.timeout(10000),
    });
    if (response.status === 429) return failure(res, 429, 29, "Last.fm is busy. Please try again later.");
    const data = await response.json();
    if (data.error || !response.ok) {
      const status = response.status >= 500 ? 503 : 400;
      return failure(res, status, Number(data.error) || status, "Last.fm could not complete this request. Please try again.");
    }
    if (login) {
      if (!data.session?.name || !data.session?.key) return failure(res, 502, 8, "Invalid Last.fm response.");
      const key = sessionPrefix + seal("session", { key: data.session.key });
      return res.status(200).json({ session: { name: data.session.name, key } });
    }
    if (data.scrobbles?.["@attr"]?.ignored > 0 || data.nowplaying?.ignoredMessage?.code > 0) {
      return failure(res, 400, 6, "Last.fm ignored this playback event.");
    }
    return res.status(200).json({ ok: true });
  } catch (error) {
    console.error("Last.fm request failed", error.name);
    return failure(res, 503, 11, "Last.fm is temporarily unavailable.");
  }
}

module.exports = async function lastfm(req, res) {
  res.setHeader("Cache-Control", "private, no-store");
  res.setHeader("Referrer-Policy", "no-referrer");
  try {
    if (!["GET", "POST"].includes(req.method)) return res.status(405).end();
    const env = process.env;
    if (!env.LASTFM_API_KEY || !env.LASTFM_API_SECRET || !env.LASTFM_CALLBACK_URL ||
        !env.LASTFM_RETURN_URL || !env.LASTFM_AUTH_URL || !env.LASTFM_API_URL) {
      if (req.method === "GET" && env.LASTFM_RETURN_URL && hex(req.query.challenge, 64)) {
        const target = new URL(env.LASTFM_RETURN_URL);
        target.searchParams.set("error", "unavailable");
        return redirect(res, target);
      }
      return failure(res, 503, 11, "Last.fm sign-in is unavailable. Please try again later.");
    }
    const callback = new URL(env.LASTFM_CALLBACK_URL);
    if (callback.protocol !== "https:" || new URL(env.LASTFM_API_URL).protocol !== "https:" ||
        new URL(env.LASTFM_AUTH_URL).protocol !== "https:" || callback.host !== req.headers.host) {
      return failure(res, 400, 6, "Invalid service configuration.");
    }
    if (req.method === "GET") return browser(req, res, callback);
    return await submit(req, res);
  } catch (error) {
    console.error("Last.fm configuration unavailable", error.name);
    return failure(res, 503, 11, "Last.fm is temporarily unavailable.");
  }
};
