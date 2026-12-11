# Works and the flow window (`witness tui`)

A **work** is one job a person does across several terminals: for example, preparing a repository for Lean verification goes through
Xipe Totec, crevice, manuscript, ecdysis and chicomecoatl in an order that otherwise lives only in the person's head. A work file
writes that order down as a table of steps, names the terminals (targets) each step happens in, and says what witness watches meanwhile.

`witness tui` shows the table and **switches terminals**: choosing a step brings its target's terminal next to the table. That is all
it does to them. It never types into a terminal (a step's text is shown, a person types), and nothing reaches an application through
witness ([scope](scope.md)). It is a help, not an automation.

```
┌ ① the flow ────────────┬ ② [xipe] crevice manuscript … ─────┐
│ ▶ 1 ● xipe   Do nix …  │ ③ the target's terminal             │
│   2 ◐ crevice Check …  │   (a tmux pane, switched)           │
│   …                    │                                     │
└────────────────────────┴─────────────────────────────────────┘
```

What follows is what the code does; when they disagree, the code is right and this page is to be fixed.

## The work file (`work_<name>.json`)

```json
{ "version": 1,
  "name": "chicomecoatl",
  "targets": {
    "xipe":    { "name": "Xipe Totec", "cwd": "~/my_app/xipe_totec", "command": ["nix", "develop"], "env": {"V": "1"},
                 "stop": { "command": ["xipe", "stop"], "ports": [4200], "wait_ms": 5000 } },
    "crevice": { "name": "crevice", "cwd": "~/my_app/chicomecoatl/crevice" } },
  "flow": {
    "last": { "step": 1, "status": "done", "at": "2026-12-10T12:00:00.000Z" },
    "steps": [
      { "step": 1, "target": "xipe",    "msg": "Do nix develop",    "status": "done",  "next": { "done": 2, "stopped": 4 } },
      { "step": 2, "target": "crevice", "msg": "Check the crevice", "status": "doing", "next": { "done": 3 } } ] },
  "watch": { "applications": [], "mirrors": [] },
  "map": "maps/activity.json" }
```

| Key | Requirement |
|---|---|
| `version` | `1` |
| `name` | Letters, digits, `_`, `-` (no `.`): the work's name, its tmux session (`witness-<name>`), the source prefix of what it watches |
| `targets` | An object: target id (letters, digits, `_`, `-`) → target |
| `targets.<id>.name` | For people (default: the id) |
| `targets.<id>.cwd` | Where its terminal starts; `~` expands, relative to the work file's directory (default: that directory) |
| `targets.<id>.command` | What its terminal runs: the program and its arguments (default: the login shell). When it ends, the pane stays (dead) |
| `targets.<id>.env` | Strings added to its environment |
| `targets.<id>.stop` | How `/quit stop` stops it (below). Without one, closing its pane is enough (`nix develop` and plain shells) |
| `flow.steps` | An array of steps, shown in the order of their numbers |
| `steps[].step` | An integer ≥ 1, unique |
| `steps[].target` | A target id |
| `steps[].msg` | What to do there, for people. Shown, never typed |
| `steps[].status` | `todo` ○, `doing` ◐, `done` ●, `stopped` ⊘ (default `todo`). The file has names, the screen the marks |
| `steps[].next` | Status → the step to go to when the step is given that status (`done`, `stopped`, `doing`). No entry: stay |
| `flow.last` | The status set last in this work: `{step, status, at}`. Written by `witness tui`; `/resume` goes back by it |
| `watch` | What witness watches while the work is open: `applications` and `mirrors` as in witness's configuration (README), paths relative to the work file. Their sources become `<work>.<name>` |
| `map` | A path to the work's `activity.json` for tezcatl's activity_map (for people and tools; witness does not read it) |

A step with a mistake (a number used twice, an unknown target, a `next` to a step that is not there, an unknown status) is left out and
said; the rest works. A file that is not JSON, or has no `name` / `flow.steps`, is refused.

**witness tui writes the file**: when a status changes it reads the file again, sets that step's `status` and `flow.last`, and writes it
back whole (to a temporary file, then renamed). The layout it writes is fixed: keys in the order above, one line a step. Edit the file
with an editor whenever you like (the next change reads it first); `/reload` shows your edit at once.

**witness watches a work** only if its file is listed in witness's configuration (`"works"`, README) and only while a `witness tui` has
it open (`work/open`; it stays watched until `/quit stop` or `/quit kill`, or witness restarts). A program on this machine can ask
witness to open a listed work by name, never to run a file it names.

## The window

`witness tui [WORK]` (WORK: a name from witness's `works`, or a path to a work file) makes a tmux session `witness-<name>` on its own
tmux server (`tmux -L witness`, so your own tmux and its keys are not touched) and attaches to it; if the session is there, it attaches
to it again. Without WORK it opens an empty window (`/open`, `/resume`). tmux must be on `PATH` (`mict check` looks).

- **①** the flow: the steps with their marks, the step chosen now (▶), its target and `msg`, where its `next` leads.
- **②** the line above ③: the work's targets, the one shown now in brackets.
- **③** the chosen step's target: a terminal of its own (a tmux pane), started the first time it is shown, in its `cwd` with its
  `command` and `env`. Switching steps swaps which target's pane is in ③; the others keep running out of sight.
- Each target's output is also written to `$XDG_STATE_HOME/witness/panes/<work>/<target>.log` (tmux `pipe-pane`), which witness
  mirrors, escape sequences taken out, as `matrix:<work>.<target>/pane` (`lines`) — tezcatl's activity_log can show it. Read only.

**Keys in ①** (`tui/bindings.json`; no editing happens here, so keys, not commands):

| Key | |
|---|---|
| a number, then `Enter` | go to that step; ③ shows its target |
| `Enter` | go into ③ (a `todo` step becomes `doing`) |
| `n` / `p` (`Down` / `Up`) | the next / previous step by number |
| `d` | `done` ●, then go to `next.done` |
| `x` | `stopped` ⊘, then go to `next.stopped` |
| `w` | `doing` ◐, then go to `next.doing` if there is one |
| `o` | back to `todo` ○ |
| `/` | a command (below); `Tab` completes, `Esc` cancels |
| `C-]` (in ③) | back to ① (a key of witness's tmux server: it never reaches the shell) |

**Commands** (`tui/commands.json`; only to choose a work, change the layout, leave):

| Command | |
|---|---|
| `/open <work>` | open a work from step 1. If it has a window already, go there |
| `/resume` | the works of witness's `works` with their `last` and whether they are open; choose one by its number: it opens at the step `last` leads to (`next` of its status, else that step) |
| `/layout h` / `/layout v` | ① beside ③ / ① above ③ |
| `/reload` | read the work file again |
| `/quit` | leave the window; everything stays (the next `witness tui <work>` comes back to it) |
| `/quit stop` | stop every target that was started: run its `stop.command` (as a process of its own, in its `cwd`; never typed into its terminal), wait up to `stop.wait_ms` (default 3000) for its `stop.ports` to be free, close its pane (SIGHUP to what runs in it), then end the window; witness stops watching the work. What is still listening is said when `witness tui` returns |
| `/quit kill` | close every pane at once (SIGHUP), then as `stop` |

`stop` of a target: `command` (an array of strings), `ports` (integers), `wait_ms` (an integer ≥ 0). All optional.

**One writer**: the first `witness tui` with a work open writes its statuses (a lock: `$XDG_STATE_HOME/witness/works/<name>.lock`, with
its pid). Another one that opens the same work (on another tmux server, say) only shows it: status keys and ③ do nothing, and ① says
which process has it.

## Panes without the flow window

A window that switches terminals by itself (tezcatl's `panel locate`) uses two commands in place of ①–③:

- `witness locate WORK [--config FILE] [--socket NAME]` prints the work as such a window needs it (JSON, on stdout): its steps as
  witness read them (a step with a mistake is left out, as in ①) and, for each target used by a step, the command that shows its
  terminal. WORK is named by its name when it is among witness's `works`, else by its full path.

  ```json
  { "version": 1, "work": "chicomecoatl",
    "steps": [ { "n": 1, "target": "xipe", "msg": "Do nix develop" }, { "n": 2, "target": "crevice", "msg": "Check the crevice" } ],
    "targets": { "xipe": { "cmd": ["witness", "pane", "chicomecoatl", "xipe"] }, "crevice": { "cmd": ["witness", "pane", "chicomecoatl", "crevice"] } } }
  ```

- `witness pane WORK TARGET [--config FILE] [--socket NAME]` shows one target's terminal by itself: a tmux session
  `witness-<work>+<target>` on witness's tmux server, made the first time (started as ③'s is: its `cwd`, `command`, `env`, the same pane
  log) and attached to; again, the same terminal (a terminal whose program ended is started again). witness is asked to watch the work
  (`work/open`), so its pane logs are mirrored as with `witness tui`; without a running witness the terminal works all the same.

**A work is shown by `witness tui` or by panes, not both**: ③ swaps panes inside its own session, and two terminals of one target would
write one log. `witness tui` refuses a work while a session `witness-<work>+…` is there, and `witness pane` refuses it while
`witness-<work>` is. Panes have no `/quit`: closing the window that attached leaves the terminal running; `tmux -L witness kill-session
-t witness-<work>+<target>` ends it.

## What witness sends

Every status change becomes an event (docs/protocol.md "flow"):

```
flow:<work>/<step>/<status>        e.g. flow:chicomecoatl/3/done
```

so tezcatl's activity_log lists the steps as they go, and an activity_map can colour a picture of the flow by them. Without a running
witness the window still works (the file is still written); ① says the events were not sent.

## Configuration files of the window

`tui/bindings.json` and `tui/commands.json` come with witness. A file of the same name in `$XDG_CONFIG_HOME/witness/` is laid over it:
its `keys`, `tmux`, `status` entries replace those of the same name; its `commands` replace those with the same `name` and add the
others. Key names: a character as itself, `Enter`, `Esc`, `Tab`, `Backspace`, `Up`, `Down`, `Left`, `Right`, `C-a` … `C-z`. Actions:
`next`, `prev`, `enter`, `status:<status>`, `command`; command actions `open`, `resume`, `layout`, `reload`, `quit`.
