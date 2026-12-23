# Command Center

A page of the admin site (`/admin/#/command-center`, super admins only). Pick a restaurant and write what you want in plain
words. The AI looks things up in the POS and answers, or makes a plan. A plan runs when you press **Approve**.

```
question ──► AI (OpenAI) ──► tools of pos-mcp ──► POS
                                   │
                                   └─► plan ──► a super admin approves ──► POS ──► manager's PIN, for open orders
```

The AI has the tools of an outside agent and nothing else ([pos-mcp](pos-mcp.md)): it can read, test and plan. It can't
approve, choose another restaurant, or use the emergency stop, and there is no tool for a payment.

## The page
| Tab | What it is for |
|---|---|
| Ask | A conversation about one restaurant. A plan shows the real values and what the POS said to them, not the AI's words |
| Approvals | Every plan that waits, for all restaurants, also those of agents with an MCP key |
| History | Every command: who asked, with which agent, who approved, and how it ended |

**Emergency stop** cancels what is waiting and makes the POS of that restaurant refuse every command until an admin of the
restaurant turns them on again at the tablet.

**Read the values of a plan before you approve it.** The AI can misunderstand you, and names or notes in the POS can mislead it.
Characters that can't be seen are shown as `\u{…}`; a plan with one of them is suspicious, unless it belongs to an emoji.

## Turning it on
Commands must work first ([pos-commands](pos-commands.md)). Without a key for the AI, Approvals and History still work.

1. Make an API key at <https://platform.openai.com>. The API is paid separately from a ChatGPT plan.
2. Set a monthly budget for that project in the OpenAI account. This server limits a single question, not the month.
3. Put the key into the `.env` of the server, as `OPENAI_API_KEY`. Not into a chat, an email or this repository.
4. Restart the server. It logs `Command Center: on, with OpenAI …`, and never the key.

`OPENAI_MODEL` chooses the model (default `gpt-6.2-sol`). A conversation can't go on with another model; start a new one.

## What goes to OpenAI
What you type, and what the POS answers to the AI: menu, orders, sales, and names and phone numbers of guests that are on an
order. The server asks OpenAI not to keep the responses for later use (`store: false`); OpenAI's own terms say how long it
keeps data for other reasons. Tell the restaurant about it before you use the page for them.

On this server, questions and answers are encrypted in the database (`ACCESS_CODE_KEY`) and are never logged. They are deleted
with the business.

## Who did what
| Where | What |
|---|---|
| The conversation | Who asked which question, when, which AI, every tool it used, every command |
| The command | `requested_by` (the person), `agent` (`Command Center`), `approved_by`, `cancel_requested_by`, the answer of the POS |
| Audit log | `pos_chat.ask` for each question, without its words, and an entry for each command, approval, cancellation and stop |
| The tablet | Its own command history, with the person and the agent |

Only the person who started a conversation can go on with it. Other super admins can read it and decide about its plans.

## Limits
| | |
|---|---|
| A question | 4000 characters, 12 answers of the AI, 20 tools, 5 minutes |
| One person | 3 questions at the same time |
| A conversation | 30 questions, 24 hours, about 600 KB |
| A plan | Ends after an hour without approval |
| All commands | The limits of a key in [pos-mcp](pos-mcp.md) |

A restart of the server ends a question that is being worked on; ask it again. Plans that were made stay.

## For developers
- `internal/service/ai_provider.go` has the interface `AIProvider` and the only provider, OpenAI's Responses API. Another
  company needs one more implementation and a setting; nothing else knows about OpenAI.
- `internal/service/pos_chat.go` runs the conversation. It is a row of `pos_agent_keys` with `chat`, whose secret nobody has, so
  every check of a key also counts here. `internal/service/pos_agent_tools.go` is shared with the MCP endpoint.
- `OPENAI_BASE_URL` is for tests. It must be `https://`, or `http://` on this machine.
