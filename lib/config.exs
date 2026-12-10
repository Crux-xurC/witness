Code.require_file("event.exs", __DIR__)

defmodule Witness.Config do
  @moduledoc """
  The configuration (`applications.json`, see README.md) -> a normalized map. Pure except `load/1`.

  A bad top-level shape is fatal; a bad application or mirror is dropped with a problem string, so one
  mistake does not keep the others from running. Names must be unique across applications and
  mirrors' sources are free (a mirror usually shares its source with the application writing the file).
  """

  alias Witness.Event

  @default_port 4500
  @default_interval 1000
  @default_max_rows 5000
  @formats ~w(jsonl json lines)
  @adapters ~w(none ndjson)

  @doc "The directory witness keeps its state in (the journal, the work locks, the panes' logs)."
  def state_dir do
    state = System.get_env("XDG_STATE_HOME") || Path.join([System.user_home!(), ".local", "state"])
    Path.join(state, "witness")
  end

  @doc "witness's own configuration directory (applications.json, and the TUI's bindings.json / commands.json laid over the defaults)."
  def config_dir do
    base = System.get_env("XDG_CONFIG_HOME") || Path.join(System.user_home!(), ".config")
    Path.join(base, "witness")
  end

  def default_path do
    base = System.get_env("XDG_CONFIG_HOME") || Path.join(System.user_home!(), ".config")
    Path.join([base, "witness", "applications.json"])
  end

  def load(path) do
    with {:ok, text} <- File.read(path),
         {:ok, doc} <- decode(text) do
      normalize(doc, Path.dirname(Path.expand(path)))
    else
      {:error, :enoent} -> {:error, "#{path}: no such file"}
      {:error, reason} when is_atom(reason) -> {:error, "#{path}: #{:file.format_error(reason)}"}
      {:error, reason} -> {:error, "#{path}: #{reason}"}
    end
  end

  defp decode(text) do
    case JSON.decode(text) do
      {:ok, doc} -> {:ok, doc}
      {:error, e} -> {:error, "not JSON (#{inspect(e)})"}
    end
  end

  @doc "`base` resolves relative `cwd`s and mirror paths (the configuration file's directory)."
  def normalize(doc, base \\ File.cwd!())

  def normalize(doc, base) when is_map(doc) do
    port = Map.get(doc, "port", @default_port)

    if not (is_integer(port) and port > 0 and port < 65536) do
      {:error, ~s("port" must be an integer between 1 and 65535)}
    else
      {apps, p1} = each(Map.get(doc, "applications", []), "application", &app(&1, base))
      {mirrors, p2} = each(Map.get(doc, "mirrors", []), "mirror", &mirror(&1, base))
      {apps, p3} = unique(apps, "application")
      {mirrors, p4} = unique(mirrors, "mirror")
      {works, p5} = works(Map.get(doc, "works", []), base)

      {:ok,
       %{
         port: port,
         journal_dir: journal_dir(Map.get(doc, "journal"), base),
         keep_days: keep_days(Map.get(doc, "keep_days", 7)),
         applications: apps,
         mirrors: mirrors,
         works: works,
         problems: p1 ++ p2 ++ p3 ++ p4 ++ p5
       }}
    end
  end

  def normalize(_, _), do: {:error, "the configuration is not a JSON object"}

  # the work files a client may ask witness to watch (docs/work.md); read when one is opened
  defp works(list, base) when is_list(list) do
    {oks, probs} = Enum.split_with(list, &(is_binary(&1) and &1 != ""))
    {Enum.map(oks, &Path.expand(&1, base)), Enum.map(probs, &"works: #{inspect(&1)} is not a path")}
  end

  defp works(_, _), do: {[], ["works: must be an array of paths"]}

  @doc "Applications and mirrors of a list (a configuration's, or a work's `watch`): `{items, problems}`."
  def watch(apps, mirrors, base) do
    {a, p1} = each(apps || [], "application", &app(&1, base))
    {m, p2} = each(mirrors || [], "mirror", &mirror(&1, base))
    {a, p3} = unique(a, "application")
    {m, p4} = unique(m, "mirror")
    {a, m, p1 ++ p2 ++ p3 ++ p4}
  end

  defp each(list, what, f) when is_list(list) do
    {oks, probs} =
      list
      |> Enum.with_index()
      |> Enum.reduce({[], []}, fn {raw, i}, {oks, probs} ->
        case f.(raw) do
          {:ok, x} -> {[x | oks], probs}
          {:error, why} -> {oks, ["#{what} #{i}: #{why}" | probs]}
        end
      end)

    {Enum.reverse(oks), Enum.reverse(probs)}
  end

  defp each(_, what, _), do: {[], ["#{what}s: must be an array"]}

  defp unique(items, what) do
    {kept, probs, _} =
      Enum.reduce(items, {[], [], MapSet.new()}, fn x, {kept, probs, seen} ->
        if MapSet.member?(seen, x.name),
          do: {kept, ["#{what} #{inspect(x.name)}: the name is used twice; the second is dropped" | probs], seen},
          else: {[x | kept], probs, MapSet.put(seen, x.name)}
      end)

    {Enum.reverse(kept), Enum.reverse(probs)}
  end

  defp app(%{} = raw, base) do
    name = raw["name"]
    mode = Map.get(raw, "mode", "managed")
    cmd = raw["command"]
    adapter = Map.get(raw, "adapter", "none")
    env = Map.get(raw, "env", %{})

    cond do
      not Event.segment?(name) -> {:error, ~s("name" must be letters, digits, "_", "." or "-")}
      mode != "managed" -> {:error, ~s{"mode" must be "managed" (attach is not made yet)}}
      not (is_list(cmd) and cmd != [] and Enum.all?(cmd, &is_binary/1)) -> {:error, ~s("command" must be a non-empty array of strings)}
      adapter not in @adapters -> {:error, ~s("adapter" must be one of #{Enum.join(@adapters, ", ")})}
      not (is_map(env) and Enum.all?(env, fn {_, v} -> is_binary(v) end)) -> {:error, ~s("env" must be an object of strings)}
      true ->
        {:ok,
         %{
           name: name,
           mode: :managed,
           command: cmd,
           cwd: if(is_binary(raw["cwd"]), do: Path.expand(raw["cwd"], base), else: base),
           env: env,
           adapter: adapter
         }}
    end
  end

  defp app(_, _), do: {:error, "must be an object"}

  defp mirror(%{} = raw, base) do
    name = raw["name"]
    source = raw["source"]
    path = raw["path"]
    format = Map.get(raw, "format", "jsonl")
    interval = Map.get(raw, "interval_ms", @default_interval)
    max_rows = Map.get(raw, "max_rows", @default_max_rows)

    cond do
      not Event.segment?(name) -> {:error, ~s("name" must be letters, digits, "_", "." or "-")}
      not Event.segment?(source) -> {:error, ~s("source" must be letters, digits, "_", "." or "-")}
      not (is_binary(path) and path != "") -> {:error, ~s("path" must be a non-empty string)}
      format not in @formats -> {:error, ~s("format" must be one of #{Enum.join(@formats, ", ")})}
      not (is_integer(interval) and interval >= 100) -> {:error, ~s("interval_ms" must be an integer of at least 100)}
      not (is_integer(max_rows) and max_rows > 0) -> {:error, ~s("max_rows" must be a positive integer)}
      true ->
        {:ok,
         %{name: name, source: source, path: Path.expand(path, base), format: format, interval_ms: interval, max_rows: max_rows,
           ansi: raw["ansi"] == "strip"}}
    end
  end

  defp mirror(_, _), do: {:error, "must be an object"}

  defp journal_dir(dir, base) when is_binary(dir) and dir != "", do: Path.expand(dir, base)

  defp journal_dir(_, _), do: Path.join(state_dir(), "journal")

  defp keep_days(n) when is_integer(n) and n > 0, do: n
  defp keep_days(_), do: 7
end
