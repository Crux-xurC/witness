defmodule Witness.TUI.Tmux do
  @moduledoc """
  The tmux calls of `witness tui` (docs/work.md "The window"). Its own tmux server (`tmux -L <socket>`,
  default `witness`), so a person's tmux and its keys are untouched. witness's own environment
  (ERL_LIBS and the like) is taken out of every call: the first call starts the server, and the
  targets' terminals get the server's environment.

  What `witness tui` keeps in tmux (so ① can be started again and find it): the session option
  `@w_slot` (the pane in ③ now) and `@w_pane_<target>` (each target's pane).
  """

  @unset ~w(ERL_LIBS ELIXIR_ERL_OPTIONS WITNESS_ELIXIR WITNESS_MAIN WITNESS_SHARE BINDIR ROOTDIR EMU PROGNAME)

  def new(socket \\ "witness"), do: %{socket: socket}

  def cmd(t, args) do
    env = for k <- @unset, do: {k, nil}

    try do
      case System.cmd("tmux", ["-L", t.socket | args], env: env, stderr_to_stdout: true) do
        {out, 0} -> {:ok, String.trim_trailing(out, "\n")}
        {out, _} -> {:error, String.trim(out)}
      end
    rescue
      e in ErlangError -> {:error, "tmux: #{inspect(e.original)}"}
    end
  end

  def has_session?(t, s), do: match?({:ok, _}, cmd(t, ["has-session", "-t", "=" <> s]))

  @doc "A session with its window `flow`: ① running `argv`, and ③ a placeholder beside it."
  def new_session(t, s, argv) do
    with {:ok, one} <- cmd(t, ["new-session", "-d", "-s", s, "-n", "flow", "-x", "200", "-y", "50", "-P", "-F", "\#{pane_id}", "--" | argv]),
         {:ok, three} <- cmd(t, ["split-window", "-h", "-d", "-l", "60%", "-t", one, "-P", "-F", "\#{pane_id}", "--", "sh", "-c", placeholder()]) do
      setup(t, s, three)
      {:ok, one}
    end
  end

  defp placeholder,
    do: ~s(printf '\\n  ③  the chosen step\\047s target comes here\\n'; exec sleep 2147483647)

  defp setup(t, s, three) do
    cmd(t, ["set-option", "-t", s, "@w_slot", three])
    cmd(t, ["set-option", "-t", s, "status", "off"])
    cmd(t, ["set-option", "-w", "-t", s <> ":flow", "pane-border-status", "top"])
    cmd(t, ["set-option", "-w", "-t", s <> ":flow", "pane-border-format", " \#{?\#{pane_index},\#{@w_right},\#{@w_left}} "])
    cmd(t, ["set-option", "-p", "-t", three, "remain-on-exit", "on"])
  end

  @doc "③ to ① by a key of the root table (it never reaches the terminals)."
  def bind_back(t, key), do: cmd(t, ["bind-key", "-n", key, "select-window", "-t", ":flow", "\\;", "select-pane", "-t", ":flow.0"])

  def get(t, s, opt) do
    case cmd(t, ["show-options", "-v", "-t", s, opt]) do
      {:ok, v} when v != "" -> v
      _ -> nil
    end
  end

  def put(t, s, opt, v), do: cmd(t, ["set-option", "-t", s, opt, v])

  @doc "Titles of ① and ③ (the border lines; ② is the right one)."
  def titles(t, s, left, right) do
    cmd(t, ["set-option", "-w", "-t", s <> ":flow", "@w_left", esc(left)])
    cmd(t, ["set-option", "-w", "-t", s <> ":flow", "@w_right", esc(right)])
  end

  defp esc(text), do: String.replace(text, "#", "##")

  @doc "A pane's state: `:alive`, `:dead` (its program ended) or `:gone`."
  def pane(t, nil), do: (_ = t; :gone)

  def pane(t, id) do
    case cmd(t, ["display-message", "-p", "-t", id, "\#{pane_id} \#{pane_dead}"]) do
      {:ok, ^id <> " 0"} -> :alive
      {:ok, ^id <> " 1"} -> :dead
      _ -> :gone
    end
  end

  @doc "A target's terminal: a window of its own (not shown), its output also written to `log`."
  def new_target(t, s, target, log) do
    env = Enum.flat_map(target.env, fn {k, v} -> ["-e", "#{k}=#{v}"] end)
    cmd_args = if target.command, do: ["--" | target.command], else: []

    with {:ok, p} <- cmd(t, ["new-window", "-d", "-t", s <> ":", "-n", target.id, "-c", target.cwd, "-P", "-F", "\#{pane_id}"] ++ env ++ cmd_args) do
      cmd(t, ["set-option", "-p", "-t", p, "remain-on-exit", "on"])
      File.mkdir_p(Path.dirname(log))
      cmd(t, ["pipe-pane", "-t", p, "-o", "cat >> " <> shell_quote(log)])
      {:ok, p}
    end
  end

  @doc """
  A target's terminal in a session of its own (`witness pane`, lib/tui/panes.exs), started as `new_target/4`
  starts one: the same `cwd`, `command`, `env`, pane log. Its status line off, as the flow window's.
  """
  def new_target_session(t, s, target, log) do
    env = Enum.flat_map(target.env, fn {k, v} -> ["-e", "#{k}=#{v}"] end)
    cmd_args = if target.command, do: ["--" | target.command], else: []

    with {:ok, p} <- cmd(t, ["new-session", "-d", "-s", s, "-n", target.id, "-c", target.cwd, "-P", "-F", "\#{pane_id}"] ++ env ++ cmd_args) do
      cmd(t, ["set-option", "-t", s, "status", "off"])
      cmd(t, ["set-option", "-p", "-t", p, "remain-on-exit", "on"])
      File.mkdir_p(Path.dirname(log))
      cmd(t, ["pipe-pane", "-t", p, "-o", "cat >> " <> shell_quote(log)])
      {:ok, p}
    end
  end

  def respawn(t, pane), do: cmd(t, ["respawn-pane", "-t", pane])

  defp shell_quote(s), do: "'" <> String.replace(s, "'", "'\\\\''") <> "'"

  @doc "Puts pane `p` where `slot` is (③); `slot` goes where `p` was."
  def swap(t, p, slot), do: cmd(t, ["swap-pane", "-d", "-s", p, "-t", slot])

  def select(t, p), do: cmd(t, ["select-pane", "-t", p])

  def layout(t, s, "h"), do: (cmd(t, ["set-option", "-w", "-t", s <> ":flow", "main-pane-width", "40%"]); cmd(t, ["select-layout", "-t", s <> ":flow", "main-vertical"]))
  def layout(t, s, "v"), do: (cmd(t, ["set-option", "-w", "-t", s <> ":flow", "main-pane-height", "35%"]); cmd(t, ["select-layout", "-t", s <> ":flow", "main-horizontal"]))

  def kill_pane(t, p), do: cmd(t, ["kill-pane", "-t", p])
  def kill_session(t, s), do: cmd(t, ["kill-session", "-t", "=" <> s])
  def detach(t, s), do: cmd(t, ["detach-client", "-s", "=" <> s])
  def rename(t, s, to), do: cmd(t, ["rename-session", "-t", "=" <> s, to])
  def switch(t, s), do: cmd(t, ["switch-client", "-t", "=" <> s])
  def capture(t, target), do: cmd(t, ["capture-pane", "-p", "-t", target])
end
