# witness protocol (schema 1)

What witness sends and accepts on its WebSocket. Everything a receiver (tezcatl's activity panels, or any other program) may rely on is
here; anything not written here may change.

## Transport

- A WebSocket server on `127.0.0.1:<port>` (default 4500, `"port"` in the configuration), path `/`.
- A handshake with no `Origin` header is accepted (tezcatl's relay and other local programs send none). One with an `Origin` is accepted
  only if it is listed in `WITNESS_ALLOWED_ORIGINS` (comma-separated, empty by default): a web page open in a browser on this machine
  could otherwise dial the socket. Browsers reach witness through tezcatl's relay, which checks their Origin itself.
- tezcatl connects to witness the way it connects to any JSON-RPC server over a WebSocket (tezcatl's `backends.json` and
  `witness.json`, `D-xipe-relay`); its pages use the relay's `/witness`. Several pages share the relay's one connection, so every
  frame witness sends reaches all of them.
- Frames are JSON-RPC 2.0 text frames.

## Events (witness → receivers)

Every event is a notification:

```json
{"jsonrpc": "2.0", "method": "witness/event", "params": { ...the event... }}
```

Fields every event has:

| Field | Type | Meaning |
|---|---|---|
| `schema` | integer | `1` |
| `sequence` | integer | Increases by one with every event. It carries on across restarts of witness (taken from the journal) |
| `time` | string | When witness made the event, UTC, ISO 8601 with milliseconds |
| `kind` | string | `running`, `completed`, `error`, `terminal`, `matrix`, `flow` |
| `source` | string | The application's or the mirror's source name from the configuration (`<work>.<name>` for a work's, docs/work.md); for `flow`, the work's name |
| `address` | string | See "Addresses". What activity panels match |

### Addresses

`<kind>:<source>/<path>` — `kind` as above, `source` and each segment of `path` made of `A-Z a-z 0-9 _ . -`, segments joined by `/`.
An address is made by witness from the configuration and from fields it checks; it is never text a tool printed for people. A tool can
name its own steps (see "Events from a tool") but never another source.

| kind | address |
|---|---|
| `running`, `completed`, `error` | `<kind>:<source>/<step>`. A managed process's own run has the step `process` |
| `terminal` | `terminal:<source>/<stream>` (`stdout`, `stderr`) |
| `matrix` | `matrix:<source>/<mirror name>` (a work's target's terminal: `matrix:<work>.<target>/pane`) |
| `flow` | `flow:<work>/<step>/<status>` |

### `running`, `completed`, `error`

A run: `running` starts it, exactly one `completed` or `error` with the same `run_id` ends it.

| Field | In | Meaning |
|---|---|---|
| `run_id` | all three | Unique within this witness's journal |
| `step` | all three | The step of the address |
| `exit_status` | `completed`, `error` of the step `process` | The process's exit status (`completed` only for 0) |
| `signal` | `error` | The signal that ended the process, if one did |
| `reason` | `error` | Why the run ended badly, for people: `exit status 3`, `the process ended before the step did`, `witness restarted` |

**Every run ends.** When a managed process ends, every run of its source still open ends with `error`
(`the process ended before the step did`), and then the process's own run. When witness starts, runs its journal shows open are ended
with `error` (`witness restarted`). A receiver never needs a timeout to stop showing something as running.

### `terminal`

What a managed process writes, as lines. Only lines that end with a newline are sent (a line still being written waits, and is sent
when the process ends). Lines are batched (at most every 100 ms, at most 200 lines an event); a line longer than 4096 characters is cut
and gets `…` at its end.

| Field | Meaning |
|---|---|
| `run_id` | The process's run |
| `stream` | `stdout` or `stderr` |
| `lines` | Strings, without their newlines |

witness never reads meaning into these lines (except a tool's events, below). It does not accept input for a process: a process is
operated through its own way in (tezcatl's `/xipe` for Xipe Totec, and so on).

### `matrix`

A **mirror** of a file a tool wrote: for viewing only, read only (witness never writes the file), and it may be dropped at any time.
It may fall behind the file or differ from it between two reads. **Never use a mirror as the input of a computation**: read the
tool's own file.

| Field | Meaning |
|---|---|
| `path` | The file mirrored |
| `format` | `jsonl` (a JSON value a line), `json` (one JSON document; a top-level array gives one row an element), `lines` (a string a line) |
| `op` | `reset` (the rows replace all the mirror's rows), `append` (the rows follow the last ones), `gone` (the file is missing or unreadable; no rows) |
| `rows` | The rows: JSON values for `jsonl` and `json`, strings for `lines`. A `jsonl` line that is not JSON comes as `{"witness_unparsed": "<the line>"}` |
| `mtime` | The file's modification time when it was read (ISO 8601) |
| `size` | Its size in bytes when it was read |
| `sha256` | The hex SHA-256 of the whole file (`reset` only) |
| `read_at` | When witness read it |
| `truncated` | How many leading rows were left out to keep the mirror within its `max_rows`; `0` if none |
| `reason` | `gone` only: why the file could not be read |

`append` is used for `jsonl` and `lines` when the file only grew; anything else (`json`, a file that shrank or was replaced) is a
`reset`. Only lines that end with a newline are read. The journal records that a mirror changed (`op`, `size`, `mtime`, how many rows),
not the rows.

### `flow`

A step of a work was given a status in `witness tui` (docs/work.md). Nothing is run or stopped by it; it records where a person is.

| Field | Meaning |
|---|---|
| `step` | The step's number |
| `status` | `todo`, `doing`, `done` or `stopped` |
| `target` | The step's target id (when the work file has the step) |

## Events from a tool

An application configured with `"adapter": "ndjson"` may write events of its own to its stdout, one JSON object a line:

```json
{"witness": 1, "kind": "running", "step": "eval", "run": "r1"}
{"witness": 1, "kind": "completed", "step": "eval", "run": "r1"}
{"witness": 1, "kind": "error", "step": "eval", "run": "r1", "reason": "..."}
```

`step` follows the segment rule of addresses (it may have `/`); `run` is the tool's own name for the run, mapped to a `run_id`. Only
objects with `"witness": 1` are events; every other line is terminal output. A line that claims to be an event but is not valid (an
unknown kind, a bad step, `completed` of an unknown run) is passed on as terminal output.

## Requests (receivers → witness)

JSON-RPC 2.0 requests. The response goes to every receiver of the relay's shared connection; a receiver keeps to its own `id`s.

| Method | Params | Result |
|---|---|---|
| `initialize` | anything | `{"name": "witness", "version": "<version>", "schema": 1}` |
| `snapshot` | none | The current state (below) |
| `work/open` | `{"name"}` | Starts watching the work of that name, if its file is in the configuration's `works` (docs/work.md): its applications and mirrors, and its targets' pane logs. `{"name", "opened", "problems"}` (`opened` false: it was open) |
| `work/close` | `{"name"}` | Stops what `work/open` started; its open runs end with `error` (`the work was closed`). `{"name", "closed"}` |
| `flow/status` | `{"work", "step", "status"}` | Publishes a `flow` event. The work must be open. `{}` |

The snapshot:

| Field | Meaning |
|---|---|
| `sequence` | The sequence of the last event in it; events with a greater one follow |
| `runs` | Open runs: their `running` events |
| `terminal` | The last 200 lines of each source and stream: `[{"source", "stream", "lines"}]` |
| `mirrors` | Every mirror as one `reset`-shaped `matrix` event (or `gone`), without `sequence` |
| `applications` | `[{"name", "mode", "state"}]`, `state` being `running`, `exited` or `failed` (could not start) |
| `flows` | The last `flow` event of each step of each work (kept across restarts, from the journal) |

A receiver that (re)connects asks for a snapshot and then applies the events that follow. Events between the snapshot and its response
may come twice; a receiver drops those whose `sequence` is not greater than the snapshot's.

## Errors

A request that is not JSON-RPC 2.0, or names another method, gets a JSON-RPC error (`-32700` parse error, `-32600` invalid request,
`-32601` no such method). A request about works with bad params, or a work not listed or not open, gets `-32602` with the reason.
