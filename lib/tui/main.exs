Code.require_file("../config.exs", __DIR__)
Code.require_file("../work.exs", __DIR__)
Code.require_file("keymap.exs", __DIR__)
Code.require_file("core.exs", __DIR__)
Code.require_file("view.exs", __DIR__)
Code.require_file("tmux.exs", __DIR__)
Code.require_file("lock.exs", __DIR__)
Code.require_file("client.exs", __DIR__)
Code.require_file("panes.exs", __DIR__)

defmodule Witness.TUI do
  @moduledoc """
  `witness tui` (docs/work.md). Two halves:

  - `prepare/1` (`witness tui-prepare`, called by the `bin/witness` launcher): makes or finds the tmux
    session of a work and prints `<socket>\\t<session>\\t<summary file>`; the launcher attaches to it
    (the BEAM cannot: its child processes get no terminal).
  - `pane/1` (`witness tui --pane`, run by tmux in ①): reads the keys of its pane, turns them into
    intents (lib/tui/core.exs) and carries them out -- tmux, the work file, witness -- then draws ①.

  It switches terminals and never types into one: a step's text is shown, a person types.
  """

  alias Witness.{Config, Work}
  alias Witness.TUI.{Client, Core, Keymap, Lock, Tmux, View}

  # -- the launcher's half ---------------------------------------------------------------------

  def prepare(opts) do
    cfg = config(opts)
    t = Tmux.new(opts[:socket] || "witness")

    if System.find_executable("tmux") == nil, do: die("tmux is not on PATH (witness tui needs it)")

    {session, work_path} =
      case opts[:work] do
        nil -> {"witness", nil}
        w ->
          case resolve(w, cfg) do
            {:ok, path, name} ->
              if (ps = Witness.TUI.Panes.sessions(t, name)) != [], do: die(panes_open(name, ps))
              {"witness-" <> name, path}

            {:error, why} ->
              die(why)
          end
      end

    summary = Path.join([Config.state_dir(), "tui", session <> ".quit"])
    File.rm(summary)

    if Tmux.has_session?(t, session) do
      case Tmux.pane(t, session <> ":flow.0") do
        :alive -> :ok
        _ -> Tmux.cmd(t, ["respawn-pane", "-k", "-t", session <> ":flow.0", "--" | pane_argv(opts, work_path, session, summary, nil)])
      end
    else
      case Tmux.new_session(t, session, pane_argv(opts, work_path, session, summary, nil)) do
        {:ok, _} -> :ok
        {:error, why} -> die("tmux: " <> why)
      end
    end

    IO.puts("#{t.socket}\t#{session}\t#{summary}")
  end

  defp die(why) do
    IO.puts(:stderr, "witness tui: " <> why)
    System.halt(1)
  end

  # a work shown by panes (witness pane, lib/tui/panes.exs) is not opened here as well
  defp panes_open(name, ps),
    do: "#{name} is shown by panes (witness pane: #{Enum.join(ps, ", ")}): a work is shown by witness tui or by panes, not both"

  defp config(opts) do
    path = opts[:config] || Config.default_path()

    case Config.load(path) do
      {:ok, cfg} -> cfg
      {:error, _} -> %{port: 4500, works: []}
    end
  end

  @doc "A work given as a name of the configuration's works, or a path -> `{:ok, path, name}` (Work.resolve/2)."
  def resolve(w, cfg), do: Work.resolve(w, cfg.works)

  defp pane_argv(opts, work_path, session, summary, at) do
    elixir = System.get_env("WITNESS_ELIXIR") || System.find_executable("elixir")
    main = System.get_env("WITNESS_MAIN") || Path.expand("../../main.exs", __DIR__)

    env =
      for k <- ~w(ERL_LIBS ELIXIR_ERL_OPTIONS WITNESS_ELIXIR WITNESS_MAIN WITNESS_SHARE XDG_STATE_HOME XDG_CONFIG_HOME PATH),
          v = System.get_env(k),
          do: "#{k}=#{v}"

    ["env"] ++ env ++ [elixir, "--erl", "-noinput", main, "tui", "--pane", "--session", session, "--summary", summary, "--socket", opts[:socket] || "witness"] ++
      if(opts[:config], do: ["--config", opts[:config]], else: []) ++
      if(work_path, do: ["--work", work_path], else: []) ++
      if(at, do: ["--at", Integer.to_string(at)], else: [])
  end

  # -- ① ----------------------------------------------------------------------------------------

  def pane(opts) do
    {:ok, _} = Application.ensure_all_started(:gun)
    cfg = config(opts)
    share = System.get_env("WITNESS_SHARE") || Path.expand("../../tui", __DIR__)

    {km, kprobs} =
      case Keymap.load(share) do
        {:ok, km, probs} -> {km, probs}
        {:error, why} -> die(why)
      end

    {:ok, client} = Client.start_link(cfg.port)
    {:ok, tty} = File.read_link("/proc/self/fd/0")
    port = Port.open({:spawn, "sh -c 'stty raw -echo < #{tty}; exec cat < #{tty}'"}, [:binary, :stream, :exit_status])

    rt = %{
      opts: opts,
      cfg: cfg,
      t: Tmux.new(opts[:socket] || "witness"),
      session: opts[:session],
      summary: opts[:summary],
      client: client,
      tty: tty,
      port: port,
      size: size(),
      st: Core.new(km)
    }

    Tmux.bind_back(rt.t, km.back)
    rt = if kprobs != [], do: note(rt, Enum.join(kprobs, "; ")), else: rt

    rt =
      case opts[:work] do
        nil -> rt
        path -> open_here(rt, path, opts[:at])
      end

    Process.send_after(self(), :tick, 500)
    loop(draw(rt))
  end

  defp size do
    with {:ok, c} <- :io.columns(), {:ok, r} <- :io.rows() do
      {c, r}
    else
      _ -> {80, 24}
    end
  end

  defp loop(rt) do
    receive do
      {p, {:data, d}} when p == rt.port ->
        rt = Enum.reduce(Keymap.decode(d), rt, &press(&2, &1))
        loop(draw(rt))

      {p, {:exit_status, _}} when p == rt.port ->
        System.halt(0)

      :tick ->
        Process.send_after(self(), :tick, 500)
        s = size()
        if s != rt.size, do: loop(draw(%{rt | size: s})), else: loop(rt)

      _ ->
        loop(rt)
    end
  end

  defp draw(rt) do
    {c, r} = rt.size
    IO.write(View.frame(rt.st, c, r))
    rt
  end

  defp note(rt, text), do: %{rt | st: Core.note(rt.st, text)}

  defp press(rt, key) do
    {st, intents} = Core.key(rt.st, key)
    Enum.reduce(intents, %{rt | st: st}, &run(&2, &1))
  end

  # -- intents ----------------------------------------------------------------------------------

  defp run(rt, {:show, n}), do: show(rt, n)

  defp run(rt, :enter) do
    s = Work.find(rt.st.work, rt.st.cur)
    rt = if s && s.status == "todo", do: status(rt, s.step, "doing", false), else: rt
    rt = show(rt, rt.st.cur)
    slot = Tmux.get(rt.t, rt.session, "@w_slot")

    if Tmux.pane(rt.t, slot) == :dead do
      Tmux.respawn(rt.t, slot)
      Tmux.select(rt.t, slot)
      note(rt, "its program had ended: started again")
    else
      Tmux.select(rt.t, slot)
      rt
    end
  end

  defp run(rt, {:status, n, s}), do: status(rt, n, s, true)
  defp run(rt, {:command, action, args}), do: command(rt, action, args)
  defp run(rt, {:pick, p}), do: open(rt, p.path, Work.resume_step(p.work))

  defp show(rt, n) do
    w = rt.st.work

    case Work.find(w, n) do
      nil ->
        rt

      s ->
        t = w.targets[s.target]
        opt = "@w_pane_" <> t.id
        pane = Tmux.get(rt.t, rt.session, opt)

        pane =
          if Tmux.pane(rt.t, pane) == :gone do
            case Tmux.new_target(rt.t, rt.session, t, Work.pane_log(w.name, t.id)) do
              {:ok, p} -> Tmux.put(rt.t, rt.session, opt, p); p
              {:error, why} -> {:error, why}
            end
          else
            pane
          end

        case pane do
          {:error, why} ->
            note(rt, "cannot start #{t.id}: #{why}")

          p ->
            slot = Tmux.get(rt.t, rt.session, "@w_slot")
            if p != slot, do: Tmux.swap(rt.t, p, slot)
            Tmux.put(rt.t, rt.session, "@w_slot", p)
            titles(rt, t.id)
        end
    end
  end

  defp titles(rt, shown) do
    w = rt.st.work
    right = "② " <> Enum.map_join(Enum.sort(Map.keys(w.targets)), " ", &if(&1 == shown, do: "[#{&1}]", else: &1))
    Tmux.titles(rt.t, rt.session, "① #{w.name} · step #{rt.st.cur}", right)
    rt
  end

  defp status(rt, n, s, move?) do
    w = rt.st.work
    at = DateTime.utc_now() |> DateTime.truncate(:millisecond) |> DateTime.to_iso8601()

    with {:ok, doc} <- Work.read_doc(w.path),
         {:ok, doc} <- Work.set_status(doc, n, s, at),
         :ok <- Work.write_doc(w.path, doc),
         {:ok, w2} <- Work.normalize(doc, w.path) do
      sent =
        case Client.call(rt.client, "flow/status", %{"work" => w2.name, "step" => n, "status" => s}) do
          {:ok, _} -> nil
          {:error, why} -> "not sent to witness (#{why})"
        end

      rt = %{rt | st: Core.with_work(rt.st, w2, n)}
      rt = if sent, do: note(rt, sent), else: rt
      to = Work.after_status(w2, n, s)
      if move? and to != n, do: show(%{rt | st: %{rt.st | cur: to}}, to), else: titles(rt, (Work.find(w2, n) || %{target: nil}).target)
    else
      {:error, why} -> note(rt, "the status was not written: #{why}")
    end
  end

  # -- commands ---------------------------------------------------------------------------------

  defp command(rt, "open", ""), do: note(rt, "/open <work>: a name of witness's works, or a path")

  defp command(rt, "open", w) do
    case resolve(w, rt.cfg) do
      {:ok, path, _} -> open(rt, path, nil)
      {:error, why} -> note(rt, why)
    end
  end

  defp command(rt, "resume", _) do
    picks =
      for p <- rt.cfg.works, {:ok, w} <- [Work.load(p)] do
        %{name: w.name, path: p, work: w, last: w.last, open: Lock.holder(w.name) != nil}
      end

    if picks == [], do: note(rt, "witness's configuration lists no works (\"works\")"), else: %{rt | st: %{rt.st | mode: :pick, buf: "", picks: picks}}
  end

  defp command(rt, "layout", l) when l in ["h", "v"] do
    Tmux.layout(rt.t, rt.session, l)
    %{rt | st: %{rt.st | layout: l}}
  end

  defp command(rt, "layout", _), do: note(rt, "/layout h or /layout v")

  defp command(%{st: %{work: nil}} = rt, "reload", _), do: note(rt, "no work open")

  defp command(rt, "reload", _) do
    case Work.load(rt.st.work.path) do
      {:ok, w} -> problems(%{rt | st: Core.with_work(rt.st, w, rt.st.cur)}, w)
      {:error, why} -> note(rt, why)
    end
  end

  defp command(rt, "quit", ""), do: (Tmux.detach(rt.t, rt.session); rt)
  defp command(%{st: %{reader: r}} = rt, "quit", _) when r != nil, do: note(rt, "read only: only /quit (process #{r} has this work)")
  defp command(rt, "quit", how) when how in ["stop", "kill"], do: quit(rt, how)
  defp command(rt, "quit", _), do: note(rt, "/quit, /quit stop or /quit kill")

  # a work here (this session has none yet), or in its own session
  defp open(rt, path, at) do
    case Work.load(path) do
      {:error, why} ->
        note(rt, why)

      {:ok, w} ->
        mine = rt.st.work && rt.st.work.name == w.name
        theirs = "witness-" <> w.name

        cond do
          mine ->
            show(%{rt | st: %{rt.st | cur: at || rt.st.cur}}, at || rt.st.cur)

          (ps = Witness.TUI.Panes.sessions(rt.t, w.name)) != [] ->
            note(rt, panes_open(w.name, ps))

          rt.st.work == nil and not Tmux.has_session?(rt.t, theirs) ->
            Tmux.rename(rt.t, rt.session, theirs)
            open_here(%{rt | session: theirs}, path, at)

          true ->
            unless Tmux.has_session?(rt.t, theirs) do
              summary = Path.join([Config.state_dir(), "tui", theirs <> ".quit"])
              Tmux.new_session(rt.t, theirs, pane_argv(rt.opts, path, theirs, summary, at))
            end

            Tmux.switch(rt.t, theirs)
            note(rt, "#{w.name} is in its own window (session #{theirs})")
        end
    end
  end

  defp open_here(rt, path, at) do
    case Work.load(path) do
      {:error, why} ->
        note(rt, why)

      {:ok, w} ->
        reader = case Lock.take(w.name) do
          :writer -> nil
          {:reader, pid} -> pid
        end

        rt = %{rt | st: %{Core.with_work(rt.st, w, at) | reader: reader}}

        rt =
          if reader do
            note(rt, "read only: process #{reader} has #{w.name} open")
          else
            case Client.call(rt.client, "work/open", %{"name" => w.name}) do
              {:ok, _} -> rt
              {:error, why} -> note(rt, "witness does not watch it: #{why}")
            end
          end

        rt = problems(rt, w)
        if reader || rt.st.cur == nil, do: titles(rt, nil), else: show(rt, rt.st.cur)
    end
  end

  defp problems(rt, %{problems: []}), do: rt
  defp problems(rt, w), do: note(rt, "#{length(w.problems)} problems in the file: " <> Enum.join(w.problems, "; "))

  defp quit(%{st: %{work: nil}} = rt, _), do: (Tmux.kill_session(rt.t, rt.session); rt)

  defp quit(rt, how) do
    w = rt.st.work
    draw(note(rt, "#{how}: stopping the targets…"))

    started =
      for {id, t} <- Enum.sort(w.targets), p = Tmux.get(rt.t, rt.session, "@w_pane_" <> id), Tmux.pane(rt.t, p) != :gone, do: {t, p}

    lines =
      for {t, p} <- started do
        said = if how == "stop", do: stop(t), else: []
        Tmux.kill_pane(rt.t, p)
        {t, said}
      end

    Process.sleep(300)

    report =
      for {t, said} <- lines do
        busy = Enum.filter(t.stop.ports, &listening?/1)
        "#{t.id}: " <> Enum.join(said ++ ["closed"] ++ if(busy == [], do: [], else: ["still listening on #{Enum.join(busy, ", ")}"]), "; ")
      end

    closed =
      case Client.call(rt.client, "work/close", %{"name" => w.name}) do
        {:ok, _} -> "witness stopped watching #{w.name}"
        {:error, why} -> "witness: #{why}"
      end

    File.rm_rf(Work.pane_dir(w.name))
    Lock.release(w.name)
    File.mkdir_p(Path.dirname(rt.summary))
    File.write(rt.summary, Enum.join(["witness tui: #{w.name}, /quit #{how}" | Enum.map(report, &("  " <> &1))] ++ ["  " <> closed], "\n") <> "\n")
    Tmux.kill_session(rt.t, rt.session)
    rt
  end

  # the target's own way to stop: a process of its own, never typed into its terminal; then its ports
  defp stop(t) do
    said =
      case t.stop.command do
        nil -> []
        [cmd | args] ->
          task = Task.async(fn ->
            try do
              System.cmd(cmd, args, cd: t.cwd, env: Enum.to_list(t.env), stderr_to_stdout: true)
            rescue
              e -> {Exception.message(e), 127}
            end
          end)

          case Task.yield(task, t.stop.wait_ms + 5000) || Task.shutdown(task) do
            {:ok, {_, 0}} -> ["#{Enum.join(t.stop.command, " ")}: ok"]
            {:ok, {out, n}} -> ["#{Enum.join(t.stop.command, " ")}: exit #{n} #{out |> String.trim() |> String.slice(0, 120)}"]
            _ -> ["#{Enum.join(t.stop.command, " ")}: did not end"]
          end
      end

    wait_free(t.stop.ports, System.monotonic_time(:millisecond) + t.stop.wait_ms)
    said
  end

  defp wait_free([], _), do: :ok

  defp wait_free(ports, until) do
    if Enum.any?(ports, &listening?/1) and System.monotonic_time(:millisecond) < until do
      Process.sleep(200)
      wait_free(ports, until)
    else
      :ok
    end
  end

  def listening?(port) do
    case :gen_tcp.connect(~c"127.0.0.1", port, [], 200) do
      {:ok, s} -> :gen_tcp.close(s); true
      _ -> false
    end
  end
end
