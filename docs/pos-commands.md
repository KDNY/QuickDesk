# Commands for the POS

The support server can hand a command to the DialPOS app on a device that runs the Android app as a host. The app only
carries it. The POS checks the server's signature, the owner's switch, the employee's permissions and the store's approval, and
decides.

```
support server ──/v1/realtime/signal──► this app ──POST 127.0.0.1:8770/support/commands──► DialPOS
```

No remote session, access code or screen sharing is involved. The device only has to be online as a host.

## Where a command can go
On a Main POS the heartbeat (`POST /v1/devices/:id/heartbeat`) has one more field:

```json
"pos": { "restaurant_id": "…", "device_id": "…", "remote_commands": true }
```

- `device_id` is the POS's own id, not the support device id. Both ids go inside the signed command.
- `remote_commands` is the owner's switch on the POS.
- No `pos` means that a command can't be delivered now: an older app, no DialPOS, DialPOS not running, or not a Main POS.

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

`session_id` is the one the server gave this host in `auth_ok`. `id` names one delivery. It is not the `command_id`, which is inside the signed request.

| `error` | Meaning | What the server does |
|---|---|---|
| `NOT_DELIVERED` | The POS did not get it: not running, too old for commands, or the request is over 128 KB. It did not run | May send it again while it is valid |
| `NO_ANSWER` | The POS got it but gave no answer within 30 seconds. It may have run | Asks with a `status` request |
| `ANSWER_TOO_BIG` | The answer is over 1 MB | Asks for less |

No frame at all (the connection dropped, or an older app) means the same as `NO_ANSWER`.

## Rules
- The app can't make or change a valid command: the signing key is only on the server.
- Only the server's own frames count. A viewer's frames reach the host too, so the app ignores a `pos_command` without the
  `session_id` of its connection. Never send that id to a viewer.
- The app does not log commands or answers.
- Another app on the device could listen on port 8770 while DialPOS is not running and read a request sent then. It can't change
  one, and a request is only valid for minutes. The server should send only to a device whose last heartbeat had `pos`.
- The server doesn't send commands yet.
