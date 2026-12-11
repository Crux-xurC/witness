Code.require_file("lib/event.exs", __DIR__)
Code.require_file("lib/config.exs", __DIR__)
Code.require_file("lib/lines.exs", __DIR__)
Code.require_file("lib/journal.exs", __DIR__)
Code.require_file("lib/hub.exs", __DIR__)
Code.require_file("lib/mirror.exs", __DIR__)
Code.require_file("lib/app.exs", __DIR__)
Code.require_file("lib/works.exs", __DIR__)
Code.require_file("lib/socket.exs", __DIR__)
Code.require_file("lib/tui/main.exs", __DIR__)

defmodule Witness.CLI do
  @moduledoc false

  alias Witness.{Config, Journal}

  @usage """
  usage: witness start [--config FILE] [--port N]   run in the foreground
         witness check [--config FILE]              read the configuration and say what is wrong
         witness tui [WORK] [--config FILE] [--socket NAME] [--detached]
                                                     the flow window (docs/work.md): WORK is a name of the
                                                     configuration's "works", or a work file
         witness locate WORK [--config FILE] [--socket NAME]
                                                     the work's steps and how to show each target's
                                                     terminal, as JSON (docs/work.md "Panes")
         witness pane WORK TARGET [--config FILE] [--socket NAME]
                                                     one target's terminal by itself, in place of
                                                     witness tui's ③ (docs/work.md "Panes")
         witness version

  FILE defaults to $XDG_CONFIG_HOME/witness/applications.json.
  """

  def main(["start" | rest]), do: with_config(rest, &start/1)
  def main(["check" | rest]), do: with_config(rest, &check/1)
  # `witness tui` is the launcher bin/witness: it calls tui-prepare, then attaches to the session
  def main(["tui-prepare" | rest]), do: Witness.TUI.prepare(tui_opts(rest))
  def main(["tui", "--pane" | rest]), do: Witness.TUI.pane(tui_opts(rest))
  def main(["locate" | rest]), do: Witness.TUI.Panes.locate(tui_opts(rest))
  # `witness pane` is the launcher bin/witness: it calls pane-prepare, then attaches to the session
  def main(["pane-prepare" | rest]) do
    {opts, args} = pane_opts(rest)

    case args do
      [w, target] -> Witness.TUI.Panes.prepare(Keyword.put(opts, :work, w), target)
      _ -> IO.write(:stderr, @usage); System.halt(2)
    end
  end
  def main(["version"]), do: IO.puts("witness #{Witness.Socket.version()} (protocol schema #{Witness.Event.schema()})")
  def main(_), do: (IO.write(:stderr, @usage); System.halt(2))

  defp tui_opts(args) do
    {opts, rest, bad} =
      OptionParser.parse(args, strict: [config: :string, socket: :string, detached: :boolean, session: :string, summary: :string, work: :string, at: :integer])

    case {rest, bad} do
      {[], []} -> opts
      {[w], []} -> Keyword.put(opts, :work, w)
      _ -> IO.write(:stderr, @usage); System.halt(2)
    end
  end

  defp pane_opts(args) do
    case OptionParser.parse(args, strict: [config: :string, socket: :string]) do
      {opts, rest, []} -> {opts, rest}
      _ -> IO.write(:stderr, @usage); System.halt(2)
    end
  end

  defp with_config(args, f) do
    {opts, rest, bad} = OptionParser.parse(args, strict: [config: :string, port: :integer])

    if rest != [] or bad != [] do
      IO.write(:stderr, @usage)
      System.halt(2)
    end

    case Config.load(opts[:config] || Config.default_path()) do
      {:ok, cfg} ->
        cfg = if opts[:port], do: %{cfg | port: opts[:port]}, else: cfg
        for p <- cfg.problems, do: IO.puts(:stderr, "witness: #{p}")
        f.(cfg)

      {:error, why} ->
        IO.puts(:stderr, "witness: #{why}")
        System.halt(1)
    end
  end

  defp check(cfg) do
    IO.puts("port #{cfg.port}, journal #{cfg.journal_dir} (#{cfg.keep_days} days)")
    for a <- cfg.applications, do: IO.puts("application #{a.name}: #{Enum.join(a.command, " ")} (in #{a.cwd}, adapter #{a.adapter})")
    for m <- cfg.mirrors, do: IO.puts("mirror #{m.source}/#{m.name}: #{m.path} (#{m.format}, every #{m.interval_ms} ms)")

    bad =
      for p <- cfg.works, reduce: [] do
        acc ->
          case Witness.Work.load(p) do
            {:ok, w} ->
              IO.puts("work #{w.name}: #{p} (#{map_size(w.targets)} targets, #{length(w.steps)} steps)")
              for x <- w.problems, do: IO.puts("  #{x}")
              acc ++ w.problems

            {:error, why} ->
              IO.puts("work: #{why}")
              acc ++ [why]
          end
      end

    cfg = %{cfg | problems: cfg.problems ++ bad}
    System.halt(if cfg.problems == [], do: 0, else: 1)
  end

  defp start(cfg) do
    {:ok, _} = Application.ensure_all_started(:cowboy)
    {:ok, _} = Application.ensure_all_started(:erlexec)
    max_rows = Map.new(cfg.mirrors, &{Witness.Event.address("matrix", &1.source, &1.name), &1.max_rows})
    publish = &Witness.Hub.publish/1

    dispatch = :cowboy_router.compile([{:_, [{"/", Witness.Socket, []}]}])

    case :cowboy.start_clear(:witness, %{socket_opts: [ip: {127, 0, 0, 1}, port: cfg.port]}, %{env: %{dispatch: dispatch}}) do
      {:ok, _} ->
        IO.puts(:stderr, "witness: listening on ws://127.0.0.1:#{cfg.port}/")

        # Only once the port is ours: the hub (which reads the journal and ends the runs it shows open),
        # then the mirrors and the applications. A second witness on the same configuration stops at the
        # port and touches neither the journal nor the first one's runs. A connection in the moment
        # before the hub is up fails, and the relay connects again.
        Journal.prune(cfg.journal_dir, cfg.keep_days)

        {:ok, sup} =
          Supervisor.start_link(
            [{Witness.Hub, journal_dir: cfg.journal_dir, max_rows: max_rows}, {Witness.Works, paths: cfg.works}],
            strategy: :one_for_one,
            name: Witness.Supervisor
          )

        later =
          Enum.map(cfg.mirrors, &Supervisor.child_spec({Witness.Mirror, %{mirror: &1, publish: publish}}, id: {:mirror, &1.source, &1.name})) ++
            Enum.map(cfg.applications, &Supervisor.child_spec({Witness.App, %{app: &1}}, id: {:app, &1.name}, restart: :temporary))

        for c <- later, do: {:ok, _} = Supervisor.start_child(sup, c)

        # SIGTERM (Poca stopping witness) ends it at once: the VM's own orderly stop took ~10 s. erlexec's
        # port program ends with the VM and kills the process groups it started.
        System.trap_signal(:sigterm, fn ->
          IO.puts(:stderr, "witness: SIGTERM, stopping")
          System.halt(0)
        end)

        Process.sleep(:infinity)

      {:error, :eaddrinuse} ->
        IO.puts(:stderr, "witness: 127.0.0.1:#{cfg.port} is in use")
        System.halt(1)

      {:error, reason} ->
        IO.puts(:stderr, "witness: cannot listen on 127.0.0.1:#{cfg.port}: #{inspect(reason)}")
        System.halt(1)
    end
  end
end

Witness.CLI.main(System.argv())
