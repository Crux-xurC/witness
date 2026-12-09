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
- **No input reaches an application** through witness. *witness is not a way into the applications; they keep their own.*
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

## Planned

- `attach` mode: observe applications started elsewhere.
- Restart policies for applications (now an ended application stays `exited`).
- An adapter for Xipe Totec's JSON-RPC notifications (its runs and tables without a mirror of its files).
- Watching files (inotify) instead of looking at an interval.
- A terminal (pty) for applications that need one.
