// Vitals relay: keeps the newest copy of each planner item and tells
// connected devices when something changes. One Durable Object holds it all.
//
//   GET  /        is it running? (no key needed)
//   POST /sync    {since, items} -> {seq, items}   send and fetch changes
//   GET  /live    WebSocket: {"seq": n} on connect and after every change
//   GET  /kindle  what the desk display shows
//
// Every route but "/" needs "Authorization: Bearer <SYNC_KEY>".
import { DurableObject } from "cloudflare:workers";

const MAX_BODY = 4_000_000;
const MAX_ITEMS = 1000;
const MIN_KEY = 16;

const json = (body, status = 200) =>
  Response.json(body, { status, headers: { "Cache-Control": "no-store" } });

async function sameKey(a, b) {
  const hash = (s) => crypto.subtle.digest("SHA-256", new TextEncoder().encode(s));
  const [x, y] = await Promise.all([hash(a), hash(b)]);
  return crypto.subtle.timingSafeEqual(x, y);
}

export default {
  async fetch(request, env) {
    const { pathname } = new URL(request.url);
    const key = (env.SYNC_KEY ?? "").trim();
    const ready = key.length >= MIN_KEY;
    if (pathname === "/") {
      return new Response(
        ready
          ? "Vitals relay is running."
          : `Vitals relay is running, but SYNC_KEY is missing or shorter than ${MIN_KEY} characters.`,
      );
    }
    if (!ready) return json({ error: "SYNC_KEY is missing or too short" }, 503);
    const given = (request.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
    if (!(await sameKey(given, key))) return json({ error: "wrong key" }, 401);

    const route = { "/sync": "POST", "/live": "GET", "/kindle": "GET" }[pathname];
    if (!route) return json({ error: "not found" }, 404);
    if (request.method !== route) return json({ error: "method not allowed" }, 405);
    return env.PLAN.get(env.PLAN.idFromName("plan")).fetch(request);
  },
};

export class Plan extends DurableObject {
  constructor(ctx, env) {
    super(ctx, env);
    this.sql = ctx.storage.sql;
    // u: when the item was last edited (Unix seconds). v: its JSON, or null
    // once deleted. seq: order of arrival, so a device can ask "what's new?".
    this.sql.exec(`CREATE TABLE IF NOT EXISTS items
      (id TEXT PRIMARY KEY, u INTEGER NOT NULL, v TEXT, seq INTEGER NOT NULL)`);
    this.sql.exec("CREATE INDEX IF NOT EXISTS items_seq ON items (seq)");
  }

  get seq() {
    return this.sql.exec("SELECT COALESCE(MAX(seq), 0) AS n FROM items").one().n;
  }

  async fetch(request) {
    const { pathname } = new URL(request.url);
    if (pathname === "/live") return this.live(request);
    if (pathname === "/kindle") return this.kindle();
    return this.sync(request);
  }

  async sync(request) {
    const text = await request.text();
    if (text.length > MAX_BODY) return json({ error: "too large" }, 413);
    let body;
    try {
      body = JSON.parse(text);
    } catch {
      return json({ error: "not JSON" }, 400);
    }
    const items = body?.items ?? [];
    const valid = (i) =>
      typeof i?.id === "string" && i.id.length > 0 && i.id.length <= 1000 &&
      Number.isSafeInteger(i.u) && (i.v === null || typeof i.v === "string");
    if (!Array.isArray(items) || items.length > MAX_ITEMS || !items.every(valid)) {
      return json({ error: "bad items" }, 400);
    }

    // A device that has seen more than this relay holds was using an older
    // copy of it: send everything.
    let seq = this.seq;
    const since = Number.isSafeInteger(body.since) && body.since <= seq ? body.since : 0;
    const taken = new Set();
    this.ctx.storage.transactionSync(() => {
      for (const { id, u, v } of items) {
        const [old] = this.sql.exec("SELECT u, v FROM items WHERE id = ?", id);
        // The newest edit wins; on a tie, the one that arrives last.
        if (old && (old.u > u || (old.u === u && old.v === v))) continue;
        this.sql.exec("INSERT OR REPLACE INTO items (id, u, v, seq) VALUES (?, ?, ?, ?)", id, u, v, ++seq);
        taken.add(id);
      }
    });
    if (taken.size) this.announce(seq);

    const news = this.sql
      .exec("SELECT id, u, v FROM items WHERE seq > ? ORDER BY seq", since)
      .toArray()
      .filter((i) => !taken.has(i.id));
    return json({ seq, items: news });
  }

  live(request) {
    if (request.headers.get("Upgrade")?.toLowerCase() !== "websocket") {
      return json({ error: "WebSocket only" }, 426);
    }
    const [client, server] = Object.values(new WebSocketPair());
    // Hibernating sockets cost nothing while nobody is changing anything.
    this.ctx.acceptWebSocket(server);
    server.send(JSON.stringify({ seq: this.seq }));
    return new Response(null, { status: 101, webSocket: client });
  }

  announce(seq) {
    for (const socket of this.ctx.getWebSockets()) {
      try {
        socket.send(JSON.stringify({ seq }));
      } catch {
        // Already closing; that device catches up when it reconnects.
      }
    }
  }

  webSocketMessage() {}

  webSocketClose(socket, code) {
    try {
      socket.close(code === 1005 || code === 1006 ? 1000 : code);
    } catch {}
  }

  kindle() {
    const read = (id) => {
      const [row] = this.sql.exec("SELECT v FROM items WHERE id = ?", id);
      return row?.v ? JSON.parse(row.v) : null;
    };
    return json({ now: Math.floor(Date.now() / 1000), timer: read("timer")?.active ?? null, plan: read("feed") });
  }
}
