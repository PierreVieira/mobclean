# The socket between `mobclean mcp` and the app

How the [MCP server](mcp.md) asks the Mac app to remove something, or to bring it back. The command's side is
`internal/applink`. The examples in `app/Fixtures/agents/messages.json` are read by the tests of both
sides.

**No message approves anything.** A server can ask for items to be removed or brought back, by id, and ask how a
request is going. The app scans again, the user decides in the app, and the app runs `clean`. The user
can also decide beforehand, in the app's settings, that [safe items go without
asking](mcp.md#without-asking): no message says whether they did, or changes it. Bringing
something back always asks.

## The socket

`agents.sock` in mobclean's data folder: `~/Library/Application Support/mobclean`, or
`$MOBCLEAN_HOME`. The app creates it, with mode 0600. macOS limits the path to 103 bytes; with a
longer one the app can't listen, and the server answers `app_unavailable`.

One copy of the app listens at a time: the one that holds a lock (`flock`) on `agents.lock`, next to
it. The lock ends with the process, so after a crash the next app replaces the socket left behind.

When nobody listens, a server with a new request runs `open -g -a` with the path of the app it is
inside of and `--args --opened-for-agent`, and tries the socket again for 10 seconds in all. Whatever
answers is checked as usual. The argument only says why the app opened. `open` hands its environment on,
so it gets just the home, the user, the language and `$MOBCLEAN_HOME`, never the agent's.

## Messages

Each message is a JSON object on one line, ended by a newline. A call is at most 64 KiB long and a
reply 1 MiB. Times are RFC 3339 in UTC, with whole seconds. Fields a side doesn't know are ignored.

1. The app speaks first, once it has checked who is there:
   `{"v": 1, "type": "hello", "nonce": "…"}`
2. The server checks the app, and sends a call with the same `v` and `nonce`:
   `{"v": 1, "nonce": "…", "op": "clean", "connection": "claude-code", "ids": ["7f263ec25c13"]}`
3. The app answers with a `request` or an `error`:
   `{"v": 1, "type": "reply", "request": {"id": "req-…", "state": "checking", "expires_at": "…", "items": []}}`
4. The server can send another call, or hang up.

| `op` | Takes | Answers |
| --- | --- | --- |
| `clean` | `ids`, 1 to 200 ids of 12 hex characters | At once, with the new request; or with the one still open for the same connection and ids |
| `restore`, `recreate` | `id`, the 12 hex characters of a removal in the history | The same |
| `status` | `request_id`, `wait_ms` (60000 at most) | When the request is over, or `wait_ms` went by |

`connection` is the server's `--agent`. The app checks it on every call, and a server only sees the
requests of its own connection.

| `error.code` | Meaning |
| --- | --- |
| `bad_message` | Not a message, an unknown `op`, or a wrong field. The app hangs up after it |
| `too_large` | The line is too long. The app hangs up after it |
| `not_connected` | The app doesn't know this connection |
| `not_ready` | The app's setup isn't finished |
| `unknown_request` | No such request for this connection; the app forgets them when it quits |
| `too_many_requests` | Too many are open |

`request` has the fields of [the tools' result](mcp.md#asking-to-remove), with `op` for what was asked
(`clean`, `restore` or `recreate`), `state` for `status`,
`id` for `request_id`, and `message` with the text of a failure. `app_unavailable` is never a `state`:
the server says it when there is no answer.

Version 1 is the only one. The two programs ship together, so they differ only when a server started
before an update is still running; each side refuses another version.

## Who is at the other end

Each side reads the other's audit token from the socket (`LOCAL_PEERTOKEN`). It names one run of one
program, where a process id can be used again. Both check it when the connection starts and after each
message, and the user must be the same.

| | The server checks the app | The app checks the server |
| --- | --- | --- |
| Release (Developer ID) | Signed with Developer ID by the server's own team, as `io.github.pierrevieira.mobclean`, and the same code as the app around the server | Signed with Developer ID by the app's own team, as `io.github.pierrevieira.mobclean.cli` |
| Ad-hoc build | The same code as the app around the server | The same code as the app's `Contents/Helpers/mobclean` |

"The same code" compares code hashes (cdhash): the kernel's, of the code that is running, with the one
on disk. The command has no cgo, so it asks the kernel with `csops_audittoken` and gives the hash to
`/usr/bin/codesign`, with the rest of the requirement.

A build whose signature names no team counts as ad hoc. One signed with a team and no Developer ID
(Apple Development, say) is refused by both sides: build ad hoc, as the project does. The app hangs up without a word on a program it
refuses. That is what a server still running from before an update can get; its answer then asks the
user to restart the agent's session.

## What the app keeps

`agents.json`, in the same folder, with mode 0600. The app writes it; the server reads it before every
call, so it counts with the app closed too.

```json
{
  "version": 1,
  "connections": [{"id": "claude-code", "name": "Claude Code"}],
  "scan": {"folders": ["~/StudioProjects"], "device_prefixes": ["MyApp_"]}
}
```

`scan` has the app's project folders, for a scan that names none. Without the file there is no
connection. A damaged one, or one of another version, lets nobody in. Settings > Agents writes
`connections`; the copies it saves of the agents' own settings are in
[`agent-settings-copies`](mcp.md#connecting-an-agent), next to it.

## What this does not protect from

Another program of the same user. It can:

- start the real `mobclean mcp` and ask through it, under any connection's name. The user still has to
  approve in the app, which says it can't verify who is asking;
- add a connection to `agents.json`;
- change the app's preferences, "Remove without asking" included;
- run `mobclean clean --yes`, or delete the files.

The checks keep another program from posing as the app to the server, or as the server to the app.
They are no defense from code that already runs as the user.
