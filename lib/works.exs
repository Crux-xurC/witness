Code.require_file("event.exs", __DIR__)
Code.require_file("work.exs", __DIR__)
Code.require_file("hub.exs", __DIR__)
Code.require_file("mirror.exs", __DIR__)
Code.require_file("app.exs", __DIR__)

defmodule Witness.Works do
  @moduledoc """
  The works witness may watch (the configuration's `"works"`, docs/work.md): `open/2` starts what a
  work's file says to watch (its applications and mirrors, sources `<work>.<name>`, and the mirrors
  of its targets' pane logs) under witness's supervisor; `close/2` stops them; `flow/4` publishes a
  step's status as a `flow` event.

  Only a work whose file is listed can be opened, and only by its name: a connection can never make
  witness run a file it names. A work file is read when it is opened (and for `flow/4`, to find the
  step's target), so an edit is seen then.
  """

  use GenServer

  alias Witness.{Event, Hub, Work}

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))

  def open(works \\ __MODULE__, name), do: GenServer.call(works, {:open, name}, 15_000)
  def close(works \\ __MODULE__, name), do: GenServer.call(works, {:close, name}, 15_000)
  def flow(works \\ __MODULE__, name, step, status), do: GenServer.call(works, {:flow, name, step, status})

  @impl true
  def init(opts) do
    {:ok,
     %{
       paths: Keyword.get(opts, :paths, []),
       sup: Keyword.get(opts, :sup, Witness.Supervisor),
       hub: Keyword.get(opts, :hub, Hub),
       open: %{}
     }}
  end

  @impl true
  def handle_call({:open, name}, _from, state) do
    cond do
      not Work.name?(name) -> {:reply, {:error, "not a work name: #{inspect(name)}"}, state}
      Map.has_key?(state.open, name) -> {:reply, {:ok, %{"name" => name, "opened" => false, "problems" => []}}, state}
      true ->
        case find(state.paths, name) do
          {:ok, work} ->
            ids = start(state, work)
            {:reply, {:ok, %{"name" => name, "opened" => true, "problems" => work.problems}}, %{state | open: Map.put(state.open, name, ids)}}

          {:error, why} ->
            {:reply, {:error, why}, state}
        end
    end
  end

  def handle_call({:close, name}, _from, state) do
    case Map.pop(state.open, name) do
      {nil, _} ->
        {:reply, {:ok, %{"name" => name, "closed" => false}}, state}

      {ids, open} ->
        for id <- ids do
          Supervisor.terminate_child(state.sup, id)
          Supervisor.delete_child(state.sup, id)
        end

        {:reply, {:ok, %{"name" => name, "closed" => true}}, %{state | open: open}}
    end
  end

  def handle_call({:flow, name, step, status}, _from, state) do
    cond do
      not Map.has_key?(state.open, name) -> {:reply, {:error, "the work #{inspect(name)} is not open (work/open first)"}, state}
      not (is_integer(step) and step >= 1) -> {:reply, {:error, "step must be an integer ≥ 1"}, state}
      status not in Work.statuses() -> {:reply, {:error, "status must be one of #{Enum.join(Work.statuses(), ", ")}"}, state}
      true ->
        target =
          case find(state.paths, name) do
            {:ok, w} -> (Work.find(w, step) || %{target: nil}).target
            _ -> nil
          end

        e = %{"kind" => "flow", "source" => name, "address" => Event.address("flow", name, "#{step}/#{status}"), "step" => step, "status" => status}
        Hub.publish(state.hub, if(target, do: Map.put(e, "target", target), else: e))
        {:reply, {:ok, %{}}, state}
    end
  end

  defp find(paths, name) do
    Enum.find_value(paths, {:error, "no work #{inspect(name)} among witness's works"}, fn p ->
      case Work.load(p) do
        {:ok, %{name: ^name} = w} -> {:ok, w}
        _ -> nil
      end
    end)
  end

  defp start(state, work) do
    publish = &Hub.publish(state.hub, &1)

    mirrors =
      for m <- work.mirrors do
        Hub.max_rows(state.hub, Event.address("matrix", m.source, m.name), m.max_rows)
        Supervisor.child_spec({Witness.Mirror, %{mirror: m, publish: publish}}, id: {:work, work.name, :mirror, m.source, m.name})
      end

    apps = for a <- work.applications, do: Supervisor.child_spec({Witness.App, %{app: a, hub: state.hub}}, id: {:work, work.name, :app, a.name}, restart: :temporary)

    for c <- mirrors ++ apps, reduce: [] do
      ids ->
        case Supervisor.start_child(state.sup, c) do
          {:ok, _} -> ids ++ [c.id]
          {:error, reason} -> IO.puts(:stderr, "witness: work #{work.name}: #{inspect(c.id)}: #{inspect(reason)}"); ids
        end
    end
  end
end
