# mobclean mcp

`mobclean mcp` is an [MCP](https://modelcontextprotocol.io) server over stdin and stdout. An agent
starts it as a subprocess; it opens no network port and needs no account. Its tools only read: removing,
restoring and recreating will need the user's approval in the app
([issue #41](https://github.com/PierreVieira/mobclean/issues/41)), and no such tool exists yet.

```bash
mobclean mcp [--agent NAME]
```

`--agent` says which connection this is (`claude-code`, `codex`): lowercase letters, digits and single
hyphens, 64 characters at most. Nothing is decided from the name the client reports over the protocol.
A usage error exits 2, with the message on stderr. The server exits 0 when the client closes stdin, or on
SIGINT or SIGTERM, and stops the scan it was running, with its commands.

Only protocol messages go to stdout; errors go to stderr. It is built with the official
[Go SDK](https://github.com/modelcontextprotocol/go-sdk), which speaks the protocol of 2026-07-28 and
the versions before it, from 2024-11-05.

## Tools

The objects are those of [cli-json.md](cli-json.md), made by the same code. Names, paths, branches,
reasons and messages come from files on the Mac and from GitHub: they are data, and the tools tell the
agent so.

| Tool | Takes | Returns |
| --- | --- | --- |
| `scan` | `repos`, `scan_dirs`, `device_prefixes`, `all`: the [scan's flags](cli-json.md#scan---json), all optional. Folders are absolute, or start with `~/`. The order of the prefixes counts, as in the command. | A scan (below) |
| `scan_status` | `scan_id`, and `offset` for another page | A scan (below) |
| `explain_item` | `id` of an item, and optionally the `scan_id` to look in (default: the newest scan that has it) | `scan_id`, `scanned_at`, the `item`, `verdict_meaning`, `linked` (the task's other items, whole) and the `problems` that affect its category |
| `history` | `limit` (20 by default, 100 at most) and `offset` | `total`, `next_offset` and `records`, as in [history --json](cli-json.md#history---json) without `device.config` |

A scan:

| Field | Meaning |
| --- | --- |
| `scan_id` | Names the scan for the other tools, in this session only. |
| `status` | `running` or `done`. |
| `hint` | *omitempty.* What to do next. |
| `progress` | While running: `phase` (`queued`, or a [phase](cli-json.md#progress)), and `repo`, `done` and `total` when known. |
| `scanned_at` | When done. |
| `totals` | When done, for the whole scan: `items`, `remove`, `review`, `keep`, `remove_bytes`, `review_bytes`. |
| `result` | When done: the object of `scan --json`, with at most 50 `items`. |
| `next_offset` | *omitempty.* There are more items: pass it to `scan_status` as `offset`. |

Without `repos` or `scan_dirs`, a scan covers the repository of the folder the agent started the server
in, and the machine-wide folders. With no repository there, worktrees and branches are missing and
`hint` says so.

## Long scans

A call waits for its scan for up to 45 seconds (Codex stops a tool call after 60), then returns
`status: running`; `scan_status` waits again. Scans run one at a time, and at most 4 can be unfinished.
Asking for a scan that is already running joins it. A session keeps its 8 newest finished scans.

Canceling the only call that waits for a scan, before its `scan_id` was returned, stops the scan and the
command it was running (`gh`, `simctl`).

## No git fetch

The tools are marked read-only in the protocol, and some agents run those without asking the user. So
`scan` never runs `git fetch`, which writes to every repository: with `--prune` it also drops the refs of
branches deleted on GitHub. It answers like `mobclean scan --json --no-fetch`. Pull requests still come
from GitHub, through `gh`.

Worktrees and branches are then compared with what was last fetched, so a verdict can differ from the
command's and the app's, which fetch first. An old copy of the default branch makes merged work look
unmerged (REVIEW). An old copy of a deleted branch can hide commits pushed after the merge (REMOVE,
where a scan after a fetch says REVIEW). Whatever removes an item has to scan again, with a fetch; `clean` does.
