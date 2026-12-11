# witness

witness starts the applications it is given and records what they do: their runs, their output, the steps they report, and mirrors of
the files they write. It sends all of it, as events, to whoever connects to its WebSocket, and keeps it in a journal.

It also has a window for working through a **work** — steps done in several terminals in an order that otherwise lives in a person's
head: `witness tui` shows the steps of a work file and switches to the terminal each step happens in ([docs/work.md](docs/work.md)).

It is the recording side of a set of local tools (the [mict](https://github.com/Crux-xurC/mict) distribution): tezcatl's activity panels
show what witness sends. witness also runs on its own; nothing in it depends on tezcatl.

What it is not: it does not interpret what it mirrors or prints, it does not pass input to the applications (they are operated through
their own ways in), it does not decide policies (isolation, network) and it does not restart what ended. See [docs/scope.md](docs/scope.md).

## Run

```sh
nix run github:Crux-xurC/witness -- start                 # $XDG_CONFIG_HOME/witness/applications.json
nix run github:Crux-xurC/witness -- start --config FILE --port 4500
nix run github:Crux-xurC/witness -- check --config FILE   # what the configuration says, and what is wrong in it
nix run github:Crux-xurC/witness -- tui [WORK]            # the flow window (tmux on PATH; docs/work.md)
nix run github:Crux-xurC/witness -- locate WORK          # the steps and how to show each target, for a window of yours
nix run github:Crux-xurC/witness -- pane WORK TARGET     # one target's terminal by itself (docs/work.md "Panes")
```

SIGTERM stops witness and every process group it started.

## Configuration

```json
{
  "port": 4500,
  "journal": "~/.local/state/witness/journal",
  "keep_days": 7,
  "applications": [
    {"name": "builder", "command": ["make", "watch"], "cwd": "~/project", "env": {"V": "1"}, "adapter": "none"}
  ],
  "mirrors": [
    {"name": "results", "source": "builder", "path": "~/project/out/results.jsonl", "format": "jsonl",
     "interval_ms": 1000, "max_rows": 5000}
  ],
  "works": ["~/works/work_lean.json"]
}
```

| Key | Default | Meaning |
|---|---|---|
| `port` | 4500 | The WebSocket's port on 127.0.0.1 |
| `journal` | `$XDG_STATE_HOME/witness/journal` | The journal's directory (one witness a directory) |
| `keep_days` | 7 | Journal files older than this are deleted when witness starts |
| `applications[].name` | — | Letters, digits, `_`, `.`, `-`; the events' `source` |
| `applications[].command` | — | The program and its arguments (looked up on `PATH` when the program has no `/`) |
| `applications[].cwd` | the configuration's directory | Where it runs |
| `applications[].env` | `{}` | Added to witness's environment |
| `applications[].adapter` | `none` | `ndjson`: the application may report steps on its stdout ([protocol](docs/protocol.md#events-from-a-tool)) |
| `mirrors[].name`, `source` | — | The mirror's address is `matrix:<source>/<name>` |
| `mirrors[].path` | — | The file, read only |
| `mirrors[].format` | `jsonl` | `jsonl`, `json` or `lines` |
| `mirrors[].interval_ms` | 1000 | How often the file is looked at (at least 100) |
| `mirrors[].max_rows` | 5000 | Rows kept; older ones are left out and counted as `truncated` |
| `mirrors[].ansi` | — | `"strip"` (`lines` only): escape sequences and control characters taken out, as from a terminal |
| `works` | `[]` | Work files a client may ask witness to watch, by name ([docs/work.md](docs/work.md)). Their applications and mirrors run only while a work is open |

Relative paths are taken from the configuration file's directory. A bad application or mirror is reported and left out; the rest runs. The applications and mirrors at the top run all the time; a
work's run while it is open.

## With tezcatl

tezcatl's relay connects to witness as to any JSON-RPC server on a WebSocket: add `"witness"` to tezcatl's `backends.json` and write
`witness.json` beside it:

```json
{".": {"mode": "connect", "host": "127.0.0.1", "port": 4500}}
```

Pages then use the relay's `/witness`.

## Develop

```sh
nix develop            # elixir, the Hex packages, and a `witness` function running this checkout
test/run.sh
```

`bin/witness` is the command: `witness tui` attaches to tmux from the shell (the BEAM's children get no terminal), everything else
goes to `main.exs`. Not a Mix project: `main.exs` loads `lib/*.exs` and `lib/tui/*.exs` (the same convention as tezcatl and Xipe Totec). The Hex packages (cowboy, erlexec, gun) come
from `nix/relay-packages.nix`. The dev shell has tmux for the tests of `witness tui`.

The protocol is [docs/protocol.md](docs/protocol.md).
