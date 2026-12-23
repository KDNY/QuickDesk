# QuickDesk Signaling Server v1 API

> Updated: 2026-05-12 (v1 refactor; aligned with `docs/dev/信令服务器API重构方案.md` §2.2)
> All routes are version-prefixed under `/v1`. Pre-refactor `/api/v1/*` endpoints are removed.

This document is the canonical client-facing reference for the SignalingServer
HTTP/WS surface. Server source of truth lives in
[`SignalingServer/cmd/signaling/main.go`](../cmd/signaling/main.go); the design
rationale for every decision is in
[`QuickDesk/docs/dev/信令服务器API重构方案.md`](../../docs/dev/信令服务器API重构方案.md).

---

## Table of contents

1. [Conventions](#1-conventions)
2. [Authentication layers](#2-authentication-layers)
3. [Public surface](#3-public-surface)
4. [Auth (register / login / refresh / password reset)](#4-auth)
5. [Current user (`/v1/me/*`)](#5-current-user-v1me)
6. [Devices (host / client side)](#6-devices)
7. [WebSockets](#7-websockets)
8. [Admin surface](#8-admin-surface)
9. [Error format](#9-error-format)
10. [Rate limits](#10-rate-limits)
11. [Realtime event types](#11-realtime-event-types)

---

## 1. Conventions

### 1.1 Wire format

- All requests and responses are `application/json` unless noted.
- All field names on the wire are **`snake_case`** (`device_id`, `access_code`,
  `last_seen_at`, `next_cursor`, `device_count`, `channel_type`, `date_from`,
  …). i18n dictionary keys and language-internal identifiers may keep their
  native casing — only fields that cross the network boundary are normalized.
- Timestamps are RFC 3339 / ISO 8601 with timezone (`2026-05-12T08:52:39Z`).
- All non-2xx responses are RFC 7807 problem details with
  `Content-Type: application/problem+json` (see [§9](#9-error-format)).

### 1.2 Envelopes

- **Single object**: bare object — `{"id": 1, …}`.
- **List**: cursor-paginated — `{"items": [...], "next_cursor": "..." | null, "total": 123?}`.
- **Errors**: RFC 7807 (see §9).

### 1.3 Pagination

List endpoints accept:

- `cursor` — opaque token from the previous response's `next_cursor`. Empty/absent
  means "first page".
- `limit` — page size (default 20, max 100).

Server returns `next_cursor: null` when the cursor reaches the end. Cursors are
order-sensitive: changing sort/filter parameters invalidates the cursor stack —
clients should reset.

### 1.4 Request ID

Every HTTP request gets an `X-Request-ID` header:

- Client may send `traceparent` / `X-Request-ID`; server propagates it.
- Server-generated ULIDs otherwise.
- Error responses echo it as `trace_id` for correlation.

---

## 2. Authentication layers

Three orthogonal layers:

| Layer | Credential | Where it goes | Lifetime |
|---|---|---|---|
| **Business** | `X-API-Key` (entered in the app's server settings) | All `/v1/*` HTTP requests | Until the key or its business is turned off |
| **Device identity** | `device_secret` (per-device, server-issued at provision time) | `Authorization: Bearer <device_secret>` (host-side device APIs only) | Permanent until rotation |
| **User identity** | `access_token` (short) + `refresh_token` (long) | `Authorization: Bearer <access_token>` (user APIs); refresh only at `POST /v1/auth/tokens:refresh` | access 2 h, refresh 30 d |

Notes:

- `X-API-Key` says which **business** a request belongs to (§8.6). Every account
  and device belongs to exactly one business. There is no way to run without a
  key: on first start the server gives the home business (id 1) the key from
  `API_KEY` or the old settings field, or no key at all if neither is set.
- A refused key is `403 FORBIDDEN` with an extra `reason`: `KEY_INVALID`,
  `KEY_OFF` or `BUSINESS_OFF`.
- A user `access_token` or `refresh_token` only works with a key of the
  account's own business (otherwise `401`). A `device_secret` with another
  business's key is `403 DEVICE_OTHER_BUSINESS`.
- A device of another business is answered like one that doesn't exist.
- WebSocket upgrades (`/v1/realtime/*`) are **not** subject to `X-API-Key`,
  because browsers can't attach custom headers to a WS handshake. They
  authenticate via first-frame auth (§7).
- `device_secret` and the user `access_token` are completely independent. An
  unbound device can connect host signaling without any user; a logged-in user
  can read their devices without any device's secret.
- **The web page has no key.** A request without `X-API-Key` from an `Origin`
  in the admin-configured `allowed_origins` counts as the business of the
  account that is signed in, if that business has `web_access`.
  - Without an account it can only sign in (`POST /v1/auth/sessions`) and
    refresh (`POST /v1/auth/tokens:refresh`); the rest is `401 TOKEN_EXPIRED`.
  - With one it can use `/v1/me/*`, `/v1/features`, `/v1/ice-config` and
    `access-code:verify`. Everything else is `403 FORBIDDEN` with `reason`
    `KEY_NEEDED`.
  - A business with `web_access` off (the default) is `403 FORBIDDEN` with
    `reason` `WEB_ACCESS_OFF`; a sign-in says so only after the right password.
  - Wrong passwords in 15 minutes: 5 per account and address, 20 per address,
    50 per account, then `429 TOO_MANY_ATTEMPTS`. The apps are not affected.

---

## 3. Public surface

### 3.1 `GET /health`

Liveness + readiness probe. Public, no auth.

```json
{
  "status": "ok",
  "version": "v2.10.0",
  "components": {
    "postgres": "ok",
    "redis": "ok"
  }
}
```

Returns `503` with `status: "degraded"` if any component is non-`ok`. The
`version` value comes from the `Version` ldflag (`go build -ldflags
"-X main.Version=$(git describe --tags --always)"`); defaults to `"dev"` when
unset.

Use as Kubernetes readiness/liveness probe directly.

### 3.2 `GET /v1/preset`

Returns the unified preset bundle (announcements, links, WebClient URL,
minimum native-client version). Consumed by `PresetManager` in Qt and by the
WebClient bootstrap.

```json
{
  "announcement": { "zh_CN": "...", "en_US": "..." },
  "links":        { "zh_CN": [...], "en_US": [...] },
  "webclient_url": "https://web.quickdesk.cc",
  "min_version":   "2.10"
}
```

### 3.3 `GET /v1/settings/public`

Subset of the runtime settings safe for unauthenticated clients (site name,
brand, login logo URL, registration enabled flag, etc.). Needs no API key.

### 3.4 `GET /v1/features`

Feature flag map. The nested `features` are the switches of the key's business,
for its own devices. When connecting to a device, use the `features` returned
by the verify call (§6.5) instead.

```json
{
  "sms_enabled":      true,
  "register_enabled": true,
  "features": {
    "remote_control":    true,   // false: view only
    "file_transfer":     true,
    "clipboard":         true,
    "ai_tools":          true,
    "session_recording": true,   // also enforced here: POST /v1/me/recordings → 403 FEATURE_OFF
    "devices_view":      true
  }
}
```

A switch only takes a feature away. It never turns on what is off on the device.

### 3.5 `POST /v1/verification-codes`

Single entrypoint for all SMS scenarios. The legacy `/api/v1/sms/send` route is
removed.

Request:

```json
{ "phone": "13800138000", "scene": "login" }
```

Valid `scene` values: `login`, `register`, `reset_password`, `bind_phone`.

Response:

```json
{ "request_id": "vc_01H...", "expires_at": "2026-05-12T08:57:39Z" }
```

Rate limits per phone (Redis `qd:sms:rate:{phone}`):

- 1 / minute
- 3 / 10 minutes
- 10 / 24 hours

---

## 4. Auth

All endpoints under `/v1/auth/*` are public (no user token required) but still
sit behind `X-API-Key`. A new account joins the key's business, and signing in
needs a key of the account's own business: with another one the answer is the
same as for a wrong password. Usernames, phones and emails are unique across all
businesses.

### 4.1 `POST /v1/auth/register`

Registers a new account and **automatically logs in** — the response carries
the same envelope as `/v1/auth/sessions` so the client doesn't need to
re-prompt for password.

Request:

```json
{
  "username":  "barry",
  "password":  "...",
  "phone":     "13800138000",
  "email":     "barry@example.com",
  "sms_code":  "123456"
}
```

`phone` / `email` / `sms_code` are optional unless the server requires phone
verification on register (see `/v1/features.register_enabled` semantics).

Response (200):

```json
{
  "user": {
    "id":         1,
    "username":   "barry",
    "phone":      "13800138000",
    "email":      "barry@example.com",
    "level":      "V1",
    "device_count": 0,
    "channel_type": "全球",
    "status":     true,
    "created_at": "2026-05-12T08:52:39Z",
    "updated_at": "2026-05-12T08:52:39Z"
  },
  "access_token":       "...",
  "access_expires_at":  "2026-05-12T10:52:39Z",
  "refresh_token":      "...",
  "refresh_expires_at": "2026-06-11T08:52:39Z"
}
```

### 4.2 `POST /v1/auth/sessions` — password login

```json
{ "identifier": "barry", "password": "..." }
```

`identifier` may be username, phone, or email. Response is identical to
`POST /v1/auth/register`.

An account of another business than the key is `401 INVALID_CREDENTIALS`. With the right
password it is `403 FORBIDDEN` with `reason` `ACCOUNT_OTHER_BUSINESS`, unless there were too many
wrong ones before.

### 4.3 `POST /v1/auth/sessions:sms` — SMS login

```json
{ "phone": "13800138000", "sms_code": "123456" }
```

Same response envelope.

### 4.4 `POST /v1/auth/tokens:refresh`

```json
{ "refresh_token": "..." }
```

Response:

```json
{
  "access_token":       "...",
  "access_expires_at":  "...",
  "refresh_token":      "...",
  "refresh_expires_at": "..."
}
```

**Rotation semantics**: the server invalidates the old refresh token
(Redis `GETDEL`) and issues a new one in the same family. Reusing a
previously rotated refresh token causes the entire family to be revoked and
returns `401 REFRESH_INVALID` — the leaked client must re-login. A key of
another business also gets `REFRESH_INVALID`, but does not use the token up.

Signing out, a password change or an admin "revoke sessions" also stops the
access tokens already handed out, not just the refresh tokens.

### 4.5 `POST /v1/auth/password-resets`

```json
{ "phone": "13800138000" }
```

Sends an SMS code (scene `reset_password`).

### 4.6 `POST /v1/auth/password-resets:confirm`

```json
{ "phone": "13800138000", "sms_code": "123456", "new_password": "..." }
```

On success, every existing session of the user is revoked (clients receive a
`session.revoked` realtime event and must clear local credentials).

---

## 5. Current user (`/v1/me/*`)

Requires `Authorization: Bearer <access_token>`. On `401 TOKEN_EXPIRED`,
clients must silently call `/v1/auth/tokens:refresh` and retry once; a second
401 means the session has ended and the client should clear local state and
return to the login flow.

### 5.1 Profile

| Method | Path | Body | Notes |
|---|---|---|---|
| `GET` | `/v1/me` | — | Returns the user object (same shape as `register`). |
| `PUT` | `/v1/me/password` | `{old_password, new_password}` | Revokes all of the user's sessions. |
| `PUT` | `/v1/me/username` | `{username}` | |
| `PUT` | `/v1/me/phone` | `{phone, sms_code}` | SMS verification required. |
| `PUT` | `/v1/me/email` | `{email}` | |

### 5.2 Sessions

| Method | Path | Notes |
|---|---|---|
| `GET` | `/v1/me/sessions` | Lists active sessions (`{id, user_agent, ip, last_seen_at, created_at}`). |
| `DELETE` | `/v1/me/sessions/current` | Logs out the current session. |
| `DELETE` | `/v1/me/sessions/:session_id` | Kicks another session. |

### 5.3 My devices

The unified envelope is `{items: [DeviceItem], next_cursor}`. Every
`DeviceItem` has the canonical shape:

```jsonc
{
  "device_id":   "176017615",
  "device_name": "Barry-PC",
  "restaurant_name": "PURE Thai Cookhouse", // typed by the account, else reported by the device; "" if neither
  "station_name":    "Main POS",            // typed by the account, else reported by the device; "" if neither
  "remark":      "office desktop",
  "online":      true,    // derived: hb && wsconn — never persisted
  "logged_in":   true,    // derived: logged_in_intent && online
  "access_code": "633732",
  "os":          "win",
  "os_version":  "11",
  "app_version": "2.10.0",
  "last_seen_at":"2026-05-12T08:52:39Z"
}
```

| Method | Path | Body | Notes |
|---|---|---|---|
| `GET` | `/v1/me/devices?cursor=&limit=` | — | Cursor-paginated list. |
| `POST` | `/v1/me/devices` | `{device_id, access_code?, keep_owner?}` | Bind / take-over. With `keep_owner: true` a device of another account is refused with 409 `CONFLICT` instead of taken over. `access_code` (the device's current code) is required unless `me` already owns the device. Idempotent — re-binding a device already owned by `me` is a 200 no-op. Take-over publishes `device.ownership.lost` to the previous owner. A customer's device (another business with `allow_support`) added by an account of the home business is not bound but saved for support, see §5.5. |
| `GET` | `/v1/me/devices/:device_id` | — | One-shot device detail. |
| `PATCH` | `/v1/me/devices/:device_id` | `{remark?, device_name?}` or `{restaurant_name?, station_name?}` | Partial update. The two names belong to the account: a heartbeat never overwrites them and `""` goes back to what the device reports. They also work for a device that is only in the account's favorites. Returns the names now shown; publishes `device.info.changed` (registered) or `favorite.updated` (favorite only). |
| `DELETE` | `/v1/me/devices/:device_id` | — | Unbind (clears `user_id` and `logged_in_intent`), forget the account's own names and remove its favorite for the device (`favorite.removed`). Connection history stays. Binding again needs the access code. |
| `DELETE` | `/v1/me/devices/:device_id/session` | — | Marks `logged_in_intent = false` without unbinding. Used by the Qt logout flow. |

### 5.4 Connections (history)

| Method | Path | Body |
|---|---|---|
| `GET` | `/v1/me/connections?cursor=&limit=&since=` | — |
| `POST` | `/v1/me/connections` | `{device_id, duration, status: "success"\|"failed", error_msg?}` |
| `GET` | `/v1/me/recordings?cursor=&limit=` | — |
| `POST` | `/v1/me/recordings` | `{device_id, device_name?, session_id?, status, format?, artifact_path?, artifact_url?, thumbnail_path?, duration_seconds?, size_bytes?, started_at?, ended_at?}` |
| `GET` | `/v1/me/recordings/:id` | — |
| `PATCH` | `/v1/me/recordings/:id` | `{status?, format?, artifact_path?, artifact_url?, thumbnail_path?, duration_seconds?, size_bytes?, ended_at?}` |
| `DELETE` | `/v1/me/recordings/:id` | Deletes the row **and the stored media/preview files** it points at. |
| `POST` | `/v1/me/recordings/:id/artifact` | Media bytes. `multipart/form-data` with a `file` part, or a raw body plus `?ext=.mp4\|.mkv\|.webm\|.h264\|.grf`. |
| `GET` | `/v1/me/recordings/:id/artifact` | Streams the stored media back. Owner only. |
| `POST` | `/v1/me/recordings/:id/artifact-ticket` | Mints `{url, expires_at}` for playback without an `Authorization` header. |
| `POST` | `/v1/me/recordings/:id/thumbnail` | Preview image (JPEG or PNG) for the recordings list. `multipart/form-data` with a `file` part, or a raw body plus `?ext=.jpg\|.jpeg\|.png`. |
| `GET` | `/v1/me/recordings/:id/thumbnail` | Streams the stored preview back. Owner only. |
| `POST` | `/v1/me/recordings/:id/thumbnail-ticket` | Mints `{url, expires_at}` for the preview, same rules as the artifact ticket. |

`session_recordings` is the control-plane index for remote-session media. The
recording engine owns the artifact and reports its metadata through
`POST /v1/me/recordings`. The bytes themselves are pushed with
`POST /v1/me/recordings/:id/artifact` and read back through the matching `GET`
route — there is deliberately **no static directory mount**, every download is
ownership-checked.

Signed playback links: `<video src>`, `window.open` and `<a download>` cannot
carry an `Authorization` header, so those two routes have ticket variants.
`POST .../artifact-ticket` and `POST .../thumbnail-ticket` return a URL of the
form `/v1/recordings/:id/artifact?t=...` (or `/thumbnail?t=...`) signed with
`RECORDING_URL_SECRET` (falling back to `API_KEY`), valid for
`RECORDING_TICKET_TTL_SECONDS` (default `600`). The two routes live outside the
API-key and user-auth groups because a top-level browser navigation carries
neither header; the ticket is the credential. Each ticket is scoped to one
media kind, so a playback link cannot be replayed against the preview route.

Upload behaviour worth knowing:

- the stored file name is derived from `(user_id, recording_id)` and a
  whitelisted extension (`.mp4 .m4v .mkv .webm .h264 .grf`); the uploaded
  filename never reaches the filesystem, so traversal is not possible;
- bytes are written to `<name>.part` and renamed, so a dropped upload cannot
  leave a half-written artifact under the real name;
- the upload sets `artifact_url` (server-relative), `size_bytes` and `format`,
  and flips `status` from `recording` to `completed`. A `failed` status is left
  alone so a client can still report failure;
- the size limit is `RECORDING_MAX_UPLOAD_MB` (default `2048`), and files live
  under `RECORDING_DIR` (default `data/recordings`).

Previews follow the same storage rules with a much smaller budget: the cap is
2 MiB (`min(2 MiB, RECORDING_MAX_UPLOAD_MB)`), the file is named
`thumb-<recording_id>.<ext>` next to the media, and only `.jpg`/`.jpeg`/`.png`
are accepted. Unlike an artifact, the bytes are **sniffed** (JPEG `FF D8 FF`,
PNG signature) and the declared extension must match them, because the
recordings list renders this image inline. A successful upload writes
`thumbnail_url` and removes any preview left under the other extension. Only
the relative URL is stored, so `thumbnail_url` is never an absolute host and
the value survives a redeploy behind a different name.

Status lifecycle: a client opens the row as `recording`, uploads the bytes, and
the server flips it to `completed` when they arrive. If the upload never lands the
client marks the row `failed`. If a client dies mid-capture the row is repaired by
the stale sweep below, so `recording` is never a terminal state.

Retention is opt-in: `RECORDING_RETENTION_DAYS` (default `0` = keep media
forever) deletes media files older than the window while **keeping the index
row**; `artifact_path`/`artifact_url`/`size_bytes` are cleared, so playback
stops being offered and the artifact route answers `404`. A stored preview is
deleted by the same pass and `thumbnail_path`/`thumbnail_url` are cleared with
it, so a purge never leaves an image orphaned on disk. `RECORDING_STALE_MINUTES`
(default `240`) is how long `recording` may stay open before it is marked
`failed`. Both passes run every `RECORDING_SWEEP_INTERVAL_MINUTES` (default `30`)
and can be triggered on demand through the admin endpoints below.

Deleting a recording (`DELETE /v1/me/recordings/:id` or the admin equivalent)
drops the media and the preview along with the row. The same pass also reaps
**orphan files** - stored files under `RECORDING_DIR` whose index row is gone,
for example because an unlink failed earlier - once they are more than an hour
old. Upload temporaries (`.part`) are never matched, so an in-flight upload
cannot be reaped.

### 5.5 Favorites

| Method | Path | Body |
|---|---|---|
| `GET` | `/v1/me/favorites` | — |
| `POST` | `/v1/me/favorites` | `{device_id, device_name?, access_password?}` |
| `PATCH` | `/v1/me/favorites/:device_id` | `{device_name?, access_password?}` |
| `DELETE` | `/v1/me/favorites/:device_id` | — |

`FavoriteItem` shape: `{device_id, device_name, access_password, created_at}`.
`access_password` is at most 32 characters and is encrypted in the database.

**Saved for support.** An account of the home business can add a device of a business with `allow_support`, here or with
`POST /v1/me/devices`. It needs the device's current access code once (`access_password` / `access_code`; same errors and
attempt limits as binding). The device becomes a favorite of that account and the customer stays the owner. The answer is
a `FavoriteItem` with `restaurant_name` and `station_name` filled in. From then on `access_password` is the device's
current code, and `favorite.updated` is published when the code changes. With `allow_support` off the code is no longer
given out and connecting is refused. For all other devices outside the account's business the answer is
`404 DEVICE_NOT_FOUND`.

The device is also in the account's `GET /v1/me/devices` and snapshot, with its live status and current code (`logged_in`
is true while it is online), and gets `device.bound`, `device.online.changed`, `device.access_code.changed` and
`device.unbound` like an owned one. `PATCH` changes the names for this account only. `DELETE /v1/me/devices/:device_id`
or removing the favorite takes it off both lists; the customer keeps the device.

---

## 6. Devices

These endpoints serve the **device side** (Chromium host, headless agents,
official Qt instances acting on behalf of the host). All require
`X-API-Key`; most additionally require `Authorization: Bearer <device_secret>`.

### 6.1 `POST /v1/devices:provision`

First-run provisioning. Allocates `(device_id, device_secret)` and persists
the secret hash.

Auth: `X-API-Key` only.

Request:

```json
{
  "device_uuid":  "01H...-deterministic-from-hardware",
  "os":           "win",
  "os_version":   "11",
  "app_version":  "2.10.0"
}
```

Response (200):

```json
{
  "device_id":     "176017615",
  "device_secret": "<plaintext, returned only here>",
  "device_uuid":   "01H...",
  "issued_at":     "2026-05-12T08:52:39Z"
}
```

Re-provisioning the same `device_uuid` is allowed and rotates the secret
(old secret becomes invalid). Owner / access-code / `logged_in_intent` are
preserved.

A new device joins the key's business. Refusals (both 403):
`DEVICE_LIMIT_REACHED`, and `DEVICE_OTHER_BUSINESS` when this `device_uuid`
belongs to another business; its secret then stays valid until a super admin
moves the device (§8.6).

### 6.2 `POST /v1/devices/:device_id/heartbeat`

Auth: `X-API-Key` + `Authorization: Bearer <device_secret>`.

Request (all fields optional):

```json
{ "app_version": "2.10.0", "os": "win", "stats": { "cpu": 12.5 },
  "restaurant_name": "PURE Thai Cookhouse", "station_name": "Main POS",
  "follows_features": true }
```

`restaurant_name` / `station_name` are stored on the device (max 128
characters) and kept while it is offline. Omitted or empty means "not
reported": the stored name stays.

`follows_features: true` says the app on the device obeys the feature switches
of its business (§8.6). The server remembers it; a device that never sent it is
marked "Needs app update" in the admin pages. One heartbeat with it is enough.

`pos` (Android, on a Main POS) says where a POS command can go: see
[pos-commands](../../docs/pos-commands.md). The last one is kept; admin device
items show it as `pos` (`null`: none reported).

Response:

```json
{
  "server_time":                "2026-05-12T08:52:39Z",
  "turn_config_version":        4,
  "suggested_heartbeat_interval_sec": 30
}
```

The server may set a `Retry-After: <n>` header to throttle the host. Clients
**must** honor it.

The host watches `turn_config_version` for changes; on bump, it re-fetches
`/v1/ice-config` (this is the only signal a host needs to pick up admin TURN
changes — see §2.19 of the design doc).

### 6.3 `POST /v1/devices/:device_id/signal-tokens`

Auth: `X-API-Key` + `Authorization: Bearer <device_secret>`.

Issues a one-shot `signal_token` valid for 300 seconds, used by the host to
authenticate its `/v1/realtime/signal` first frame. **Hosts must request a
fresh token before every WS connection — never cache.**

Response:

```json
{ "signal_token": "stk_01H...", "expires_at": "2026-05-12T08:57:39Z" }
```

### 6.4 `PUT /v1/devices/:device_id/access-code`

Auth: `X-API-Key` + `Authorization: Bearer <device_secret>`.

Reports the current plaintext access code. Issued by Qt (which receives the
`device_secret` over native-messaging from the Chromium host at process
startup; held only in Qt process memory, never persisted).

Request:

```json
{ "access_code": "633732" }
```

Response: `204 No Content`. Server publishes `device.access_code.changed` to
the owning user's realtime events stream (the event payload **never** contains
the plaintext code — only a `changed` flag).

The code is at most 32 characters. It is encrypted in the database with
`ACCESS_CODE_KEY` and returned only to the account that owns the device; admin
endpoints do not return it.

### 6.5 `POST /v1/devices/:device_id/access-code:verify`

The **client-side** verify entrypoint. Used by the WebClient (browser) and Qt
to validate an access code and obtain a one-shot `signal_token`.

Auth: `X-API-Key`, **or** on the web page (`Origin` in `allowed_origins`) the
Bearer access token of an account whose business allows web sign-in (§2).

Request:

```json
{ "code": "633732" }
```

Response (200):

```json
{ "signal_token": "stk_01H...", "expires_at": "2026-05-12T08:53:39Z",
  "features": { "remote_control": true, "file_transfer": true, "clipboard": true,
                "ai_tools": true, "session_recording": true, "devices_view": true } }
```

`features` are the switches of the business that owns the device (§3.4). Apps
must follow them during the session.

A key reaches the devices of its own business. The home business also reaches
businesses that allow support.

Error path:

| HTTP | `code` | Meaning |
|---|---|---|
| `404` | `DEVICE_NOT_FOUND` | No such `device_id` registered, or not reachable with this key |
| `409` | `HOST_OFFLINE` | Device exists but is not online (no host hb + wsconn) |
| `403` | `INVALID_CODE` | Access code is wrong (counts toward rate-limit budget) |
| `403` | `TOO_MANY_ATTEMPTS` | Rate limit exceeded; honor the `Retry-After` header |

Rate limits (Redis `INCR`-based, 60-second windows):

- `(device_id, ip)` — 5 wrong attempts → 403 `TOO_MANY_ATTEMPTS`
- `ip` (any device) — 60 total attempts → 429
- `device_id` (any ip) — 30 wrong attempts → 403

### 6.6 `GET /v1/ice-config`

Returns the global ICE configuration. Auth: as §6.5 (hosts may
additionally present `Authorization: Bearer <device_secret>`).

```json
{
  "ice_servers": [
    { "urls": ["stun:stun.l.google.com:19302"] },
    { "urls": ["turn:turn.example.com:3478"], "username": "...", "credential": "..." }
  ],
  "turn_config_version": 4
}
```

---

## 7. WebSockets

Two long-lived endpoints. Both authenticate via **first-frame auth** because
browsers can't attach custom headers to WS upgrades.

Both endpoints `close(4401)` connections that don't send a valid auth frame
within 5 seconds of the upgrade.

### 7.1 `GET /v1/realtime/events` — user event stream

Used by Qt and the WebClient to receive snapshot + incremental updates for
my devices and favorites.

Handshake:

```
1. Client opens WS.
2. Client sends:   {"type":"auth", "access_token":"...", "since_rev": 4217?}
3. Server replies: {"type":"auth_ok", "server_rev": 4218}
4. Server immediately sends a snapshot OR (if `since_rev` is recent enough)
  replays missed events from Redis stream `qd:events:user:{user_id}`.
5. Server sends:  {"type":"bootstrap_done", "server_rev":4218}
```

Snapshot frame:

```json
{
  "type": "snapshot",
  "server_rev": 4218,
  "data": {
    "devices":   [DeviceItem, ...],
    "favorites": [FavoriteItem, ...]
  }
}
```

Clients must **replace** local state on snapshot — never merge. Subsequent
events with `device.*` / `favorite.*` types are patches and must be applied
in-place. Clients must apply snapshot/replay/events only when their
`server_rev` is newer than the last applied revision; stale frames are ignored.
Clients must not depend on HTTP `/v1/me/devices` responses to order or repair
realtime state, because HTTP and WS frames can arrive in either order.

If the gap is too large (Redis stream has been trimmed), the server replies
`{type:"snapshot_required"}` and then sends a fresh authoritative `snapshot`
on the same connection. Clients may also choose to reconnect without
`since_rev`, but they must remain compatible with the same-connection snapshot
path.

`session.revoked` events on this stream mean the user's session has been
terminated by an admin (or family rotation detected a leak). Clients should
clear local credentials and exit to login.

### 7.2 `GET /v1/realtime/signal` — SDP/ICE relay

Used by hosts and clients (browser / native) for WebRTC signaling.

Handshake:

```
1. Client/host opens WS.
2. First frame:
   {"type":"auth", "signal_token":"...", "role":"host"|"client",
    "device_id":"176017615", "client_id":"cli-..." }     // client_id for clients only
3. Server replies: {"type":"auth_ok", "session_id":"..."} on success.
4. SDP/ICE relay begins (existing jingle envelope reused).
```

Sending SDP/ICE before `auth_ok` causes the server to drop and close the
connection. `signal_token` is single-use — it is `GETDEL`'d at first-frame
auth and may not be re-presented on a different WS.

The server drops frames from a client that are not JSON objects, and puts the
client's own `client_id` on the rest. A host also gets `pos_command` frames
from the server itself: see [pos-commands](../../docs/pos-commands.md).

A host that goes offline mid-session causes the server to push
`{"type":"error", "code":"PEER_DISCONNECTED"}` to all bound clients and close
their WS. The client should record a `connections` entry with
`status: "failed"`.

---

## 8. Admin surface

Mounted at `/v1/admin/*`. All endpoints require an admin access token. Plain
admins (`role: "admin"`) may only use `GET`, and not on settings or webhooks,
which hold secrets, or on POS commands, which can name guests. Everything else needs a super admin (`403 FORBIDDEN`). The
role is checked on every request, so a change takes effect at once.
The admin web SPA in [`SignalingServer/web/`](../web/) is the reference
consumer. Client implementers should consult the admin web source for exact
request shapes; this section documents only the route table.

### 8.1 Admin auth

| Method | Path | Body | Notes |
|---|---|---|---|
| `POST` | `/v1/admin/auth/sessions` | `{username, password, totp_code?}` | If account has 2FA enabled and `totp_code` is omitted, server returns `401 TOTP_REQUIRED` with `pre_token`. |
| `POST` | `/v1/admin/auth/sessions:totp` | `{pre_token, totp_code}` | Two-step completion. |
| `POST` | `/v1/admin/auth/tokens:refresh` | `{refresh_token}` | |
| `DELETE` | `/v1/admin/auth/sessions/current` | — | |

### 8.2 Admin accounts (CRUD over admins themselves)

| Method | Path |
|---|---|
| `GET` | `/v1/admin/admins` |
| `POST` | `/v1/admin/admins` |
| `GET` | `/v1/admin/admins/:id` |
| `PATCH` | `/v1/admin/admins/:id` |
| `DELETE` | `/v1/admin/admins/:id` |
| `POST` | `/v1/admin/admins/me/2fa/setup` |
| `POST` | `/v1/admin/admins/me/2fa/verify` |
| `DELETE` | `/v1/admin/admins/me/2fa` |

Nobody can delete, turn off or downgrade their own login, so one active super
admin always remains (`409 CONFLICT`).

### 8.3 App accounts

| Method | Path | Notes |
|---|---|---|
| `GET` | `/v1/admin/users` | Filters: `channel_type`, `status`, `level`, `search`, `business_id`. Items carry `business_id`. |
| `POST` | `/v1/admin/users` | `business_id` is optional (default: the home business). |
| `POST` | `/v1/admin/users:batch` | `{ids: [...], op: "enable"\|"disable"\|"delete"\|"set_level"}` |
| `GET` | `/v1/admin/users/:id` | |
| `GET` | `/v1/admin/users/:id/details` | Includes bound devices + active sessions. |
| `PATCH` | `/v1/admin/users/:id` | |
| `DELETE` | `/v1/admin/users/:id` | Cascades: `UPDATE devices SET user_id=NULL, logged_in_intent=false WHERE user_id=?`. |
| `POST` | `/v1/admin/users/:id/sessions:revoke` | Kicks every session of that user. |
| `PATCH` | `/v1/admin/users/:id/device-count` | `{deviceCount: N}` (kept camelCase for backward compat — the only such field). |

### 8.4 Devices

| Method | Path | Notes |
|---|---|---|
| `GET` | `/v1/admin/devices` | Items include `restaurant_name` / `station_name` as the owner sees them; `search` matches them too. `os`, `online` (`true`/`false`), `business_id` and `has_pos=true` (devices that reported a Main POS) filter the list. `follows_features: false` marks a device whose app does not obey the switches of its business yet. |
| `POST` | `/v1/admin/devices:batch` | `{ids: [...], op: "delete"\|"assign_group"\|"remove_group"}` |
| `GET` | `/v1/admin/devices/:device_id` | |
| `DELETE` | `/v1/admin/devices/:device_id` | Hard delete. |
| `POST` | `/v1/admin/devices/:device_id/unbind` | Force-unbind, keep device record. |
| `POST` | `/v1/admin/devices/:device_id/secret:rotate` | Invalidates `device_secret`; host re-provisions on next 401. |

### 8.5 Bindings / groups / stats / audit / preset / settings / webhooks

| Method | Path |
|---|---|
| `GET` | `/v1/admin/device-bindings` |
| `GET` `POST` `PATCH` `DELETE` | `/v1/admin/groups[/:id]` |
| `GET` `POST` `DELETE` | `/v1/admin/groups/:id/devices` |
| `GET` | `/v1/admin/stats` |
| `GET` | `/v1/admin/system/status` |
| `GET` | `/v1/admin/connections` |
| `GET` | `/v1/admin/activity` |
| `GET` | `/v1/admin/trends?range=24h\|7d\|30d` |
| `GET` | `/v1/admin/audit-logs` (filters `date_from` / `date_to` / `q`) |
| `GET` `DELETE` | `/v1/admin/recordings[/:id]` (list filters `user_id` / `device_id` / `status` / `q`; delete writes audit action `recording.delete`) |
| `GET` | `/v1/admin/recordings/:id/artifact` (cross-user download; audit action `recording.download`) |
| `GET` | `/v1/admin/recordings/:id/thumbnail` (cross-user preview; audit action `recording.thumbnail.download`) |
| `GET` | `/v1/admin/recordings:storage` — `{artifact_count, total_bytes, retention_days, stale_after_minutes}` |
| `POST` | `/v1/admin/recordings:sweep` — runs the stale + retention + orphan pass now; returns `{stale_marked_failed, artifacts_purged, bytes_freed, orphans_removed}` and audits `recording.sweep` |
| `GET` `PUT` | `/v1/admin/preset` |
| `GET` `PUT` | `/v1/admin/settings` |
| `GET` `POST` `PATCH` `DELETE` | `/v1/admin/webhooks[/:id]` |
| `POST` | `/v1/admin/webhooks/:id/test` |

> **Why `webhooks/:id/test` and not `webhooks/:id:test`** — gin's httprouter
> cannot register a literal suffix on a wildcard segment. The AIP-136-style
> `:test` would silently fail to register. Sub-resource form is RESTful and
> consistent with what gin can express. See §6 W1 in the design doc for the
> historical record. All other "colon action" endpoints (`sessions:sms`,
> `tokens:refresh`, `users:batch`, `secret:rotate`, …) have a
> literal segment before the colon and work fine. The `2fa/setup` and
> `2fa/verify` endpoints are exceptions — they use sub-resource form because
> `2fa:setup` vs `2fa:verify` would be two competing wildcards on the same
> segment (same issue as `webhooks/:id:test`).

### 8.6 Businesses

| Method | Path | Notes |
|---|---|---|
| `GET` | `/v1/admin/businesses` | `{items, can_email}`; each has `devices`, `accounts` and `last_activity` besides the fields below. |
| `POST` | `/v1/admin/businesses` | `{name, device_limit?, allow_support?, web_access?, <switches>?}`. Left out: no limit, everything on except `web_access`. Returns `{business, key}`. |
| `PATCH` | `/v1/admin/businesses/:id` | Same fields plus `status`. Left out: unchanged; `device_limit: null` removes the limit. `status: false` refuses its keys, signs its accounts out and drops its devices. |
| `DELETE` | `/v1/admin/businesses/:id` | Body `{name}` must repeat the name (`400 NAME_MISMATCH`), and the business must be off (`409 CONFLICT`). Removes its keys, accounts, devices and recordings for good. |
| `GET` `POST` | `/v1/admin/businesses/:id/keys` | `POST {label}` returns `{item, key}`. |
| `PATCH` | `/v1/admin/businesses/:id/keys/:key_id` | `{label?, status?}` |
| `POST` | `/v1/admin/businesses/:id/key-emails` | `{key, email}` emails a key that was just made to the business, as a QR code and as text. `409 EMAIL_OFF` while `can_email` is false (`RESEND_API_KEY` and `EMAIL_FROM` in `.env`), `424 EMAIL_FAILED` with Resend's reason. The audit log keeps the address, never the key. |
| `POST` | `/v1/admin/devices/:device_id/business` | `{business_id}` moves a device. It leaves its account, goes offline, and returns once a key of the new business is entered on it. Both apps keep their `device_uuid` when the key changes; an Android app older than the business switches makes a new one per key and comes back as a new device. |

```jsonc
{
  "id": 2, "name": "Noodle Bar", "status": true,
  "device_limit": 10,          // null: no limit
  "allow_support": true,       // the home business may connect to its devices
  "web_access": false,         // its accounts may sign in on the web page, without a key
  "remote_control": true, "file_transfer": true, "clipboard": true,
  "ai_tools": true, "session_recording": true, "devices_view": true,
  "created_at": "...", "updated_at": "..."
}
```

`key` is returned only when it is made. The server stores its SHA-256 and the
last 4 characters. Business 1 is the home business: it can be renamed, but not
turned off or deleted.

Where a switch takes effect. A switch only takes away: it never turns on what
is off on the device itself.

| Switch | Enforced by |
|---|---|
| `remote_control`, `file_transfer`, `clipboard` | The technician's app, from the `features` of `access-code:verify`. It asks again every 5 minutes during a session. |
| `ai_tools` | The device, from `GET /v1/features` (at start and every 1 to 5 minutes); the technician's app refuses them too. |
| `session_recording` | The server. The apps only hide the button. |
| `devices_view` | The technician's app: its own Devices view follows the switches of its own business, each device those of the business that owns it. |

When a key or business is turned off, the device ends the running session
within a minute or so and the technician's app within 5 minutes; the server
refuses new ones at once.

Known limit: the remote engine of the Windows app copies text between a
support computer and a Windows device by itself, and has no option to stop it.
There the `clipboard` switch only covers the clipboard functions of the app and
its API.

---

### 8.7 POS commands

Commands for the DialPOS Main POS on a device. Super admins only, reading
included. How they work, and what each `status` means:
[pos-commands](../../docs/pos-commands.md).

| Method | Path | Notes |
|---|---|---|
| `GET` | `/v1/admin/devices/:device_id/pos-catalog` | Asks the POS which commands it knows: `{restaurant_id, stopped, commands: [{action, title, group, changes_data, store_approval, parameters}]}`. |
| `POST` | `/v1/admin/devices/:device_id/pos-commands` | `{action, parameters?, dry_run?, command_id?, agent?, expires_in?}`. `202` with the command, still `QUEUED`; ask for it to see how it ends. |
| `POST` | `/v1/admin/devices/:device_id/pos-stop` | Emergency stop: cancels what is queued, and the POS refuses every command until an admin of the restaurant turns commands on again at the tablet. `{stopped: true}`; `424 POS_NO_ANSWER` when the POS has not confirmed it yet: the server keeps trying, and takes no new commands for the device until it has (`pos.stopping` in device items). |
| `GET` | `/v1/admin/pos-commands` | The history, newest first, without `answer`. Filters: `business_id`, `device_id`, `status`, `agent_key_id`. |
| `GET` | `/v1/admin/pos-commands/:command_id` | |
| `POST` | `/v1/admin/pos-commands/:command_id/approve` | Sends a `PLANNED` command of an AI agent, exactly as it was planned; it then has 10 minutes. Read its `parameters` first; `message` and `answer` are those of its dry run. `409 CONFLICT` when it is not waiting for approval (any more). |
| `POST` | `/v1/admin/pos-commands/:command_id/cancel` | Returns the command. Not `final` yet: the POS has not confirmed it, and the server keeps trying. `409 CONFLICT` when it has already ended, or is a dry run that was sent. |
| `GET` | `/v1/admin/pos-agent-keys` | The keys of AI agents ([pos-mcp](../../docs/pos-mcp.md)), newest first: `{items: [{id, name, last4, admin, business_id, device_id, restaurant_id, created_at, expires_at, last_used_at, revoked_at}]}`. |
| `POST` | `/v1/admin/pos-agent-keys` | `{device_id, name, expires_days?}`: a key for the Main POS on this device. `name`: up to 40 characters, the agent as the records and the tablet show it. 1 to 365 days, default 90. `201` with the row above and `key`, this once. |
| `POST` | `/v1/admin/pos-agent-keys/:key_id/revoke` | For good. Also cancels the plans made with it. |
| `GET` | `/v1/admin/pos-chats` | The conversations of the [Command Center](../../docs/pos-command-center.md), newest first. Filter: `device_id`. `ai` next to `items` names the AI, `""` when there is none. Items have `first_question` in place of `questions` and `commands`. |
| `POST` | `/v1/admin/pos-chats` | `{device_id, question}` starts one. `202` with the conversation; ask for it until its last question is not `RUNNING`. |
| `GET` | `/v1/admin/pos-chats/:chat_id` | `{id, device_id, business_id, restaurant_id, admin, admin_id, created_at, closes_at, questions, commands}` |
| `POST` | `/v1/admin/pos-chats/:chat_id/questions` | `{question}`, `202` with the question. `403 FORBIDDEN` for anybody but the person who started it, `409 CONFLICT` while the last question is worked on or when the conversation has ended. |

- `command_id`: 8 to 100 characters, made by the server when left out. Send the
  same id and command again after a lost answer: you get the command that is
  already there. The same id with another command is `409 CONFLICT`.
- `expires_in`: seconds the command may wait, 60 to 3600 (default 600).
- `agent`: the AI agent that wrote it, for the records.
- `409 FEATURE_OFF`: no signing key on this server, the owner's switch on the
  POS is off, or the business is off. `409 NO_POS`: the device has not reported
  a Main POS. `409 CONFLICT`: a stop is not confirmed yet. `429`: 20 commands are already open for this device.

```jsonc
{
  "id": 12, "command_id": "6b1f…", "business_id": 2, "device_id": "176017615",
  "restaurant_id": "…", "action": "menu.set_price", "dry_run": false,
  "title": "Change an item's price", "changes_data": true, "store_approval": false,
  "warnings": null,              // of the POS, from its answer
  "parameters": { … }, "requested_by": "admin", "agent": "", "agent_key_id": 0,
  "approved_by": "", "approved_at": null,   // of a command an AI agent planned
  "status": "SUCCEEDED", "final": true, "error": "", "message": "…",
  "answer": { … },               // the POS's own answer, null until there is one
  "cancel_requested_by": "",
  "created_at": "…", "expires_at": "…", "finished_at": "…"   // null while open
}
```

A question of a conversation:

```jsonc
{
  "id": 7, "question": "…", "answer": "…",
  "status": "DONE",              // RUNNING, DONE, FAILED
  "problem": "",                 // why it failed
  "steps": [{ "tool": "update_item_price", "command_id": "…" }],   // or "problem" in place of "command_id"
  "ai": "OpenAI gpt-6.2-sol", "input_tokens": 11462, "output_tokens": 80,
  "created_at": "…", "finished_at": "…"
}
```

## 9. Error format

Every non-2xx response is RFC 7807 problem-details with
`Content-Type: application/problem+json`:

```json
{
  "type":     "https://quickdesk.io/problems/device-not-found",
  "title":    "Device not found",
  "status":   404,
  "detail":   "Device 176017615 is not registered",
  "instance": "/v1/me/devices/176017615",
  "code":     "DEVICE_NOT_FOUND",
  "trace_id": "01H..."
}
```

Common `code` values:

| Code | HTTP | When |
|---|---|---|
| `INVALID_REQUEST` | 400 | Body / query validation failed |
| `UNAUTHORIZED` | 401 | Missing or malformed auth |
| `TOKEN_EXPIRED` | 401 | `access_token` expired — try refresh once |
| `TOKEN_INVALID` | 401 | `access_token` revoked or never existed |
| `REFRESH_INVALID` | 401 | `refresh_token` expired / leaked / replayed |
| `TOTP_REQUIRED` | 401 | Admin login needs second factor |
| `FORBIDDEN` | 403 | Authenticated but not allowed |
| `DEVICE_OTHER_BUSINESS` | 403 | The device belongs to another business than the key |
| `DEVICE_LIMIT_REACHED` | 403 / 409 | The business has no room for another device |
| `FEATURE_OFF` | 403 / 409 | The business has this feature turned off; 409: POS commands are off (§8.7) |
| `INVALID_CODE` | 403 | Wrong access code (counts toward rate budget) |
| `TOO_MANY_ATTEMPTS` | 403 | Rate limit hit; see `Retry-After` |
| `DEVICE_NOT_FOUND` | 404 | No such `device_id` |
| `NOT_FOUND` | 404 | Resource not found |
| `CONFLICT` | 409 | Generic conflict |
| `HOST_OFFLINE` | 409 | Verify reached an offline host |
| `NO_POS` | 409 | The device has not reported a DialPOS Main POS |
| `POS_NO_ANSWER` | 424 | The POS could not be reached, or gave no usable answer |
| `RATE_LIMITED` | 429 | IP-level rate limit |
| `INTERNAL` | 500 | Server bug — file an issue with `trace_id` |
| `UNAVAILABLE` | 503 | Component degraded; see `/health` |

Clients must read both `status` and `code`. Display `detail` to the user when
no localized i18n key matches `code`.

---

## 10. Rate limits

| Surface | Window | Quota |
|---|---|---|
| `POST /v1/verification-codes` per phone | 1 min / 10 min / 24 h | 1 / 3 / 10 |
| `POST /v1/devices/:id/access-code:verify` per `(device, ip)` (errors only) | 60 s | 5 |
| same per `ip` (any device) | 60 s | 60 |
| same per `device_id` (errors only, any ip) | 60 s | 30 |
| `POST /v1/devices/:id/heartbeat` per device | min interval | 1 s |
| `POST /v1/devices/:id/signal-tokens` per device | min interval | 1 s |

Hits return `403 TOO_MANY_ATTEMPTS` or `429 RATE_LIMITED` with `Retry-After`.

---

## 11. Realtime event types

Pushed over `/v1/realtime/events` to the owning user. Event payloads never
include access-code plaintext, `device_secret`, or `refresh_token`.

| `type` | When | Payload sketch |
|---|---|---|
| `device.online.changed` | hb-TTL expiry or wsconn DEL → `online` flips | `{device_id, online, logged_in}`, plus `last_seen_at` when going offline |
| `device.info.changed` | heartbeat reported a new restaurant / station name, or the owner edited one | `{device_id, restaurant_name, station_name}` |
| `device.session.updated` | `logged_in_intent` flipped (bind / clear-session) | `{device_id, online, logged_in}` |
| `device.access_code.changed` | host reported a new code | `{device_id, changed: true}` (no plaintext) |
| `device.bound` / `device.added` | new device for this user | `{device_id}` (clients fetch detail once if not present) |
| `device.ownership.lost` | another account took over this device | `{device_id}` |
| `device.unbound` | unbound by user or admin | `{device_id}` |
| `device.remark.changed` / `device.display_name.changed` | `PATCH /v1/me/devices/:id` | `{device_id, remark?, device_name?}` |
| `favorite.added` / `favorite.updated` / `favorite.removed` | favorites mutated | `{device_id, ...}` |
| `recording.created` | `POST /v1/me/recordings` | `{recording_id, device_id, session_id, status, format}` |
| `recording.updated` | `PATCH /v1/me/recordings/:id` | `{recording_id, device_id, session_id, status}` |
| `recording.deleted` | `DELETE /v1/me/recordings/:id` | `{recording_id}` |
| `session.revoked` | this user's session was killed | `{reason?}`, for example `password_changed` or `business_off` |
| `device.secret.rotated` | admin rotated `device_secret` (sent to host owner) | `{device_id}` (host should re-provision on next 401) |

Event envelope (always present):

```json
{
  "id":         "evt_01HXY...",
  "type":       "device.session.updated",
  "ts":         "2026-05-12T08:52:39Z",
  "server_rev": 4218,
  "data":       { ... }
}
```

`server_rev` increments per published event and supports the resume protocol
(§7.1).

---

## Appendix: removed pre-refactor routes

For migration awareness only. Do not call these on a v1 server — they 404.

```
/api/v1/user/register                  →  /v1/auth/register
/api/v1/user/login                     →  /v1/auth/sessions
/api/v1/user/login-sms                 →  /v1/auth/sessions:sms
/api/v1/user/logout                    →  DELETE /v1/me/sessions/current
/api/v1/user/reset-password            →  /v1/auth/password-resets[:confirm]
/api/v1/user/me                        →  /v1/me
/api/v1/user/devices                   →  /v1/me/devices
/api/v1/user/devices/unbind            →  DELETE /v1/me/devices/:id
/api/v1/user/devices/auto-bind         →  POST /v1/me/devices
/api/v1/user/devices/record            →  POST /v1/me/connections
/api/v1/user/devices/logs              →  GET /v1/me/connections
/api/v1/user/favorites                 →  /v1/me/favorites
/api/v1/devices/register               →  /v1/devices:provision
/api/v1/devices/:id/status             →  derived from realtime events
/api/v1/auth/verify                    →  /v1/devices/:id/access-code:verify
/api/v1/ice-config                     →  /v1/ice-config
/api/v1/sms/send                       →  /v1/verification-codes
/signal/:device_id                     →  /v1/realtime/signal (first-frame auth)
/host/:device_id                       →  /v1/realtime/signal
/client/:device_id/:access_code        →  /v1/realtime/signal (after :verify)
/api/v1/user/sync?token=               →  /v1/realtime/events (first-frame auth)
```
