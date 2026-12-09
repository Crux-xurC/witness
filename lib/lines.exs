Code.require_file("event.exs", __DIR__)

defmodule Witness.Lines do
  @moduledoc """
  Splitting a process's output into lines, and telling a tool's events (`"adapter": "ndjson"`,
  docs/protocol.md "Events from a tool") from terminal output. Pure.
  """

  alias Witness.Event

  @max_line 4096

  @doc """
  Appends `data` to the unfinished `rest` and returns `{complete_lines, rest}`. Only lines ending with
  `\\n` are complete; a trailing `\\r` is dropped. Bytes that are not UTF-8 are replaced, so every line
  can go into JSON.
  """
  def split(rest, data) do
    parts = String.split(rest <> data, "\n")
    {done, [rest]} = Enum.split(parts, -1)
    {Enum.map(done, &clean/1), rest}
  end

  @doc "The unfinished rest as a last line (when the process ended), or nothing."
  def flush(""), do: []
  def flush(rest), do: [clean(rest)]

  defp clean(line) do
    line = line |> String.trim_trailing("\r") |> valid()
    if String.length(line) > @max_line, do: String.slice(line, 0, @max_line) <> "…", else: line
  end

  defp valid(s) do
    if String.valid?(s), do: s, else: s |> String.chunk(:valid) |> Enum.map_join(&if(String.valid?(&1), do: &1, else: "�"))
  end

  @doc """
  A line of an ndjson tool: `{:event, kind, step, run, extra}` when it is a valid event, `:text`
  otherwise. `extra` holds `reason` for an error.
  """
  def tool_event(line) do
    with true <- String.starts_with?(line, "{"),
         {:ok, %{"witness" => 1} = obj} <- JSON.decode(line),
         kind when kind in ["running", "completed", "error"] <- obj["kind"],
         step when is_binary(step) <- obj["step"],
         true <- Event.path?(step) and step != "process",
         run when is_binary(run) and run != "" <- obj["run"] do
      extra = if is_binary(obj["reason"]), do: %{"reason" => obj["reason"]}, else: %{}
      {:event, kind, step, run, extra}
    else
      _ -> :text
    end
  end
end
