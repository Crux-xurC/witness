defmodule Witness.TUI.Client do
  @moduledoc """
  `witness tui`'s connection to witness (gun, a WebSocket to 127.0.0.1:<port>/): `work/open`,
  `work/close`, `flow/status`. Connected when first needed and again after a failure; the events witness
  sends to every connection are dropped here. A witness that is not running is an answer
  (`{:error, ...}`), never a crash: the window works without it.
  """

  use GenServer

  def start_link(port), do: GenServer.start_link(__MODULE__, port)

  def call(c, method, params), do: GenServer.call(c, {:call, method, params}, 8000)

  @impl true
  def init(port), do: {:ok, %{port: port, gun: nil, stream: nil, id: 0, waiting: %{}}}

  @impl true
  def handle_call({:call, m, p}, from, state) do
    case connect(state) do
      {:ok, st} ->
        id = st.id + 1
        :gun.ws_send(st.gun, st.stream, {:text, JSON.encode!(%{"jsonrpc" => "2.0", "id" => id, "method" => m, "params" => p})})
        Process.send_after(self(), {:late, id}, 5000)
        {:noreply, %{st | id: id, waiting: Map.put(st.waiting, id, from)}}

      {:error, why} ->
        {:reply, {:error, why}, state}
    end
  end

  defp connect(%{gun: g} = st) when g != nil, do: {:ok, st}

  defp connect(st) do
    with {:ok, g} <- :gun.open(~c"127.0.0.1", st.port, %{protocols: [:http], retry: 0}),
         {:ok, _} <- :gun.await_up(g, 1500) do
      s = :gun.ws_upgrade(g, "/")

      receive do
        {:gun_upgrade, ^g, ^s, _, _} -> {:ok, %{st | gun: g, stream: s}}
        {:gun_response, ^g, ^s, _, status, _} -> :gun.close(g); {:error, "witness refused (HTTP #{status})"}
      after
        1500 -> :gun.close(g); {:error, "witness did not answer"}
      end
    else
      _ -> {:error, "witness is not running on port #{st.port}"}
    end
  end

  @impl true
  def handle_info({:gun_ws, _, _, {:text, t}}, state) do
    case JSON.decode(t) do
      {:ok, %{"id" => id} = r} when is_map_key(state.waiting, id) ->
        {from, waiting} = Map.pop(state.waiting, id)
        GenServer.reply(from, if(r["error"], do: {:error, r["error"]["message"]}, else: {:ok, r["result"]}))
        {:noreply, %{state | waiting: waiting}}

      _ ->
        {:noreply, state}
    end
  end

  def handle_info({:late, id}, state) do
    case Map.pop(state.waiting, id) do
      {nil, _} -> {:noreply, state}
      {from, waiting} -> GenServer.reply(from, {:error, "witness did not answer"}); {:noreply, %{state | waiting: waiting}}
    end
  end

  def handle_info({:gun_down, g, _, _, _}, %{gun: g} = state) do
    :gun.close(g)
    for {_, from} <- state.waiting, do: GenServer.reply(from, {:error, "the connection to witness was lost"})
    {:noreply, %{state | gun: nil, stream: nil, waiting: %{}}}
  end

  def handle_info(_, state), do: {:noreply, state}
end
