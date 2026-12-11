# Scope

What witness promises, what happens outside it, and what is planned. "Why" is given in one sentence each.

## Promised

- **Every event is numbered, timed, journaled and sent** to every connection, in one order. *One order lets a receiver apply a snapshot
  and then the events after it.*
- **Every run ends** with `completed` or `error`, including when the process dies and when witness restarts. *A receiver never needs a
  timeout to stop showing something as running.*
- **A mirror is read only** and only complete lines are read. *witness never changes what a tool wrote, and a line being written is
  not shown half.*
- **Addresses come from the configuration and checked fields**, never from text a tool printed for people; a tool names only its own
  steps. *Receivers can match addresses without parsing output, and one tool cannot speak for another.*
- **No input reaches an application** through witness. *witness is not a way into the applications; they keep their own.* `witness tui`
  switches terminals and never types into one; `/quit stop` runs a target's own stop command as a process of its own.
- **Only listed works can be opened, by name.** *A connection can never make witness run a file it names.*
- **The last status of each step is kept across restarts** (read from the journal into the snapshot's `flows`). *A picture of a
  flow shows where people are, also after witness restarted.*
- **A status is written into the work file whole and atomically, by one window at a time** (a lock; others are read only). *The file
  stays the one place a flow and where it is are written.*
- **A work is shown by `witness tui` or by panes (`witness pane`), never both**: each refuses while the other has it. *③ swaps
  panes inside its own session, and two terminals of one target would write one log.* (docs/work.md "Panes without the flow window")
- **SIGTERM ends witness and every process group it started** at once. *Poca stops it that way.*
- **A second witness on a port in use starts nothing** and leaves the journal alone. *A duplicate start must not end the first one's
  runs.*

## Outside the promises

- **A mirror may lag or differ from the file** between looks (a change within the same second that keeps the size is seen only at the
  next change; a `json` file is sent only once it parses). It is for viewing; never use it as an input — read the tool's file.
- **Output is not interpreted.** Lines that are not UTF-8 have the bad bytes replaced; lines longer than 4096 characters are cut.
- **An application's output when it is not a terminal** may differ from what a person sees in one (buffering, colours): witness gives
  it pipes, not a terminal.
- **Localhost only, no authentication** beyond the Origin rule (docs/protocol.md): any local program can connect and read everything
  witness records. Do not mirror secrets.
- **One journal directory per witness.** Two witnesses sharing one would end each other's runs at start.
- **The journal's days are UTC days.**
- **`witness tui` needs tmux** on `PATH`, and keeps its sessions on a tmux server of its own (`-L witness`). A target's terminal is a
  tmux pane: what a full-screen program draws there is mirrored as text lines with the escapes taken out, which may read oddly.
- **A work file is rewritten in witness tui's layout** when a status changes (keys in a fixed order, one line a step). An edit made in
  the same moment as a status change may be lost; the status change reads the file first.
- **A pane's log grows** while its work is open; it is removed at `/quit stop` and `/quit kill`. Panes (`witness pane`) have no `/quit`: their
  sessions are ended with tmux, and their logs stay.

## Planned

- `attach` mode: observe applications started elsewhere.
- Restart policies for applications (now an ended application stays `exited`).
- An adapter for Xipe Totec's JSON-RPC notifications (its runs and tables without a mirror of its files).
- Watching files (inotify) instead of looking at an interval.
- A terminal (pty) for applications that need one.
- Writing a work file with an AI (idea, crux, 2026-12-10). Most of a work's steps are a person's; what an AI would do is add or
  change a work file. Not a general JSON-editing MCP server (an agent edits files already; what it cannot tell is whether the work
  is right), but, in this order: a JSON Schema of the work file beside `docs/work.md` (the same check for a person, an editor and an
  AI); `witness check <work_file>` for a file not yet in `works` (today `check` reads the registered ones: their problems as now —
  targets referred to, the next steps of each status, `stop`'s ports — each with where and why), so that an AI writes, checks and
  fixes; an MCP entry (`work/validate`, `work/add` over the JSON-RPC witness already has) only when a client other than an agent
  with file tools needs it. Also: a CLI tool's install and first use written down as a work, so that it is documented in the form
  it is followed.
