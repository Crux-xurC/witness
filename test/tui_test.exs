ExUnit.start()
Code.require_file("../lib/tui/tmux.exs", __DIR__)
Code.require_file("../lib/work.exs", __DIR__)
Code.require_file("../lib/tui/panes.exs", __DIR__)

# `witness tui` in a real tmux (a server of its own, -L), with a witness on a test port and the state
# and configuration directories of the test: the launcher, ① drawn, ③ switched, a status written back
# and sent as an event, the pane's log mirrored, a second window read only, /layout, /quit stop.
defmodule Witness.TUITest do
  use ExUnit.Case, async: false

  alias Witness.TUI.Tmux

  @port 4591
  @root Path.expand("..", __DIR__)

  setup_all do
    {:ok, _} = Application.ensure_all_started(:gun)
    :ok
  end

  setup do
    dir = Path.join(System.tmp_dir!(), "witness-tui-#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(dir, "cfg/witness"))
    File.mkdir_p!(Path.join(dir, "state"))
    sock = "wt#{System.unique_integer([:positive])}"
    env = [{"XDG_STATE_HOME", Path.join(dir, "state")}, {"XDG_CONFIG_HOME", Path.join(dir, "cfg")}]
    cfg = Path.join(dir, "cfg/witness/applications.json")
    work = Path.join(dir, "work_lean.json")

    File.write!(work, JSON.encode!(%{
      "version" => 1, "name" => "lean",
      "targets" => %{
        "a" => %{"command" => ["sh", "-c", "printf '\\033[32mA-ready\\033[0m\\n'; exec sleep 600"], "stop" => %{"command" => ["sh", "-c", "echo bye > stopped.txt"], "wait_ms" => 200}},
        "b" => %{"command" => ["sh", "-c", "echo B-ready; exec sleep 600"]}
      },
      "flow" => %{"steps" => [
        %{"step" => 1, "target" => "a", "msg" => "start a", "next" => %{"done" => 2}},
        %{"step" => 2, "target" => "b", "msg" => "check b", "next" => %{"done" => 3, "stopped" => 1}},
        %{"step" => 3, "target" => "a", "msg" => "finish"}
      ]}
    }))

    File.write!(cfg, JSON.encode!(%{"port" => @port, "journal" => Path.join(dir, "journal"), "works" => [work]}))
    w = Port.open({:spawn_executable, System.find_executable("elixir")}, [:binary, :exit_status, args: [Path.join(@root, "main.exs"), "start", "--config", cfg], env: Enum.map(env, fn {k, v} -> {~c"#{k}", ~c"#{v}"} end)])
    {:os_pid, wpid} = Port.info(w, :os_pid)
    wait(fn -> listening?() end, 15_000, "witness listening")

    on_exit(fn ->
      System.cmd("tmux", ["-L", sock, "kill-server"], stderr_to_stdout: true)
      System.cmd("tmux", ["-L", sock <> "b", "kill-server"], stderr_to_stdout: true)
      System.cmd("kill", ["-TERM", "#{wpid}"])
      File.rm_rf!(dir)
    end)

    %{dir: dir, sock: sock, env: env, cfg: cfg, work: work}
  end

  defp listening? do
    case :gen_tcp.connect(~c"127.0.0.1", @port, [], 200) do
      {:ok, s} -> :gen_tcp.close(s); true
      _ -> false
    end
  end

  defp wait(f, ms, what) do
    deadline = System.monotonic_time(:millisecond) + ms

    Stream.repeatedly(fn -> f.() end)
    |> Enum.find(fn ok -> ok || (System.monotonic_time(:millisecond) > deadline && flunk("waited for #{what}")); ok || (Process.sleep(150); false) end)
  end

  defp launch(c, args) do
    env = c.env ++ [{"WITNESS_ELIXIR", System.find_executable("elixir")}, {"WITNESS_MAIN", Path.join(@root, "main.exs")}, {"WITNESS_SHARE", Path.join(@root, "tui")}]
    System.cmd("sh", [Path.join(@root, "bin/witness"), "tui" | args] ++ ["--config", c.cfg, "--detached"], env: env, stderr_to_stdout: true)
  end

  defp screen(t, target) do
    case Tmux.capture(t, target) do
      {:ok, s} -> s
      _ -> ""
    end
  end

  defp keys(t, target, ks), do: for(k <- ks, do: (Tmux.cmd(t, ["send-keys", "-t", target, k]); Process.sleep(60)))

  defp events do
    {:ok, g} = :gun.open(~c"127.0.0.1", @port, %{protocols: [:http]})
    {:ok, _} = :gun.await_up(g)
    s = :gun.ws_upgrade(g, "/")
    assert_receive {:gun_upgrade, ^g, ^s, _, _}, 2000
    {g, s}
  end

  defp snapshot({g, s}) do
    :gun.ws_send(g, s, {:text, ~s({"jsonrpc":"2.0","id":"snap","method":"snapshot"})})
    snap_reply(g, s)
  end

  defp snap_reply(g, s) do
    receive do
      {:gun_ws, ^g, ^s, {:text, t}} ->
        case JSON.decode!(t) do
          %{"id" => "snap", "result" => r} -> r
          _ -> snap_reply(g, s)
        end
    after
      3000 -> flunk("no snapshot")
    end
  end

  test "the flow window", c do
    t = Tmux.new(c.sock)
    {out, 0} = launch(c, ["lean", "--socket", c.sock])
    assert out =~ "session witness-lean"
    one = "witness-lean:flow.0"
    wait(fn -> screen(t, one) =~ "witness · lean" end, 20_000, "① drawn")
    s1 = screen(t, one)
    assert s1 =~ "▶   1 ○ a  start a" and s1 =~ "next: ●→2"

    slot = fn -> Tmux.get(t, "witness-lean", "@w_slot") end
    wait(fn -> screen(t, slot.()) =~ "A-ready" end, 5000, "③ shows a")

    ws = events()
    keys(t, one, ["2", "Enter"])
    wait(fn -> screen(t, slot.()) =~ "B-ready" end, 5000, "③ shows b")
    {:ok, border} = Tmux.cmd(t, ["show-options", "-w", "-v", "-t", "witness-lean:flow", "@w_right"])
    assert border == "② a [b]"

    # d on step 1: written back, the event sent, on to next.done
    keys(t, one, ["1", "Enter", "d"])
    wait(fn -> screen(t, one) =~ "▶   2 ○ b" end, 5000, "moved to step 2")
    {:ok, doc} = Witness.Work.read_doc(c.work)
    assert get_in(doc, ["flow", "last"])["step"] == 1 and get_in(doc, ["flow", "last"])["status"] == "done"
    assert hd(doc["flow"]["steps"])["status"] == "done"
    assert File.read!(c.work) =~ ~s(\n      { "step": 1, "target": "a", "msg": "start a", "status": "done", "next": { "done": 2 } },\n)
    wait(fn -> Enum.any?(snapshot(ws)["flows"], &(&1["address"] == "flow:lean/1/done")) end, 3000, "the flow event")

    # the pane's output, mirrored without its escapes
    wait(fn -> Enum.any?(snapshot(ws)["mirrors"], &(&1["address"] == "matrix:lean.a/pane" and "A-ready" in &1["rows"])) end, 6000, "the pane mirrored")

    # Enter: into ③, a todo step becomes doing
    keys(t, one, ["Enter"])
    wait(fn -> Witness.Work.read_doc(c.work) |> elem(1) |> get_in(["flow", "steps"]) |> Enum.at(1) |> Map.get("status") == "doing" end, 3000, "doing")
    wait(fn -> Tmux.cmd(t, ["display-message", "-p", "-t", "witness-lean", "\#{pane_id}"]) == {:ok, slot.()} end, 3000, "③ chosen")
    # C-] back to ①: a key of the root table (send-keys would bypass it, so the binding is read)
    {:ok, bound} = Tmux.cmd(t, ["list-keys", "-T", "root", "C-]"])
    assert bound =~ "select-window -t :flow" and bound =~ "select-pane -t :flow.0"

    # /layout v: ① above ③
    keys(t, one, ["/", "l", "a", "y", "o", "u", "t", " ", "v", "Enter"])
    wait(fn -> match?({:ok, "0 " <> _}, Tmux.cmd(t, ["display-message", "-p", "-t", slot.(), "\#{pane_left} \#{pane_top}"])) end, 3000, "layout v")

    # a second window (another tmux server) with the same work: read only
    {_, 0} = launch(c, [c.work, "--socket", c.sock <> "b"])
    t2 = Tmux.new(c.sock <> "b")
    wait(fn -> screen(t2, "witness-lean:flow.0") =~ "read only" end, 20_000, "read only")
    keys(t2, "witness-lean:flow.0", ["d"])
    Process.sleep(500)
    assert Witness.Work.read_doc(c.work) |> elem(1) |> get_in(["flow", "last", "step"]) == 2
    Tmux.cmd(t2, ["kill-server"])

    # /quit stop: the stop command run in a's cwd, the panes closed, the session gone, the summary written
    keys(t, one, ["/", "q", "u", "i", "t", " ", "s", "t", "o", "p", "Enter"])
    wait(fn -> not Tmux.has_session?(t, "witness-lean") end, 10_000, "the session ended")
    assert File.read!(Path.join(c.dir, "stopped.txt")) == "bye\n"
    summary = File.read!(Path.join(c.dir, "state/witness/tui/witness-lean.quit"))
    assert summary =~ "a: sh -c echo bye > stopped.txt: ok; closed" and summary =~ "b: closed" and summary =~ "witness stopped watching lean"
    refute File.exists?(Path.join(c.dir, "state/witness/works/lean.lock"))
    refute File.exists?(Path.join(c.dir, "state/witness/panes/lean"))
  end

  test "a bare window: /resume opens a work where its last status leads", c do
    {:ok, doc} = Witness.Work.read_doc(c.work)
    {:ok, doc} = Witness.Work.set_status(doc, 1, "done", "2026-12-10T00:00:00.000Z")
    :ok = Witness.Work.write_doc(c.work, doc)
    t = Tmux.new(c.sock)
    {_, 0} = launch(c, ["--socket", c.sock])
    wait(fn -> screen(t, "witness:flow.0") =~ "no work open" end, 20_000, "the bare window")
    keys(t, "witness:flow.0", ["/", "r", "e", "s", "u", "m", "e", "Enter"])
    wait(fn -> screen(t, "witness:flow.0") =~ ~r/1  lean +last 1 ● 2026-12-10/ end, 5000, "the list")
    keys(t, "witness:flow.0", ["1", "Enter"])
    wait(fn -> Tmux.has_session?(t, "witness-lean") end, 5000, "the session renamed to the work's")
    wait(fn -> screen(t, "witness-lean:flow.0") =~ "▶   2 ○ b" end, 5000, "at step 2")
    wait(fn -> screen(t, Tmux.get(t, "witness-lean", "@w_slot")) =~ "B-ready" end, 5000, "③ shows b")
    keys(t, "witness-lean:flow.0", ["/", "q", "u", "i", "t", " ", "k", "i", "l", "l", "Enter"])
    wait(fn -> not Tmux.has_session?(t, "witness-lean") end, 10_000, "the session ended")
    assert File.read!(Path.join(c.dir, "state/witness/tui/witness.quit")) =~ "b: closed"
  end

  defp main(c, args) do
    System.cmd(System.find_executable("elixir"), ["--erl", "-noinput", Path.join(@root, "main.exs") | args] ++ ["--config", c.cfg, "--socket", c.sock],
      env: c.env, stderr_to_stdout: true)
  end

  test "panes: witness locate lists the steps, witness pane shows one target by itself, never beside witness tui", c do
    t = Tmux.new(c.sock)

    {out, 0} = main(c, ["locate", "lean"])
    list = JSON.decode!(out)
    assert list["version"] == 1 and list["work"] == "lean"
    assert list["steps"] == [%{"n" => 1, "target" => "a", "msg" => "start a"}, %{"n" => 2, "target" => "b", "msg" => "check b"}, %{"n" => 3, "target" => "a", "msg" => "finish"}]
    assert list["targets"]["a"]["cmd"] == ["witness", "pane", "lean", "a", "--config", c.cfg, "--socket", c.sock]
    assert Map.keys(list["targets"]) == ["a", "b"]

    # a work given by its file is named by its full path
    {out, 0} = main(c, ["locate", c.work])
    assert JSON.decode!(out)["targets"]["b"]["cmd"] == ["witness", "pane", c.work, "b", "--config", c.cfg, "--socket", c.sock]

    {out, 0} = main(c, ["pane-prepare", "lean", "a"])
    assert String.trim(out) =~ ~r/^#{c.sock}\twitness-lean\+a$/m
    p = Tmux.get(t, "witness-lean+a", "@w_pane")
    wait(fn -> screen(t, p) =~ "A-ready" end, 5000, "a's terminal")

    # again: the same session, the same terminal
    {_, 0} = main(c, ["pane-prepare", "lean", "a"])
    assert Tmux.get(t, "witness-lean+a", "@w_pane") == p
    {_, 0} = main(c, ["pane-prepare", "lean", "b"])
    assert Witness.TUI.Panes.sessions(t, "lean") |> Enum.sort() == ["witness-lean+a", "witness-lean+b"]

    # witness watches the work: the pane's log mirrored
    ws = events()
    wait(fn -> Enum.any?(snapshot(ws)["mirrors"], &(&1["address"] == "matrix:lean.a/pane" and "A-ready" in &1["rows"])) end, 6000, "the pane mirrored")

    {out, 1} = main(c, ["pane-prepare", "lean", "zz"])
    assert out =~ "lean has no target"

    # witness tui refuses the work while panes show it, and panes refuse it while witness tui has it
    {out, s} = launch(c, ["lean", "--socket", c.sock])
    assert s != 0 and out =~ "lean is shown by panes"
    Tmux.cmd(t, ["kill-session", "-t", "=witness-lean+a"])
    Tmux.cmd(t, ["kill-session", "-t", "=witness-lean+b"])
    {_, 0} = launch(c, ["lean", "--socket", c.sock])
    {out, 1} = main(c, ["pane-prepare", "lean", "a"])
    assert out =~ "lean is open in witness tui"
  end
end
