ExUnit.start()
Code.require_file("../lib/hub.exs", __DIR__)
Code.require_file("../lib/mirror.exs", __DIR__)
Code.require_file("../lib/app.exs", __DIR__)
Code.require_file("../lib/socket.exs", __DIR__)
Code.require_file("../lib/works.exs", __DIR__)

# Real processes (erlexec), the hub, the journal and the WebSocket together.
defmodule Witness.RunTest do
  use ExUnit.Case, async: false

  alias Witness.{App, Hub, Journal}

  setup_all do
    {:ok, _} = Application.ensure_all_started(:erlexec)
    {:ok, _} = Application.ensure_all_started(:cowboy)
    {:ok, _} = Application.ensure_all_started(:gun)
    :ok
  end

  setup do
    dir = Path.join(System.tmp_dir!(), "witness-run-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    hub = :"hub#{System.unique_integer([:positive])}"
    {:ok, _} = Hub.start_link(journal_dir: dir, name: hub)
    :ok = Hub.subscribe(hub, self())
    %{dir: dir, hub: hub}
  end

  defp app(name, script, adapter \\ "none"),
    do: %{name: name, mode: :managed, command: ["sh", "-c", script], cwd: System.tmp_dir!(), env: %{"W" => "1"}, adapter: adapter}

  # events until one matches `stop`
  defp collect(stop, acc \\ []) do
    receive do
      {:witness_frame, f} ->
        e = JSON.decode!(f)["params"]
        if stop.(e), do: Enum.reverse([e | acc]), else: collect(stop, [e | acc])
    after
      5000 -> flunk("no ending event; got #{inspect(Enum.reverse(acc))}")
    end
  end

  defp process_end?(e), do: e["kind"] in ["completed", "error"] and e["step"] == "process"

  test "a process: its run, its output, a tool's step, and every run ends", %{hub: hub} do
    script = ~S"""
    printf '{"witness":1,"kind":"running","step":"eval","run":"x"}\n'
    echo "env $W"
    echo err >&2
    printf '{"witness":1,"kind":"completed","step":"other","run":"x"}\n'
    printf 'partial'
    exit 3
    """

    {:ok, _} = App.start_link(%{app: app("t", script, "ndjson"), hub: hub})
    es = collect(&process_end?/1)

    [first | _] = es
    assert first["kind"] == "running" and first["address"] == "running:t/process"
    assert Enum.map(es, & &1["sequence"]) == Enum.to_list(first["sequence"]..(first["sequence"] + length(es) - 1))

    eval = Enum.find(es, &(&1["address"] == "running:t/eval"))
    assert eval && eval["run_id"] != first["run_id"]

    out = es |> Enum.filter(&(&1["address"] == "terminal:t/stdout")) |> Enum.flat_map(& &1["lines"])
    # a completed of another step than the run's is not an event: it is text
    assert out == ["env 1", ~s({"witness":1,"kind":"completed","step":"other","run":"x"}), "partial"]
    assert es |> Enum.filter(&(&1["stream"] == "stderr")) |> Enum.flat_map(& &1["lines"]) == ["err"]

    [ev_end, proc_end] = Enum.filter(es, &(&1["kind"] == "error"))
    assert ev_end["run_id"] == eval["run_id"] and ev_end["reason"] == "the process ended before the step did"
    assert proc_end["exit_status"] == 3 and proc_end["address"] == "error:t/process"

    snap = Hub.snapshot(hub)
    assert snap["runs"] == []
    assert [%{"name" => "t", "state" => "exited"}] = snap["applications"]
    assert %{"lines" => ["env 1" | _]} = Enum.find(snap["terminal"], &(&1["stream"] == "stdout"))
  end

  test "an exit of 0 completes; a command not on PATH fails without a run", %{hub: hub} do
    {:ok, _} = App.start_link(%{app: app("ok", "exit 0"), hub: hub})
    assert %{"kind" => "completed", "exit_status" => 0} = List.last(collect(&process_end?/1))

    {:ok, _} = App.start_link(%{app: %{app("none", "") | command: ["no-such-command-witness"]}, hub: hub})
    Process.sleep(200)
    assert %{"name" => "none", "state" => "failed"} = Enum.find(Hub.snapshot(hub)["applications"], &(&1["name"] == "none"))
  end

  test "a restart ends the runs the journal shows open, and sequences carry on", %{dir: dir} do
    :ok = Journal.append(dir, %{"sequence" => 7, "kind" => "running", "run_id" => "r0-1", "source" => "s", "step" => "eval", "address" => "running:s/eval"})
    {:ok, h} = Hub.start_link(journal_dir: dir, name: :restart_hub)
    snap = Hub.snapshot(h)
    assert snap["sequence"] == 8 and snap["runs"] == []
    last = dir |> Journal.file() |> File.read!() |> String.split("\n", trim: true) |> List.last() |> JSON.decode!()
    assert %{"kind" => "error", "run_id" => "r0-1", "reason" => "witness restarted", "address" => "error:s/eval", "sequence" => 8} = last
    assert Hub.run_id(h) =~ ~r/\Ar[0-9a-z]+-1\z/
  end

  test "mirrors in the snapshot: appends folded into one reset-shaped mirror", %{hub: hub} do
    a = "matrix:s/t"
    Hub.publish(hub, %{"kind" => "matrix", "source" => "s", "address" => a, "op" => "reset", "rows" => [1, 2], "truncated" => 0, "sha256" => "x"})
    Hub.publish(hub, %{"kind" => "matrix", "source" => "s", "address" => a, "op" => "append", "rows" => [3], "truncated" => 0})
    assert [%{"op" => "reset", "rows" => [1, 2, 3], "truncated" => 0} = m] = Hub.snapshot(hub)["mirrors"]
    refute Map.has_key?(m, "sha256") or Map.has_key?(m, "sequence")
  end

  test "the WebSocket: initialize, snapshot, events, errors, Origin", %{hub: hub} do
    ref = :"ws#{System.unique_integer([:positive])}"
    dispatch = :cowboy_router.compile([{:_, [{"/", Witness.Socket, [hub: hub]}]}])
    {:ok, _} = :cowboy.start_clear(ref, %{socket_opts: [ip: {127, 0, 0, 1}, port: 0]}, %{env: %{dispatch: dispatch}})
    port = :ranch.get_port(ref)
    on_exit(fn -> :cowboy.stop_listener(ref) end)

    {:ok, gun} = :gun.open(~c"127.0.0.1", port, %{protocols: [:http]})
    {:ok, _} = :gun.await_up(gun)
    s = :gun.ws_upgrade(gun, "/")
    assert_receive {:gun_upgrade, ^gun, ^s, _, _}, 2000

    send_recv = fn text ->
      :gun.ws_send(gun, s, {:text, text})
      assert_receive {:gun_ws, ^gun, ^s, {:text, r}}, 2000
      JSON.decode!(r)
    end

    assert %{"id" => 1, "result" => %{"name" => "witness", "schema" => 1}} = send_recv.(~s({"jsonrpc":"2.0","id":1,"method":"initialize"}))
    assert %{"id" => 2, "result" => %{"sequence" => _, "runs" => []}} = send_recv.(~s({"jsonrpc":"2.0","id":2,"method":"snapshot"}))
    assert %{"error" => %{"code" => -32601}} = send_recv.(~s({"jsonrpc":"2.0","id":3,"method":"run"}))
    assert %{"error" => %{"code" => -32700}} = send_recv.("{oops")
    assert %{"error" => %{"code" => -32600}} = send_recv.(~s([1]))

    Hub.publish(hub, %{"kind" => "running", "source" => "s", "address" => "running:s/eval", "run_id" => "x", "step" => "eval"})
    assert_receive {:gun_ws, ^gun, ^s, {:text, f}}, 2000
    assert %{"method" => "witness/event", "params" => %{"address" => "running:s/eval", "schema" => 1}} = JSON.decode!(f)
    :gun.close(gun)

    {:ok, gun} = :gun.open(~c"127.0.0.1", port, %{protocols: [:http]})
    {:ok, _} = :gun.await_up(gun)
    s = :gun.ws_upgrade(gun, "/", [{"origin", "http://evil.example"}])
    assert_receive {:gun_response, ^gun, ^s, _, 403, _}, 2000
    :gun.close(gun)
  end

  test "a work: opened by name only if listed, its applications prefixed, statuses as flow events, closed", %{dir: dir, hub: hub} do
    path = Path.join(dir, "work_lean.json")

    File.write!(path, JSON.encode!(%{
      "version" => 1, "name" => "lean",
      "targets" => %{"xipe" => %{}},
      "flow" => %{"steps" => [%{"step" => 1, "target" => "xipe", "msg" => "go"}]},
      "watch" => %{"applications" => [%{"name" => "eval", "command" => ["sh", "-c", "echo hi; exec sleep 60"]}]}
    }))

    {:ok, sup} = Supervisor.start_link([], strategy: :one_for_one)
    works = :"works#{System.unique_integer([:positive])}"
    {:ok, _} = Witness.Works.start_link(name: works, paths: [path], sup: sup, hub: hub)
    ask = fn m, p -> Witness.Socket.answer(JSON.encode!(%{"jsonrpc" => "2.0", "id" => 1, "method" => m, "params" => p}), hub, works) |> then(fn [{:text, t}] -> JSON.decode!(t) end) end

    assert ask.("work/open", %{"name" => "other"})["error"]["message"] =~ "no work"
    assert ask.("work/open", %{"name" => "../x"})["error"]["message"] =~ "not a work name"
    assert ask.("flow/status", %{"work" => "lean", "step" => 1, "status" => "done"})["error"]["message"] =~ "not open"
    assert %{"opened" => true} = ask.("work/open", %{"name" => "lean"})["result"]
    assert %{"opened" => false} = ask.("work/open", %{"name" => "lean"})["result"]
    evs = collect(&(&1["kind"] == "terminal"))
    assert Enum.any?(evs, &(&1["address"] == "running:lean.eval/process"))
    assert %{} = ask.("flow/status", %{"work" => "lean", "step" => 1, "status" => "done"})["result"]
    [f] = collect(&(&1["kind"] == "flow")) |> Enum.filter(&(&1["kind"] == "flow"))
    assert f["address"] == "flow:lean/1/done" and f["target"] == "xipe" and f["source"] == "lean"
    assert ask.("flow/status", %{"work" => "lean", "step" => 1, "status" => "gone"})["error"]
    assert [%{"address" => "flow:lean/1/done"}] = Hub.snapshot(hub)["flows"]
    assert %{"closed" => true} = ask.("work/close", %{"name" => "lean"})["result"]
    ends = collect(&(&1["address"] == "error:lean.eval/process"))
    assert List.last(ends)["reason"] == "the work was closed"
    assert Hub.snapshot(hub)["runs"] == []
  end
end
