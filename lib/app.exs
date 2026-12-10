Code.require_file("event.exs", __DIR__)
Code.require_file("lines.exs", __DIR__)
Code.require_file("hub.exs", __DIR__)

defmodule Witness.App do
  @moduledoc """
  One managed application: witness starts it (erlexec, in a process group of its own, the whole group
  killed when witness ends), publishes its run, its output as `terminal` events, and, with
  `"adapter": "ndjson"`, the events it writes itself (docs/protocol.md).

  It is started once. When it ends it is not restarted: a restart policy is a decision of its own
  (scope.md), and an ended application stays in the snapshot as `exited`.
  No input is ever written to the process.
  """

  use GenServer

  alias Witness.{Event, Hub, Lines}

  @batch_ms 100
  @batch_lines 200

  def start_link(spec), do: GenServer.start_link(__MODULE__, spec)

  @impl true
  def init(%{app: app} = spec) do
    # a work closed (lib/works.exs) stops its applications through terminate/2
    Process.flag(:trap_exit, true)
    hub = Map.get(spec, :hub, Hub)

    state = %{
      app: app,
      hub: hub,
      run_id: nil,
      ospid: nil,
      rest: %{stdout: "", stderr: ""},
      pending: [],
      timer: nil,
      tool_runs: %{}
    }

    {:ok, state, {:continue, :start}}
  end

  @impl true
  def handle_continue(:start, %{app: app} = state) do
    case argv(app.command) do
      {:ok, argv} ->
        env = for {k, v} <- app.env, do: {String.to_charlist(k), String.to_charlist(v)}
        opts = [:stdout, :stderr, :monitor, {:cd, String.to_charlist(app.cwd)}, {:env, env}, {:group, 0}, :kill_group]

        case :exec.run(Enum.map(argv, &String.to_charlist/1), opts) do
          {:ok, _pid, ospid} ->
            id = Hub.run_id(state.hub)
            publish(state, run_event("running", app.name, "process", id, %{}))
            Hub.app_state(state.hub, app.name, "managed", "running")
            {:noreply, %{state | run_id: id, ospid: ospid}}

          {:error, reason} ->
            failed(state, "could not start: #{inspect(reason)}")
        end

      {:error, why} ->
        failed(state, why)
    end
  end

  defp failed(state, why) do
    IO.puts(:stderr, "witness: #{state.app.name}: #{why}")
    Hub.app_state(state.hub, state.app.name, "managed", "failed")
    {:noreply, state}
  end

  defp argv([cmd | args]) do
    cond do
      String.contains?(cmd, "/") -> {:ok, [cmd | args]}
      path = System.find_executable(cmd) -> {:ok, [path | args]}
      true -> {:error, "#{cmd} is not on PATH"}
    end
  end

  @impl true
  def handle_info({stream, ospid, data}, %{ospid: ospid} = state) when stream in [:stdout, :stderr] do
    {lines, rest} = Lines.split(state.rest[stream], data)
    state = %{state | rest: Map.put(state.rest, stream, rest)}
    {:noreply, Enum.reduce(lines, state, &line(&2, stream, &1))}
  end

  def handle_info(:flush, state), do: {:noreply, flush(%{state | timer: nil})}

  def handle_info({:DOWN, ospid, :process, _pid, reason}, %{ospid: ospid} = state) do
    state =
      Enum.reduce([:stdout, :stderr], state, fn s, st ->
        st = Lines.flush(st.rest[s]) |> Enum.reduce(st, &line(&2, s, &1))
        %{st | rest: Map.put(st.rest, s, "")}
      end)
      |> flush()

    name = state.app.name

    for {_run, {id, step}} <- Enum.sort_by(state.tool_runs, fn {_, {id, _}} -> id end) do
      publish(state, run_event("error", name, step, id, %{"reason" => "the process ended before the step did"}))
    end

    publish(state, ending(name, state.run_id, reason))
    Hub.app_state(state.hub, name, "managed", "exited")
    {:noreply, %{state | ospid: nil, tool_runs: %{}}}
  end

  def handle_info(_, state), do: {:noreply, state}

  # stopped by its supervisor (a work closed): the process group ends, and so does every run of it
  @impl true
  def terminate(_reason, %{ospid: ospid} = state) when is_integer(ospid) do
    :exec.stop(ospid)
    name = state.app.name

    for {_run, {id, step}} <- Enum.sort_by(state.tool_runs, fn {_, {id, _}} -> id end) do
      publish(state, run_event("error", name, step, id, %{"reason" => "the work was closed"}))
    end

    publish(state, run_event("error", name, "process", state.run_id, %{"reason" => "the work was closed"}))
    Hub.app_state(state.hub, name, "managed", "exited")
  end

  def terminate(_, _), do: :ok

  defp ending(name, id, :normal), do: run_event("completed", name, "process", id, %{"exit_status" => 0})

  defp ending(name, id, {:exit_status, raw}) do
    case :exec.status(raw) do
      {:status, 0} -> run_event("completed", name, "process", id, %{"exit_status" => 0})
      {:status, n} -> run_event("error", name, "process", id, %{"exit_status" => n, "reason" => "exit status #{n}"})
      {:signal, sig, _core} -> run_event("error", name, "process", id, %{"signal" => to_string(sig), "reason" => "ended by #{sig}"})
    end
  end

  defp ending(name, id, other), do: run_event("error", name, "process", id, %{"reason" => inspect(other)})

  # a line of output: a tool's event (ndjson, stdout only) or terminal output
  defp line(%{app: %{adapter: "ndjson"}} = state, :stdout, text) do
    case Lines.tool_event(text) do
      {:event, kind, step, run, extra} -> tool_event(state, kind, step, run, extra, text)
      :text -> pend(state, :stdout, text)
    end
  end

  defp line(state, stream, text), do: pend(state, stream, text)

  defp tool_event(state, "running", step, run, _extra, text) do
    if Map.has_key?(state.tool_runs, run) do
      pend(state, :stdout, text)
    else
      state = flush(state)
      id = Hub.run_id(state.hub)
      publish(state, run_event("running", state.app.name, step, id, %{}))
      %{state | tool_runs: Map.put(state.tool_runs, run, {id, step})}
    end
  end

  defp tool_event(state, kind, step, run, extra, text) do
    case state.tool_runs do
      %{^run => {id, ^step}} ->
        state = flush(state)
        publish(state, run_event(kind, state.app.name, step, id, extra))
        %{state | tool_runs: Map.delete(state.tool_runs, run)}

      _ ->
        pend(state, :stdout, text)
    end
  end

  defp pend(state, stream, text) do
    state = %{state | pending: [{stream, text} | state.pending]}

    cond do
      length(state.pending) >= @batch_lines -> flush(state)
      state.timer == nil -> %{state | timer: Process.send_after(self(), :flush, @batch_ms)}
      true -> state
    end
  end

  # pending lines out, as one event a run of the same stream, in order
  defp flush(%{pending: []} = state), do: state

  defp flush(state) do
    if state.timer, do: Process.cancel_timer(state.timer)

    state.pending
    |> Enum.reverse()
    |> Enum.chunk_by(&elem(&1, 0))
    |> Enum.each(fn [{stream, _} | _] = chunk ->
      s = Atom.to_string(stream)

      publish(state, %{
        "kind" => "terminal",
        "source" => state.app.name,
        "address" => Event.address("terminal", state.app.name, s),
        "run_id" => state.run_id,
        "stream" => s,
        "lines" => Enum.map(chunk, &elem(&1, 1))
      })
    end)

    %{state | pending: [], timer: nil}
  end

  defp run_event(kind, source, step, id, extra) do
    Map.merge(extra, %{
      "kind" => kind,
      "source" => source,
      "address" => Event.address(kind, source, step),
      "run_id" => id,
      "step" => step
    })
  end

  defp publish(state, event), do: Hub.publish(state.hub, event)
end
