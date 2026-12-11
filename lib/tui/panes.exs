Code.require_file("../config.exs", __DIR__)
Code.require_file("../work.exs", __DIR__)
Code.require_file("tmux.exs", __DIR__)
Code.require_file("client.exs", __DIR__)

defmodule Witness.TUI.Panes do
  @moduledoc """
  A work's targets for a window that switches terminals itself (docs/work.md "Panes without the flow
  window"; tezcatl's `panel locate`), in place of ③ of `witness tui`:

  - `locate/2` (`witness locate WORK`): the list such a window reads, on stdout -- the steps (`n`, `target`,
    `msg`, as witness read them: a step with a mistake is left out) and, for each target, the command
    that shows its terminal.
  - `prepare/3` (`witness pane-prepare WORK TARGET`, called by the `bin/witness` launcher for `witness pane`):
    makes or finds the target's tmux session `witness-<work>+<target>` on witness's tmux server and prints
    `<socket>\\t<session>`; the launcher attaches to it. The target's terminal is started as ③'s is (its
    `cwd`, `command`, `env`; its output written to the same pane log, which witness mirrors), one session
    a target, so that each window attached shows its own.

  A work is opened either by `witness tui` or by panes, never both: ③ swaps panes inside its own session,
  and a second terminal of a target would write the same log. Each refuses while the other has the work.
  """

  alias Witness.{Config, Work}
  alias Witness.TUI.{Client, Tmux}

  @doc "The tmux session of one target shown by itself."
  def session(work, target), do: "witness-#{work}+#{target}"

  @doc "The sessions of a work's targets shown by themselves (their names)."
  def sessions(t, work) do
    prefix = "witness-#{work}+"

    case Tmux.cmd(t, ["list-sessions", "-F", "\#{session_name}"]) do
      {:ok, out} -> out |> String.split("\n", trim: true) |> Enum.filter(&String.starts_with?(&1, prefix))
      {:error, _} -> []
    end
  end

  # -- witness locate ---------------------------------------------------------------------------

  def locate(opts) do
    cfg = config(opts)
    {path, w} = work!(opts[:work], cfg, "witness locate")
    IO.puts(JSON.encode!(list(w, ref(opts[:work], path, w, cfg), opts)))
  end

  @doc "The list for a work: what `witness locate` prints (`ref`: how `witness pane` is to name the work)."
  def list(w, ref, opts \\ []) do
    extra =
      if(opts[:config], do: ["--config", opts[:config]], else: []) ++
        if(opts[:socket] && opts[:socket] != "witness", do: ["--socket", opts[:socket]], else: [])

    used = w.steps |> Enum.map(& &1.target) |> Enum.uniq()

    %{
      "version" => 1,
      "work" => w.name,
      "steps" => Enum.map(w.steps, &%{"n" => &1.step, "target" => &1.target, "msg" => &1.msg}),
      "targets" => Map.new(used, &{&1, %{"cmd" => ["witness", "pane", ref, &1] ++ extra}})
    }
  end

  # a work among the configuration's is named by its name (it may move); any other by its full path
  defp ref(given, path, w, cfg) do
    listed = Enum.any?(cfg.works, &(Path.expand(&1) == Path.expand(path)))
    if listed and given == w.name, do: given, else: Path.expand(path)
  end

  # -- witness pane (the launcher's half) -------------------------------------------------------

  def prepare(opts, target) do
    cfg = config(opts)
    t = Tmux.new(opts[:socket] || "witness")
    if System.find_executable("tmux") == nil, do: die("witness pane", "tmux is not on PATH (witness pane needs it)")
    {_path, w} = work!(opts[:work], cfg, "witness pane")

    tg = w.targets[target] || die("witness pane", "#{w.name} has no target #{inspect(target)} (#{Enum.join(Map.keys(w.targets), ", ")})")

    if Tmux.has_session?(t, "witness-" <> w.name),
      do: die("witness pane", "#{w.name} is open in witness tui (session witness-#{w.name}): a work is shown by witness tui or by panes, not both")

    s = session(w.name, target)

    if Tmux.has_session?(t, s) do
      p = Tmux.get(t, s, "@w_pane")
      if Tmux.pane(t, p) == :dead, do: Tmux.respawn(t, p)
    else
      case Tmux.new_target_session(t, s, tg, Work.pane_log(w.name, target)) do
        {:ok, p} -> Tmux.put(t, s, "@w_pane", p)
        {:error, why} -> die("witness pane", "tmux: " <> why)
      end
    end

    watch(cfg, w.name)
    IO.puts("#{t.socket}\t#{s}")
  end

  # witness watches the work (its pane logs mirrored) as when witness tui opens it; without witness the
  # terminal works all the same, and that is said
  defp watch(cfg, name) do
    with {:ok, _} <- Application.ensure_all_started(:gun),
         {:ok, c} <- Client.start_link(cfg.port),
         {:ok, _} <- Client.call(c, "work/open", %{"name" => name}) do
      :ok
    else
      {:error, why} -> IO.puts(:stderr, "witness pane: witness does not watch #{name}: #{format(why)}")
      _ -> :ok
    end
  end

  defp format(why) when is_binary(why), do: why
  defp format(why), do: inspect(why)

  # -- both -------------------------------------------------------------------------------------

  defp work!(nil, _, who), do: die(who, "which work? (a name of witness's works, or a work file)")

  defp work!(given, cfg, who) do
    with {:ok, path, _} <- Work.resolve(given, cfg.works),
         {:ok, w} <- Work.load(path) do
      {path, w}
    else
      {:error, why} -> die(who, why)
    end
  end

  defp config(opts) do
    case Config.load(opts[:config] || Config.default_path()) do
      {:ok, cfg} -> cfg
      {:error, _} -> %{port: 4500, works: []}
    end
  end

  defp die(who, why) do
    IO.puts(:stderr, "#{who}: #{why}")
    System.halt(1)
  end
end
