Code.require_file("event.exs", __DIR__)
Code.require_file("journal.exs", __DIR__)

defmodule Witness.Hub do
  @moduledoc """
  The one place events go through: it numbers them, writes them to the journal, keeps the current
  state for `snapshot` (open runs, the last terminal lines, the mirrors' rows, the applications'
  states) and sends every event to the subscribers (the WebSocket connections).

  `publish/2` is a cast, so a producer (a mirror, an application) never waits on a slow receiver or
  on the journal. A journal write that fails is reported on stderr once and the events still go out:
  receivers matter more than the record while the disk is full.
  """

  use GenServer

  alias Witness.{Event, Journal}

  @tail 200

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))

  def publish(hub \\ __MODULE__, event), do: GenServer.cast(hub, {:publish, event})
  def subscribe(hub \\ __MODULE__, pid), do: GenServer.call(hub, {:subscribe, pid})
  def snapshot(hub \\ __MODULE__), do: GenServer.call(hub, :snapshot)
  def app_state(hub \\ __MODULE__, name, mode, state), do: GenServer.cast(hub, {:app_state, name, mode, state})
  @doc "A mirror started later (a work opened) keeps this many rows in the snapshot."
  def max_rows(hub \\ __MODULE__, address, n), do: GenServer.cast(hub, {:max_rows, address, n})
  @doc "A fresh run id: when this hub started (milliseconds, base 36) and a counter, so a restart never reuses one."
  def run_id(hub \\ __MODULE__), do: GenServer.call(hub, :run_id)

  @impl true
  def init(opts) do
    dir = Keyword.fetch!(opts, :journal_dir)
    {seq, open} = Journal.recover(dir)
    max_rows = Keyword.get(opts, :max_rows, %{})

    state = %{
      dir: dir,
      seq: seq,
      boot: System.os_time(:millisecond) |> Integer.to_string(36) |> String.downcase(),
      ids: 0,
      subs: %{},
      runs: %{},
      tail: %{},
      mirrors: %{},
      max_rows: max_rows,
      apps: %{},
      flows: Journal.flows(dir),
      journal_ok: true
    }

    # no run stays open across a restart (docs/protocol.md "Every run ends")
    state =
      Enum.reduce(open, state, fn r, st ->
        ending = %{
          "kind" => "error",
          "source" => r["source"],
          "address" => Event.address("error", r["source"], r["step"]),
          "run_id" => r["run_id"],
          "step" => r["step"],
          "reason" => "witness restarted"
        }

        put(st, ending)
      end)

    {:ok, state}
  end

  @impl true
  def handle_cast({:publish, event}, state), do: {:noreply, put(state, event)}

  def handle_cast({:max_rows, a, n}, state), do: {:noreply, %{state | max_rows: Map.put(state.max_rows, a, n)}}

  def handle_cast({:app_state, name, mode, s}, state),
    do: {:noreply, %{state | apps: Map.put(state.apps, name, %{"name" => name, "mode" => mode, "state" => s})}}

  @impl true
  def handle_call({:subscribe, pid}, _from, state) do
    ref = Process.monitor(pid)
    {:reply, :ok, %{state | subs: Map.put(state.subs, pid, ref)}}
  end

  def handle_call(:run_id, _from, state) do
    ids = state.ids + 1
    {:reply, "r#{state.boot}-#{ids}", %{state | ids: ids}}
  end

  def handle_call(:snapshot, _from, state) do
    snap = %{
      "sequence" => state.seq,
      "runs" => state.runs |> Map.values() |> Enum.sort_by(& &1["sequence"]),
      "terminal" =>
        for({{source, stream}, lines} <- Enum.sort(state.tail), do: %{"source" => source, "stream" => stream, "lines" => lines}),
      "mirrors" => state.mirrors |> Enum.sort() |> Enum.map(fn {_, m} -> Map.delete(m, "sequence") end),
      "applications" => state.apps |> Enum.sort() |> Enum.map(&elem(&1, 1)),
      "flows" => state.flows |> Enum.sort() |> Enum.map(&elem(&1, 1))
    }

    {:reply, snap, state}
  end

  @impl true
  def handle_info({:DOWN, _ref, :process, pid, _}, state), do: {:noreply, %{state | subs: Map.delete(state.subs, pid)}}

  defp put(state, event) do
    seq = state.seq + 1
    event = Map.merge(event, %{"schema" => Event.schema(), "sequence" => seq, "time" => Event.now()})
    state = %{state | seq: seq} |> journal(event) |> remember(event)
    frame = Event.frame(event)
    for pid <- Map.keys(state.subs), do: send(pid, {:witness_frame, frame})
    state
  end

  defp journal(state, event) do
    case Journal.append(state.dir, event) do
      :ok ->
        %{state | journal_ok: true}

      {:error, reason} ->
        if state.journal_ok, do: IO.puts(:stderr, "witness: cannot write the journal in #{state.dir}: #{inspect(reason)}")
        %{state | journal_ok: false}
    end
  end

  defp remember(state, %{"kind" => "running", "run_id" => id} = e), do: %{state | runs: Map.put(state.runs, id, e)}

  defp remember(state, %{"kind" => k, "run_id" => id}) when k in ["completed", "error"],
    do: %{state | runs: Map.delete(state.runs, id)}

  defp remember(state, %{"kind" => "terminal", "source" => s, "stream" => st, "lines" => ls}) do
    key = {s, st}
    kept = Map.get(state.tail, key, []) ++ ls
    %{state | tail: Map.put(state.tail, key, Enum.take(kept, -@tail))}
  end

  defp remember(state, %{"kind" => "matrix", "address" => a, "op" => op} = e) do
    max = Map.get(state.max_rows, a, 5000)

    m =
      case {op, Map.get(state.mirrors, a)} do
        {"append", %{} = prev} ->
          rows = prev["rows"] ++ e["rows"]
          drop = max(length(rows) - max, 0)

          Map.merge(e, %{
            "op" => "reset",
            "rows" => Enum.drop(rows, drop),
            "truncated" => prev["truncated"] + e["truncated"] + drop
          })
          # the hash was of the file at the last reset; after appends there is none
          |> Map.delete("sha256")

        _ ->
          e
      end

    %{state | mirrors: Map.put(state.mirrors, a, m)}
  end

  # the status set last of each step of each work
  defp remember(state, %{"kind" => "flow", "source" => w, "step" => n} = e), do: %{state | flows: Map.put(state.flows, {w, n}, e)}

  defp remember(state, _), do: state
end
