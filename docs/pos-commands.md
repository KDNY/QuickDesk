# Commands for the POS

The support server can hand a command to the DialPOS app on a device that runs the Android app as a host. The app only
carries it. The POS checks the server's signature, the owner's switch, the employee's permissions and the store's approval, and
decides.

```
support server ──/v1/realtime/signal──► this app ──POST 127.0.0.1:8770/support/commands──► DialPOS
```

The server doesn't send commands yet. No remote session, access code or screen sharing is involved. The
device only has to be online as a host.

## Where a command can go
On a Main POS the heartbeat (`POST /v1/devices/:id/heartbeat`) has one more field:

```json
"pos": { "restaurant_id": "…", "device_id": "…", "remote_commands": true }
```

- `device_id` is the POS's own id, not the support device id. Both ids go inside the signed command.
- `remote_commands` is true when the owner's switch on the POS is on and that DialPOS build can check signatures.
- No `pos` means that a command probably can't be delivered now: an older app, no or an older DialPOS, DialPOS not running or
  too slow to answer, or not a Main POS.

## Frames on the host's signaling connection

Server to host:

```json
{ "type": "pos_command", "session_id": "sig_…", "id": "d-1", "body": "<the signed request, as text>" }
```

Host to server, one of:

```json
{ "type": "pos_command_result", "id": "d-1", "body": "<the POS's answer, as text>" }
{ "type": "pos_command_result", "id": "d-1", "error": "NOT_DELIVERED" }
```

`session_id` is the one the server gave this host in `auth_ok`. `id` names one delivery and must be random. It is not
the `command_id`, which is inside the signed request.

| `error` | Meaning | What the server does |
|---|---|---|
| `NOT_DELIVERED` | The POS did not get it: not running, too old for commands, or the request is over 128 KB. It did not run | May send the same signed request again while it is valid |
| `NO_ANSWER` | No usable answer within 30 seconds. It may have run, or still be running | Asks with a `status` request |
| `ANSWER_TOO_BIG` | The answer is over 256 KB. It may have run | Asks with a `status` request |

No frame at all (the connection dropped, or an older app) means the same as `NO_ANSWER`.

## Rules for the server
- Send a command again only with the same `command_id`. The POS runs an id that succeeded only once; a new id is a new command.
- `NOT_FOUND` from a `status` request is no proof that nothing ran while the request is still valid: the command may be waiting
  its turn on the POS. Ask again after `expires_at`.
- Take a `pos_command_result` only from the host connection that the command was sent on, and only for an `id` that is waiting.
  A viewer must not be able to send one.
- Answers, `error` codes and `pos` are not signed. Another app on the device could take port 8770 while DialPOS is not running,
  and then read a request sent at that time or give a false answer. It can't change a request, and one is valid only for minutes.

## Rules for the app
- The app can't make or change a valid command: the signing key is only on the server.
- Only the server's own frames count. A viewer's frames reach the host too, so the app ignores a `pos_command` without the
  `session_id` of its connection. Never send that id to a viewer.
- The app does not log commands or answers.
