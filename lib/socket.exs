Code.require_file("hub.exs", __DIR__)
Code.require_file("works.exs", __DIR__)

defmodule Witness.Socket do
  @moduledoc """
  The WebSocket entry (docs/protocol.md "Transport", "Requests"), one `:cowboy_websocket` a
  connection. It subscribes to the hub, sends every event frame on, and answers `initialize` and
  `snapshot`, and the works' requests (`work/open`, `work/close`, `flow/status`, docs/work.md). Nothing
  a connection sends reaches an application.

  Origin: a handshake without `Origin` is accepted (tezcatl's relay, local programs); one with an
  `Origin` only if it is listed in `WITNESS_ALLOWED_ORIGINS` -- a page in a browser on this machine
  could otherwise dial the socket (the same rule as Xipe Totec's `xipe start`).
  """

  @behaviour :cowboy_websocket

  alias Witness.Hub

  @version "0.2.0"
  def version, do: @version

  @impl true
  def init(req, opts) do
    case check_origin(:cowboy_req.header("origin", req, :undefined)) do
      :ok ->
        {:cowboy_websocket, req, %{hub: Keyword.get(opts, :hub, Hub), works: Keyword.get(opts, :works, Witness.Works)},
         %{idle_timeout: :infinity}}

      {:error, origin} ->
        IO.puts(:stderr, "witness: rejected a connection from Origin #{inspect(origin)} (WITNESS_ALLOWED_ORIGINS)")
        {:ok, :cowboy_req.reply(403, %{"content-type" => "text/plain"}, "forbidden origin\n", req), nil}
    end
  end

  def check_origin(origin, allowed \\ allowed_origins())
  def check_origin(:undefined, _), do: :ok
  def check_origin(origin, allowed), do: if(origin in allowed, do: :ok, else: {:error, origin})

  defp allowed_origins do
    (System.get_env("WITNESS_ALLOWED_ORIGINS") || "") |> String.split(",") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))
  end

  @impl true
  def websocket_init(state) do
    :ok = Hub.subscribe(state.hub, self())
    {[], state}
  end

  @impl true
  def websocket_handle({:text, text}, state), do: {answer(text, state.hub, state.works), state}
  def websocket_handle(_, state), do: {[], state}

  @impl true
  def websocket_info({:witness_frame, frame}, state), do: {[{:text, frame}], state}
  def websocket_info(_, state), do: {[], state}

  @doc "The frames answering one received text frame (pure except `snapshot`)."
  def answer(text, hub, works \\ Witness.Works) do
    case JSON.decode(text) do
      {:ok, %{"jsonrpc" => "2.0", "method" => m} = req} when is_binary(m) ->
        if Map.has_key?(req, "id"), do: [{:text, respond(req["id"], call(m, params(req), hub, works))}], else: []

      {:ok, _} ->
        [{:text, respond(nil, {:error, -32600, "invalid request"})}]

      {:error, _} ->
        [{:text, respond(nil, {:error, -32700, "parse error"})}]
    end
  end

  defp params(%{"params" => %{} = p}), do: p
  defp params(_), do: %{}

  defp call("initialize", _, _hub, _), do: {:ok, %{"name" => "witness", "version" => @version, "schema" => 1}}
  defp call("snapshot", _, hub, _), do: {:ok, Hub.snapshot(hub)}
  defp call("work/open", p, _, works), do: works_call(fn -> Witness.Works.open(works, p["name"]) end)
  defp call("work/close", p, _, works), do: works_call(fn -> Witness.Works.close(works, p["name"]) end)
  defp call("flow/status", p, _, works), do: works_call(fn -> Witness.Works.flow(works, p["work"], p["step"], p["status"]) end)
  defp call(m, _, _hub, _), do: {:error, -32601, "no such method: #{m}"}

  defp works_call(f) do
    case f.() do
      {:ok, r} -> {:ok, r}
      {:error, why} -> {:error, -32602, why}
    end
  catch
    :exit, _ -> {:error, -32603, "the works are not running"}
  end

  defp respond(id, {:ok, result}), do: JSON.encode!(%{"jsonrpc" => "2.0", "id" => id, "result" => result})

  defp respond(id, {:error, code, msg}),
    do: JSON.encode!(%{"jsonrpc" => "2.0", "id" => id, "error" => %{"code" => code, "message" => msg}})
end
