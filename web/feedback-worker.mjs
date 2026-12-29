const origin = "https://wolfpunk25.github.io";
const error = (message, status) => json({ error: message }, status);

function json(body, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      "Cache-Control": "no-store",
      "Access-Control-Allow-Origin": origin,
      "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
      "Access-Control-Allow-Headers": "Content-Type",
      "Vary": "Origin"
    }
  });
}

async function list(request, db) {
  const before = new URL(request.url).searchParams.get("before");
  const cursor = before === null ? Number.MAX_SAFE_INTEGER : Number(before);
  if (!Number.isSafeInteger(cursor) || cursor < 1) return error("Invalid feedback cursor.", 400);
  const { results } = await db.prepare(
    "SELECT id, name, message, created_at FROM feedback WHERE id < ? ORDER BY id DESC LIMIT 31"
  ).bind(cursor).all();
  const entries = results.slice(0, 30);
  return json({ entries, next: results.length > 30 ? entries.at(-1).id : null });
}

async function post(request, db) {
  if (request.headers.get("Origin") !== origin) return error("Use the playtest Feedback tab to post.", 403);
  if (request.headers.get("Content-Type")?.split(";")[0] !== "application/json") {
    return error("Expected JSON.", 415);
  }
  const reader = request.body?.getReader();
  if (!reader) return error("Add a name and some feedback.", 400);
  const decoder = new TextDecoder();
  let raw = "", bytes = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    bytes += value.byteLength;
    if (bytes > 16384) {
      await reader.cancel();
      return error("Feedback is too long.", 413);
    }
    raw += decoder.decode(value, { stream: true });
  }
  raw += decoder.decode();
  let data;
  try { data = JSON.parse(raw); }
  catch { return error("Could not read your feedback.", 400); }
  const name = typeof data?.name === "string" ? data.name.trim() : "";
  const message = typeof data?.feedback === "string" ? data.feedback.trim() : "";
  if (!name || name.length > 60 || !message || message.length > 2500 || data.website) {
    return error("Enter a name of up to 60 characters and feedback of up to 2,500 characters.", 400);
  }

  const now = Date.now();
  // One atomic write checks for duplicates and caps bursts without storing IP addresses.
  const entry = await db.prepare(
    "INSERT INTO feedback (name, message, created_at) SELECT ?, ?, ? " +
    "WHERE (SELECT COUNT(*) FROM feedback WHERE created_at > ?) < 12 " +
    "AND NOT EXISTS (SELECT 1 FROM feedback WHERE name = ? AND message = ? AND created_at > ?) " +
    "RETURNING id, name, message, created_at"
  ).bind(name, message, now, now - 60000, name, message, now - 86400000).first();
  return entry ? json({ entry }, 201) : error("That feedback was already posted or the board is busy. Try again in a minute.", 429);
}

export default {
  async fetch(request, env) {
    if (new URL(request.url).pathname !== "/feedback") return error("Not found.", 404);
    if (request.method === "OPTIONS") return json({ ok: true });
    try {
      if (request.method === "GET") return await list(request, env.DB);
      if (request.method === "POST") return await post(request, env.DB);
      return error("Method not allowed.", 405);
    } catch (err) {
      console.error("Feedback storage error", err);
      return error("Feedback is temporarily unavailable. Please try again.", 503);
    }
  }
};
