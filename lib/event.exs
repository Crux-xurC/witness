defmodule Witness.Event do
  @moduledoc """
  The shape of events (docs/protocol.md): addresses, segment checks, times, and the JSON-RPC envelope.
  Pure.
  """

  @schema 1
  @kinds ~w(running completed error terminal matrix flow)
  @segment ~r/\A[A-Za-z0-9_.\-]+\z/

  def schema, do: @schema
  def kinds, do: @kinds

  @doc "Whether `s` is one segment of an address."
  def segment?(s) when is_binary(s), do: Regex.match?(@segment, s)
  def segment?(_), do: false

  @doc "Whether `s` is a path: segments joined by `/`."
  def path?(s) when is_binary(s), do: s != "" and Enum.all?(String.split(s, "/"), &segment?/1)
  def path?(_), do: false

  @doc "`<kind>:<source>/<path>`."
  def address(kind, source, path) when kind in @kinds, do: "#{kind}:#{source}/#{path}"

  @doc "UTC, ISO 8601 with milliseconds."
  def now, do: DateTime.utc_now() |> DateTime.truncate(:millisecond) |> DateTime.to_iso8601()

  def from_posix(secs) when is_integer(secs),
    do: secs |> DateTime.from_unix!() |> DateTime.to_iso8601()

  @doc "The notification frame of an event."
  def frame(event), do: JSON.encode!(%{"jsonrpc" => "2.0", "method" => "witness/event", "params" => event})
end
