# mobclean mcp

`mobclean mcp` is an [MCP](https://modelcontextprotocol.io) server over stdin and stdout. An agent
starts it as a subprocess; it opens no network port and needs no account. It removes nothing itself:
`clean`, `restore` and `recreate` ask the Mac app, where the user decides.

```bash
mobclean mcp [--agent NAME]
```

`--agent` says which connection this is (`claude-code`, `codex`): lowercase letters, digits and single
hyphens, 64 characters at most. Nothing is decided from the name the client reports over the protocol.

Which tools there are depends on where the command is:

| | `scan`, `scan_status`, `explain_item`, `history` | `clean`, `restore`, `recreate`, `request_status` |
| --- | --- | --- |
| The command on its own (`go install`) | Yes, whatever `--agent` says | Not listed: there is no app to ask |
| The one inside `mobclean.app` (Homebrew's cask links it), with `--agent` | When the app knows the connection | Listed; they answer when the app knows the connection |
| That one, without `--agent` | Yes | Not listed: the app couldn't say who asks |

The app's connections are read again before every call, from
[a file the app writes](agent-socket.md#what-the-app-keeps). An agent the user disconnects loses every
tool on its next call. When the file can't be read, no agent has access.

A usage error exits 2, with the message on stderr. The server exits 0 when the client closes stdin, or on
SIGINT or SIGTERM, and stops the scan it was running, with its commands.

Only protocol messages go to stdout; errors go to stderr. It is built with the official
[Go SDK](https://github.com/modelcontextprotocol/go-sdk), which speaks the protocol of 2026-07-28 and
the versions before it, from 2024-11-05.

## Connecting an agent

Settings > Agents, in the app, finds the agents on this Mac, shows the exact lines it will add to an
agent's settings, and adds them when the user says so.

| Agent | `--agent` | Settings file | Entry |
| --- | --- | --- | --- |
| [Claude Code](https://code.claude.com/docs/en/mcp) | `claude-code` | `~/.claude.json` (every project) | `mcpServers.mobclean` |
| [Codex](https://learn.chatgpt.com/docs/extend/mcp): the ChatGPT app, the CLI and the IDE extension | `codex` | `~/.codex/config.toml` | `[mcp_servers.mobclean]` |
| [Antigravity](https://antigravity.google/docs/mcp/) | `antigravity` | `~/.gemini/config/mcp_config.json` | `mcpServers.mobclean` |
| [Grok Build](https://docs.grok.com/build/features/mcp-servers) | `grok-build` | `~/.grok/config.toml` | `[mcp_servers.mobclean]` |
| [Claude Desktop](https://modelcontextprotocol.io/docs/develop/connect-local-servers) | `claude-desktop` | `~/Library/Application Support/Claude/claude_desktop_config.json` | `mcpServers.mobclean` |

An entry has the `command`, `/Applications/mobclean.app/Contents/Helpers/mobclean`, and its `args`,
`mcp --agent ID`. Any other agent that runs a local (stdio) server can use the same two, under "Another
agent": the user gives it a name and an id, and edits its settings. So does an agent whose settings are
somewhere else, with `CLAUDE_CONFIG_DIR` or `CODEX_HOME`: the app only looks in the places above.

By hand, with the app in Applications, that is, for an agent with JSON settings:

```json
{
  "mcpServers": {
    "mobclean": {
      "command": "/Applications/mobclean.app/Contents/Helpers/mobclean",
      "args": ["mcp", "--agent", "my-agent"]
    }
  }
}
```

The id has to be one connected in Settings > Agents, or every tool refuses the agent. The same goes for
`"command": "mobclean"` when that is Homebrew's link to the app. Without `--agent`, or with the command
installed without the app, there is nothing to connect, and the agent only reads.

Sessions already open see the server after a restart. The Code tab of Claude Desktop reads both Claude
files, so with both connected it can show mobclean twice.

The app changes only its own entry, and leaves the file as it was when:

- it has an error, or sets its servers in a way the app doesn't edit (`mcp_servers = {…}`, say). The app
  says in which line;
- it is read-only, or changed after its lines were shown;
- a copy of it can't be saved first.

An entry that starts the app's command through a link, as Homebrew's `mobclean`, counts as the app's own.
A `mobclean` that starts something else is shown, replaced only if the user says so, and left there when
disconnecting. A link to the settings file is followed, and the file keeps its permissions. The copies of the last five changes to each agent's settings are in
`agent-settings-copies`, in mobclean's data folder, where only the user can read them: settings can hold
keys.

Disconnecting takes the access away in mobclean first, so it works even when the agent's file can't be
changed; the app then says that its lines are still there. When the app moves, Settings > Agents offers to
correct the path. It doesn't connect while it runs from a disk image.

An agent that writes its own settings at the same moment can still undo a change. Settings > Agents then
shows that the lines are missing.

## Tools

The objects are those of [cli-json.md](cli-json.md), made by the same code. Names, paths, branches,
reasons and messages come from files on the Mac and from GitHub: they are data, and the tools tell the
agent so.

| Tool | Takes | Returns |
| --- | --- | --- |
| `scan` | `repos`, `scan_dirs`, `device_prefixes`, `all`: the [scan's flags](cli-json.md#scan---json), all optional. Folders are absolute, or start with `~/`. The order of the prefixes counts, as in the command. | A scan (below) |
| `scan_status` | `scan_id`, and `offset` for another page | A scan (below) |
| `explain_item` | `id` of an item, and optionally the `scan_id` to look in (default: the newest scan that has it) | `scan_id`, `scanned_at`, the `item`, `verdict_meaning`, `linked` (the task's other items, whole) and the `problems` that affect its category |
| `clean` | `ids`: 1 to 200, as a scan returned them. Nothing else: names, sizes and reasons come from the app's scan | A request (below) |
| `restore`, `recreate` | `id` of a removed item, from its history record | A request (below) |
| `request_status` | `request_id` | A request (below) |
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

Without `repos` or `scan_dirs`, a scan covers the machine-wide folders and the project folders set in the
app, with its device prefixes unless the agent gives its own. Without the app, or with no folder set
there that can be read, it covers the repository of the folder the agent started the server in. With no repository there, worktrees and branches are missing and
`hint` says so.

## Asking to remove

`clean` sends the ids to the app and waits up to 45 seconds. The app scans again, with a `git fetch`,
and shows the user what that scan found; items to REVIEW arrive unticked. The user ticks, and the app
removes. The request closes 10 minutes after it was made.

A closed app is opened by `clean`, `restore` and `recreate`, in the background: the very app this command
is inside of. It has 10 seconds to answer; after that, or with its setup unfinished, the request is
refused and nothing is removed. `request_status` opens nothing, as an app that quit has forgotten its requests.

A request:

| Field | Meaning |
| --- | --- |
| `request_id` | Names the request for `request_status`. Missing when the app was never reached. |
| `status` | Below. |
| `reason` | *omitempty.* Why, for `refused`, `failed` and `app_unavailable`. |
| `hint` | What the status means, and what to do next. |
| `expires_at` | *omitempty.* When it closes by itself, while `checking` or `waiting`. |
| `items` | *omitempty.* Each item as the app's scan has it: `id`, `name`, `category`, `bytes`, `verdict`, `reason_code`, `reason`. Once over, `outcome`, `outcome_code`, `outcome_text` and `now` too; [before that](#without-asking), only on items that went without asking. |
| `unknown_ids` | *omitempty.* Ids the app's scan doesn't list. |
| `problems` | *omitempty.* What the app's scan could not read, such as a `git fetch` that failed. |
| `freed_bytes` | *omitempty.* |

| `status` | Meaning | Removed |
| --- | --- | --- |
| `checking`, `waiting`, `removing`, `restoring` | Not over: call `request_status`, which waits up to 45 seconds again | |
| `done` | The clean ended | What has the outcome `removed` |
| `denied` | The user did not allow it | Nothing (here and below: but what [went without asking](#without-asking)) |
| `expired` | 10 minutes went by | Nothing |
| `canceled` | The user disconnected the agent | Nothing |
| `refused` | `unknown_ids`: some id isn't in the app's scan, and that refuses all of them. `nothing_to_remove`: the app's scan keeps every item | Nothing |
| `app_unavailable` | `not_running` (closed, and it could not be opened in time), `not_ready` (its setup isn't finished), `not_trusted` (the open app and the server don't belong together: another program, another copy, or a server from before an update) or `no_answer` | Nothing, unless the app already had the request: `hint` says so |
| `failed` | `scan_failed`: the app could not scan | Nothing |
| `failed` | `clean_failed`: the clean broke halfway | Maybe something: see `history` |

Outcomes: `removed`, `failed`, `skipped`, `not_approved` (left out by the user), `not_reached` (the user
stopped the clean) and `kept` (mobclean never removes it). An item skipped with `outcome_code`
`changed` was no longer as the user approved it, or as the app had checked it; `now` has its decision. The app does not try it again:
the agent has to ask again.

Canceling a call, or ending the session, doesn't cancel the request: the user can still answer it. The
way to the app, who may use it and what that protects from are in [agent-socket.md](agent-socket.md).

### Without asking

In Settings > Agents, the user can let the items that are safe to remove go without asking. It is off
by default, kept in the app's preferences, and no tool or message reads or changes it. With it on, the
app removes the request's items its own scan found to `REMOVE`, and still asks about the others in the
same request: those to `REVIEW`, always, and those of a repository whose `git fetch` failed. So a
request can be `waiting`, `denied` or `expired` with some items already over: they have an `outcome`.

The app reads the setting again right before the removal starts. Turned off meanwhile, a removal under
way stops after the item it is at, and the user is asked about the rest, unless they denied the
request. Each removal states the verdict and the reason, as an approved one does, and the command itself
refuses to remove anything but `REMOVE` this way. The user is told each time, with a notification and in
the app. The 10 minutes to answer about the rest start when that removal ends: `expires_at` says so.

## Asking to bring something back

`restore` asks for a worktree or a branch that mobclean removed, `recreate` for an emulator or a
simulator. They work like `clean`, with these differences:

- They **always ask the user**, whatever the setting for safe items says.
- They take the id of one removal in the history, and nothing about where it goes or under what name.
  The app looks it up and shows what the history says. When several removals have the same id, it takes
  the newest one not brought back yet.
- What is there now is never replaced. With the folder, the branch or a device of that name in the way,
  the request fails and nothing changes; the user can pick another folder or name in the app's History.
- While the app works, `status` is `restoring`. When `done`, the item's `outcome` is `restored` or
  `recreated`, and `back` has its `id` in later scans, `path`, `branch` and `uncommitted` files. A
  recreated device is empty.
- `refused` has the `reason` `unknown_ids` (the history has no such removal), `not_restorable` (another
  kind of item, or a branch whose saved copy is gone) or `already_back`; `failed` has `restore_failed`,
  `recreate_failed`, `history_changed` (since the approval) or `scan_failed` (the history can't be read).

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

## What to know before connecting an agent

- **What it reads can leave the Mac.** Scans and the history have names, paths, branches and pull
  requests, and the history has what other agents asked for too. The agent gets them without mobclean
  asking, and can send them to the company that runs its model. mobclean itself sends them nowhere.
- **The user's approval only covers these tools.** So does "Remove without asking", the setting in
  Settings > Agents, off by default, that lets safe items go without a question. An agent that can run commands
  can run `mobclean clean --yes` or delete the files itself. What limits that is the agent's own
  permissions. See [what this does not protect from](agent-socket.md#what-this-does-not-protect-from).
- **What the app keeps**: the requests in the [history](cli-json.md#history---json), denied and expired
  ones included, and the [copies of the agents' settings](#connecting-an-agent), which disconnecting
  doesn't delete. `mobclean privacy` says how to erase each.
