defmodule Witness.Journal do
  @moduledoc """
  The journal: every event, one JSON object a line, in `<dir>/<YYYY-MM-DD>.jsonl` (UTC days). Plain
  functions; `Witness.Hub` is the only writer.

  A mirror's rows are not written (a mirror can be dropped at any time), only that it changed.
  On start the journal gives the last sequence and the runs still open (`recover/1`), so sequences
  carry on and no run stays `running` across a restart.
  """

  def file(dir, date \\ Date.utc_today()), do: Path.join(dir, Date.to_iso8601(date) <> ".jsonl")

  @doc "Appends an event. A write that fails is returned, not raised: the caller keeps running."
  def append(dir, event) do
    line = event |> for_journal() |> JSON.encode!()

    with :ok <- File.mkdir_p(dir) do
      File.write(file(dir), line <> "\n", [:append])
    end
  end

  defp for_journal(%{"kind" => "matrix"} = e) do
    e |> Map.delete("rows") |> Map.put("row_count", length(Map.get(e, "rows", [])))
  end

  defp for_journal(e), do: e

  @doc "The journal's files, oldest first."
  def files(dir) do
    case File.ls(dir) do
      {:ok, names} -> names |> Enum.filter(&Regex.match?(~r/\A\d{4}-\d{2}-\d{2}\.jsonl\z/, &1)) |> Enum.sort() |> Enum.map(&Path.join(dir, &1))
      {:error, _} -> []
    end
  end

  @doc """
  `{last_sequence, open_runs}` from the journal: open runs are `running` events without a later
  `completed` / `error` of the same `run_id`, oldest first. Unreadable lines are skipped.
  """
  def recover(dir) do
    {seq, open} =
      dir
      |> files()
      |> Enum.flat_map(&lines/1)
      |> Enum.reduce({0, %{}}, fn e, {seq, open} ->
        seq = max(seq, e["sequence"] || 0)

        open =
          case e do
            %{"kind" => "running", "run_id" => id} -> Map.put(open, id, e)
            %{"kind" => k, "run_id" => id} when k in ["completed", "error"] -> Map.delete(open, id)
            _ -> open
          end

        {seq, open}
      end)

    {seq, open |> Map.values() |> Enum.sort_by(& &1["sequence"])}
  end

  @doc "The last `flow` event of each step of each work in the journal (a restart keeps where people were)."
  def flows(dir) do
    dir
    |> files()
    |> Enum.flat_map(&lines/1)
    |> Enum.reduce(%{}, fn
      %{"kind" => "flow", "source" => w, "step" => n} = e, acc -> Map.put(acc, {w, n}, e)
      _, acc -> acc
    end)
  end

  defp lines(path) do
    path
    |> File.stream!()
    |> Enum.flat_map(fn line ->
      case JSON.decode(line) do
        {:ok, %{} = e} -> [e]
        _ -> []
      end
    end)
  rescue
    _ -> []
  end

  @doc "Deletes the files older than `keep_days` days (counting today)."
  def prune(dir, keep_days, today \\ Date.utc_today()) do
    cutoff = Date.add(today, -(keep_days - 1))

    for f <- files(dir),
        {:ok, d} = Date.from_iso8601(Path.basename(f, ".jsonl")),
        Date.compare(d, cutoff) == :lt do
      File.rm(f)
      f
    end
  end
end
