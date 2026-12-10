Code.require_file("event.exs", __DIR__)

defmodule Witness.Mirror do
  @moduledoc """
  One mirror: reads a file at an interval and publishes what changed as `matrix` events
  (docs/protocol.md). Read only: the file is opened for reading and nothing else.

  `look/2` is the pure-ish step (it reads the file, keeps no process state) the tests drive; the
  GenServer only repeats it.
  """

  use GenServer

  alias Witness.Event

  @head 4096

  def start_link(spec), do: GenServer.start_link(__MODULE__, spec)

  @impl true
  def init(%{mirror: m, publish: publish}) do
    send(self(), :look)
    {:ok, %{mirror: m, publish: publish, seen: nil}}
  end

  @impl true
  def handle_info(:look, %{mirror: m} = state) do
    {fields, seen} = look(m, state.seen)
    if fields, do: state.publish.(event(m, fields))
    Process.send_after(self(), :look, m.interval_ms)
    {:noreply, %{state | seen: seen}}
  end

  defp event(m, fields) do
    Map.merge(fields, %{
      "kind" => "matrix",
      "source" => m.source,
      "address" => Event.address("matrix", m.source, m.name),
      "path" => m.path,
      "format" => m.format,
      "read_at" => Event.now()
    })
  end

  @doc """
  One look at the file. `seen` is what the last look kept (`nil` at first, `:gone` when the file was
  missing). Returns `{fields | nil, seen}`: the event's own fields when something is to be sent.
  """
  def look(m, seen) do
    case File.stat(m.path, time: :posix) do
      {:ok, %{type: :regular} = st} -> changed(m, st, seen)
      {:ok, _} -> gone(seen, "not a regular file")
      {:error, reason} -> gone(seen, :file.format_error(reason) |> to_string())
    end
  end

  defp gone(:gone, _), do: {nil, :gone}

  defp gone(_, reason),
    do: {%{"op" => "gone", "rows" => [], "reason" => reason, "truncated" => 0}, :gone}

  # nothing changed
  defp changed(_m, st, %{size: size, mtime: mtime, inode: inode} = seen)
       when st.size == size and st.mtime == mtime and st.inode == inode,
       do: {nil, seen}

  defp changed(%{format: "json"} = m, st, seen) do
    case read_all(m.path) do
      {:ok, data} ->
        case JSON.decode(data) do
          {:ok, doc} -> reset(m, st, data, if(is_list(doc), do: doc, else: [doc]))
          # being written: try again at the next look, from the same `seen`
          {:error, _} -> {nil, seen}
        end

      {:error, reason} ->
        gone(seen, reason)
    end
  end

  defp changed(m, st, seen) do
    if appendable?(m, st, seen) do
      append(m, st, seen)
    else
      case read_all(m.path) do
        {:ok, data} ->
          {complete, _rest} = complete_part(data)
          reset(m, st, data, rows(m, lines(complete)), byte_size(complete))

        {:error, reason} ->
          gone(seen, reason)
      end
    end
  end

  defp appendable?(m, st, %{inode: inode, offset: offset, head: head}) do
    st.inode == inode and st.size >= offset and head_of(m.path, min(offset, @head)) == head
  end

  defp appendable?(_, _, _), do: false

  defp append(m, st, seen) do
    with {:ok, io} <- File.open(m.path, [:read, :binary]),
         data <- read_from(io, seen.offset) do
      {complete, _rest} = complete_part(data)
      offset = seen.offset + byte_size(complete)
      seen = %{seen | size: st.size, mtime: st.mtime, offset: offset, head: head_of(m.path, min(offset, @head))}

      case rows(m, lines(complete)) do
        [] -> {nil, seen}
        rs -> {fields("append", st, cap(rs, m.max_rows)), seen}
      end
    else
      {:error, reason} -> gone(seen, :file.format_error(reason) |> to_string())
    end
  end

  defp read_from(io, offset) do
    {:ok, _} = :file.position(io, offset)

    case IO.binread(io, :eof) do
      data when is_binary(data) -> data
      _ -> ""
    end
  after
    File.close(io)
  end

  defp reset(m, st, data, rows, offset \\ nil) do
    offset = offset || byte_size(data)
    f = fields("reset", st, cap(rows, m.max_rows)) |> Map.put("sha256", Base.encode16(:crypto.hash(:sha256, data), case: :lower))
    {f, %{size: st.size, mtime: st.mtime, inode: st.inode, offset: offset, head: binary_part(data, 0, min(offset, @head))}}
  end

  defp fields(op, st, {rows, truncated}),
    do: %{"op" => op, "rows" => rows, "truncated" => truncated, "mtime" => Event.from_posix(st.mtime), "size" => st.size}

  defp cap(rows, max) do
    n = length(rows)
    if n > max, do: {Enum.drop(rows, n - max), n - max}, else: {rows, 0}
  end

  defp read_all(path) do
    case File.read(path) do
      {:ok, data} -> {:ok, data}
      {:error, reason} -> {:error, :file.format_error(reason) |> to_string()}
    end
  end

  defp head_of(_path, 0), do: ""

  defp head_of(path, n) do
    case File.open(path, [:read, :binary], &IO.binread(&1, n)) do
      {:ok, data} when is_binary(data) -> data
      _ -> nil
    end
  end

  # the part up to the last newline, and the rest (a line still being written)
  defp complete_part(data) do
    case :binary.matches(data, "\n") do
      [] -> {"", data}
      ms -> {pos, 1} = List.last(ms); {binary_part(data, 0, pos + 1), binary_part(data, pos + 1, byte_size(data) - pos - 1)}
    end
  end

  defp lines(""), do: []
  defp lines(complete), do: complete |> String.split("\n") |> Enum.drop(-1) |> Enum.map(&String.trim_trailing(&1, "\r")) |> Enum.map(&valid/1)

  defp valid(s), do: if(String.valid?(s), do: s, else: s |> String.chunk(:valid) |> Enum.map_join(&if(String.valid?(&1), do: &1, else: "�")))

  defp rows(%{format: "lines", ansi: true}, lines), do: Enum.map(lines, &plain/1)
  defp rows(%{format: "lines"}, lines), do: lines
  defp rows(%{format: "jsonl"}, lines), do: lines |> Enum.reject(&(String.trim(&1) == "")) |> Enum.map(&row/1)

  @doc """
  A terminal's line as text (`"ansi": "strip"`, the panes' logs of `witness tui`): escape sequences
  (CSI, OSC, others) and control characters taken out; of a line redrawn with carriage returns, what
  was drawn last.
  """
  def plain(line) do
    line
    |> String.replace(~r/\e\][^\a\e]*(\a|\e\\)?/u, "")
    |> String.replace(~r/\e\[[0-?]*[ -\/]*[@-~]/u, "")
    |> String.replace(~r/\e[@-_]?/u, "")
    |> String.split("\r")
    |> Enum.reject(&(&1 == ""))
    |> List.last("")
    |> String.replace(~r/[\x00-\x08\x0b-\x1f\x7f]/u, "")
  end

  defp row(line) do
    case JSON.decode(line) do
      {:ok, v} -> v
      {:error, _} -> %{"witness_unparsed" => line}
    end
  end
end
