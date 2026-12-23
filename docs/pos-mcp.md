# DialPOS tools for AI agents (MCP)

The support server is also an MCP server: `https://<server>/v1/mcp`. An AI agent (Claude, an OpenAI client, or any other MCP
client) gets one tool for each command of the DialPOS POS. It is not the MCP bridge of the support app
([mcp-integration](mcp-integration.md)), which controls a remote screen. The [Command Center](pos-command-center.md) of the
admin page has an AI of its own with the same tools.

There is no tool for a shell, a database, a payment or the emergency stop.

## What an agent can do
| Tool | What happens |
|---|---|
| Reads: `find_order`, `get_order_details`, `get_tables`, `get_device_status`, `get_printer_status`, `get_daily_sales`, `get_item_sales` | Runs at once and answers with the result |
| Changes with `dry_run: true` | The POS tests the command. Nothing changes and nobody is asked |
| Changes | The POS tests the command. If it would work, the server makes a **plan** (`PLANNED`) |
| `get_command`, `cancel_command` | What became of a plan or command made with the same key; cancel it |

**A plan does nothing until a super admin approves it**, in the Command Center under Approvals
(`POST /v1/admin/pos-commands/:command_id/approve`). A key can't
approve. From then on it is a command like any other ([pos-commands](pos-commands.md)): it runs exactly as planned, the POS
checks it again, and a change to an open order also waits for a manager's PIN on the tablet. A plan that nobody approves
within an hour ends as `EXPIRED`. Asking again for the same change gives the same plan. Cancelling it, revoking the key, or an
emergency stop ends it.

A call waits up to 20 seconds for the POS. If the POS is not online, the agent is told at once and nothing stays in the queue.

## Keys
A super admin makes a key for one device ([user-api-docs](../SignalingServer/docs/user-api-docs.md) §8.7). It is shown once; the
server keeps only a hash. A key stops working at once when

- it is revoked, or too old (90 days unless chosen otherwise, at most 365);
- the administrator who made it is turned off, deleted or no longer a super admin;
- the device reports another POS or restaurant, or moves to another business.

Commands are recorded with the administrator as `requested_by` and the name of the key as `agent`; the tablet shows both.
Give every agent its own key; the name `Command Center` is taken. One key can make 60 calls a minute, and have 5 questions and 20 plans open.

**The admin IP whitelist does not apply to these keys.** Whoever has a key can read that restaurant's orders, guest names and
sales until it is revoked. Everything an agent reads goes to the company that runs the AI.

## Connecting
The key goes into the `Authorization` header, nowhere else. Keep it in an environment variable, not in a file that is shared.

Claude Code:

```sh
claude mcp add --transport http dialpos https://<server>/v1/mcp --header "Authorization: Bearer $DIALPOS_MCP_KEY"
```

Codex (`~/.codex/config.toml`):

```toml
[mcp_servers.dialpos]
url = "https://<server>/v1/mcp"
bearer_token_env_var = "DIALPOS_MCP_KEY"
```

The connectors on claude.ai and chatgpt.com need OAuth, which this server doesn't have.

## For developers
- `SignalingServer/internal/service/pos_tools.json` is the list of commands, in the form `list_commands` of the POS has. It is
  part of the server on purpose: the answers of a tablet are not signed, and `changes_data` decides whether a person has to
  approve. **`"changes_data": false` lets an agent run the command alone.** An action that isn't in the file counts as a change.
- The tools themselves are in `SignalingServer/internal/service/pos_agent_tools.go`, shared with the Command Center.
- After a change to the commands in DialPOS, compare the file with `GET /v1/admin/devices/:device_id/pos-catalog`. A tablet that
  doesn't know a command refuses it.
- The endpoint is stateless and answers in JSON. Requests from a web page of another origin are refused.
- In an answer, only `status` and `message` are the server's own words. `details`, `result` and `warnings` come from the POS and
  can hold what guests and staff typed. The agent is told that this is data. An agent can still be misled by it, which is why
  a person approves every change: read the parameters of a plan, not the agent's description of it.
