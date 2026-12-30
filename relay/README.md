# Vitals relay

A small Cloudflare Worker that keeps the Vitals planner and study timer the
same on every device, and feeds a desk display. It runs on the free plan.

[![Deploy to Cloudflare](https://deploy.workers.cloudflare.com/button)](https://deploy.workers.cloudflare.com/?url=https://github.com/Coriol1s/amgi/tree/vitals-relay/relay)

`SYNC_KEY` is a secret of your own, 16 characters or longer. Enter the same key
and the Worker's address in Vitals under Settings > Live Sync on each device.

| Route | What |
|---|---|
| `GET /` | Is it running? No key needed |
| `POST /sync` | `{since, items}` → `{seq, items}`: send and fetch changes |
| `GET /live` | WebSocket, `{"seq": n}` on connect and after every change |
| `GET /kindle` | The running timer and today's plan, for a desk display |

An item is `{id, u, v}`: `u` is when it was last edited (Unix seconds), `v` its
JSON, or null once deleted. The newest edit of an item wins. The app's half of
the rules is `AmgiFeatures/Sources/AppCore/Plan/LiveSync.swift`.

`npm install && npm test` runs it locally and checks it.
