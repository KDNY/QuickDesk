# Commands for the POS

The support server can hand a command to the DialPOS app on a device that runs the Android app as a host. The app only
carries it. The POS checks the server's signature, the owner's switch, the employee's permissions and the store's approval, and
decides.

```
support server ──/v1/realtime/signal──► this app ──POST 127.0.0.1:8770/support/commands──► DialPOS
```

No remote session, access code or screen sharing is involved. The device only has to be online as a host.
Only a super admin of the server can send a command: in the admin page ([pos-command-center](pos-command-center.md)) or with
the API (`SignalingServer/docs/user-api-docs.md` §8.7). AI agents have their own way in, where a super admin approves every
change: [pos-mcp](pos-mcp.md).

## Where a command can go
On a Main POS the heartbeat (`POST /v1/devices/:id/heartbeat`) has one more field:

```json
"pos": { "restaurant_id": "…", "device_id": "…", "remote_commands": true }
```

- `device_id` is the POS's own id, not the support device id. Both ids go inside the signed command.
- `remote_commands` is true when the owner's switch on the POS is on and that DialPOS build can check signatures.
- No `pos` means that a command probably can't be delivered now: an older app, no or an older DialPOS, DialPOS not running or
  too slow to answer, or not a Main POS.

The server keeps the last `pos` it got, also while DialPOS is closed or the device is offline.

## Turning it on
The server signs with `POS_COMMAND_KEY` (a P-256 private key, DER in base64) and names the key `POS_COMMAND_KEY_ID`.
Without a key, commands are off. Make the key on the server, so it is never anywhere else, and never print it:

```sh
printf 'POS_COMMAND_KEY=%s\n' "$(openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -outform DER | base64 -w0)" >> .env
```

At start the server logs the public half as `k1=…`. It is not a secret. It goes into `support.command.keys` of the DialPOS
build; a tablet without it refuses every command. To change the key without a gap, first ship a DialPOS build with both
public keys, then change the key and its id on the server.

Whoever has the private key can send commands to every POS whose owner turned remote commands on. If it may have leaked,
make a new one and ship a DialPOS build without the old public key.

## What becomes of a command
| Status | Meaning |
|---|---|
| `PLANNED` | An AI agent asks for it. It is not sent before a super admin approves it, and ends after an hour without that |
| `QUEUED` | The POS does not have it. Sent as soon as the POS can be reached, in order |
| `SENT` | The POS may have it. How it ended is not known yet |
| `WAITING` | A manager of the store has to approve it on the tablet |
| `SUCCEEDED` | Done. For a dry run: it would work |
| `REJECTED` | Refused by the POS, or not sent; `error` says why. Nothing was changed |
| `CANCELLED`, `EXPIRED` | It never ran and never will |
| `UNKNOWN` | The tablet did not tell for 7 days. The command history on the tablet knows. For a dry run: no answer came |

A command waits 10 minutes for the POS unless the sender chooses another time, at most 60 minutes. A manager has until then,
and at most 10 minutes.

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
- **Ask first.** Before every `run` or `dry_run` the server asks for the `status` of that command. `NOT_FOUND` shows that it
  did not run yet, and its `tablet_time` shows the tablet's clock. More than 2 minutes wrong: the command is not sent. On a
  slow tablet, a request held back on the way could still start later.
- **Written down before it is sent**, as `SENT`. After a crash or a lost connection the server only asks.
- **Sent again only after `NOT_DELIVERED`**, and with the same `command_id`. The POS runs an id that succeeded only once.
- **`NOT_FOUND` is no proof** that a sent command didn't run while it is still valid: it may be waiting its turn on the POS. It is
  proof 30 seconds after `expires_at`, by the tablet's own clock.
- **A refusal of the question** (`OFF`, `EXPIRED`, …) says nothing about a command that was sent.
- **In order.** A command isn't sent while an earlier one for the same device is `QUEUED` or `SENT`. One that waits for a manager
  holds up nothing, and neither does one that is too old to start but whose end is still unknown.
- **Only the right device.** The command holds the restaurant and POS it was made for. If the device moved to another business
  or reports another POS, it is not sent.
- **Cancel and stop don't wait in the queue.** If the POS can't be reached, the server keeps trying. An emergency
  stop also cancels everything that is queued, and until the tablet confirms it, the server takes no new command for it. Only
  the POS's own `stopped` confirms it. `OFF` does not, and neither does pairing the tablet again.
- **A command that only reads** (a sales report) can be recorded `CANCELLED` or `EXPIRED` although the POS still finished reading:
  the POS checks for that only before it starts. Nothing in the store changes.
- A `pos_command_result` counts only from the host connection the command was sent on, and only for an `id` that is waiting.
  Everything a viewer sends gets the viewer's `client_id`; what isn't a JSON object is dropped.
- Answers, `error` codes and `pos` are not signed. Another app on the device could take port 8770 while DialPOS is not running,
  and then read a request sent at that time or give a false answer. It can't change a request, and one is valid only for minutes.
- Parameters and answers can name guests. They are encrypted in the database (`ACCESS_CODE_KEY`) and never logged. The audit log,
  which every admin of the server can read, keeps who, which AI agent, which restaurant and device, which action and how it ended.

## Rules for the app
- The app can't make or change a valid command: the signing key is only on the server.
- Only the server's own frames count. A viewer's frames reach the host too, so the app ignores a `pos_command` without the
  `session_id` of its connection. Never send that id to a viewer.
- The app does not log commands or answers.
