Code.require_file("event.exs", __DIR__)
Code.require_file("config.exs", __DIR__)

defmodule Witness.Work do
  @moduledoc """
  A work file (docs/work.md): its targets, its flow of steps and what witness watches while it is open.
  Used by witness (to watch a work) and by `witness tui` (to show it and write statuses back). Pure
  except `load/1`, `read_doc/1` and `write_doc/2`.

  The raw document is kept beside the normalized work: a status is written into the raw document, so a
  step left out for a mistake, or a key this version does not know, is written back as it was.
  """

  alias Witness.Config

  @statuses ~w(todo doing done stopped)
  @name ~r/\A[A-Za-z0-9_\-]+\z/

  def statuses, do: @statuses
  def name?(s) when is_binary(s), do: Regex.match?(@name, s)
  def name?(_), do: false

  @doc "Where `witness tui` writes a target's output (and witness mirrors it from)."
  def pane_log(work, target), do: Path.join([Config.state_dir(), "panes", work, target <> ".log"])
  def pane_dir(work), do: Path.join([Config.state_dir(), "panes", work])

  def load(path) do
    with {:ok, doc} <- read_doc(path) do
      normalize(doc, Path.expand(path))
    end
  end

  def read_doc(path) do
    with {:ok, text} <- File.read(path),
         {:ok, doc} <- decode(text) do
      {:ok, doc}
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

  @doc "A raw document -> `{:ok, work}` | `{:error, why}`. `path` is the file's (absolute) path."
  def normalize(doc, path) when is_map(doc) do
    dir = Path.dirname(path)
    name = doc["name"]
    flow = doc["flow"]

    cond do
      doc["version"] != 1 -> {:error, ~s("version" must be 1)}
      not name?(name) -> {:error, ~s("name" must be letters, digits, "_" or "-")}
      not (is_map(flow) and is_list(flow["steps"])) -> {:error, ~s("flow" must be an object with an array "steps")}
      true ->
        {targets, p1} = targets(doc["targets"], dir)
        {steps, p2} = steps(flow["steps"], targets)
        watch = if is_map(doc["watch"]), do: doc["watch"], else: %{}
        {apps, mirrors, p3} = Config.watch(watch["applications"], watch["mirrors"], dir)
        prefix = &"#{name}.#{&1}"
        apps = Enum.map(apps, &%{&1 | name: prefix.(&1.name)})
        mirrors = Enum.map(mirrors, &%{&1 | source: prefix.(&1.source)})

        panes =
          for {id, _} <- targets,
              do: %{name: "pane", source: prefix.(id), path: pane_log(name, id), format: "lines", interval_ms: 1000, max_rows: 2000, ansi: true}

        {:ok,
         %{
           path: path,
           dir: dir,
           name: name,
           targets: targets,
           steps: steps,
           last: last(flow["last"]),
           applications: apps,
           mirrors: mirrors ++ panes,
           map: if(is_binary(doc["map"]), do: doc["map"], else: nil),
           problems: p1 ++ p2 ++ Enum.map(p3, &"watch: #{&1}"),
           doc: doc
         }}
    end
  end

  def normalize(_, _), do: {:error, "the work file is not a JSON object"}

  defp targets(t, dir) when is_map(t) do
    t
    |> Enum.sort()
    |> Enum.reduce({%{}, []}, fn {id, raw}, {ok, probs} ->
      case target(id, raw, dir) do
        {:ok, x} -> {Map.put(ok, id, x), probs}
        {:error, why} -> {ok, probs ++ ["target #{inspect(id)}: #{why}"]}
      end
    end)
  end

  defp targets(nil, _), do: {%{}, []}
  defp targets(_, _), do: {%{}, [~s("targets" must be an object)]}

  defp target(id, %{} = raw, dir) do
    cmd = raw["command"]
    env = Map.get(raw, "env", %{})
    stop = Map.get(raw, "stop", %{})

    cond do
      not name?(id) -> {:error, ~s(the id must be letters, digits, "_" or "-")}
      not (is_nil(cmd) or strings?(cmd)) -> {:error, ~s("command" must be a non-empty array of strings)}
      not (is_map(env) and Enum.all?(env, fn {_, v} -> is_binary(v) end)) -> {:error, ~s("env" must be an object of strings)}
      not is_map(stop) -> {:error, ~s("stop" must be an object)}
      not (is_nil(stop["command"]) or strings?(stop["command"])) -> {:error, ~s("stop.command" must be a non-empty array of strings)}
      not (is_nil(stop["ports"]) or (is_list(stop["ports"]) and Enum.all?(stop["ports"], &(is_integer(&1) and &1 > 0 and &1 < 65536)))) ->
        {:error, ~s("stop.ports" must be an array of port numbers)}
      not (is_nil(stop["wait_ms"]) or (is_integer(stop["wait_ms"]) and stop["wait_ms"] >= 0)) -> {:error, ~s("stop.wait_ms" must be an integer ≥ 0)}
      true ->
        {:ok,
         %{
           id: id,
           name: if(is_binary(raw["name"]) and raw["name"] != "", do: raw["name"], else: id),
           cwd: if(is_binary(raw["cwd"]) and raw["cwd"] != "", do: Path.expand(raw["cwd"], dir), else: dir),
           command: cmd,
           env: env,
           stop: %{command: stop["command"], ports: stop["ports"] || [], wait_ms: stop["wait_ms"] || 3000}
         }}
    end
  end

  defp target(_, _, _), do: {:error, "must be an object"}

  defp strings?(l), do: is_list(l) and l != [] and Enum.all?(l, &is_binary/1)

  defp steps(raw, targets) do
    numbers = raw |> Enum.map(&(is_map(&1) && &1["step"])) |> Enum.filter(&(is_integer(&1) and &1 >= 1))
    twice = numbers |> Enum.frequencies() |> Enum.filter(fn {_, n} -> n > 1 end) |> Enum.map(&elem(&1, 0)) |> MapSet.new()
    known = MapSet.new(numbers)

    {oks, probs} =
      raw
      |> Enum.with_index()
      |> Enum.reduce({[], []}, fn {s, i}, {oks, probs} ->
        case step(s, targets, known, twice) do
          {:ok, x} -> {[x | oks], probs}
          {:error, why} -> {oks, ["step #{(is_map(s) && s["step"]) || "at #{i}"}: #{why}" | probs]}
        end
      end)

    {oks |> Enum.reverse() |> Enum.sort_by(& &1.step), Enum.reverse(probs)}
  end

  defp step(%{} = s, targets, known, twice) do
    n = s["step"]
    status = Map.get(s, "status", "todo")
    next = Map.get(s, "next", %{})

    cond do
      not (is_integer(n) and n >= 1) -> {:error, ~s("step" must be an integer ≥ 1)}
      MapSet.member?(twice, n) -> {:error, "the number is used twice; left out"}
      not Map.has_key?(targets, s["target"]) -> {:error, "no target #{inspect(s["target"])}"}
      status not in @statuses -> {:error, ~s("status" must be one of #{Enum.join(@statuses, ", ")})}
      not is_map(next) -> {:error, ~s("next" must be an object)}
      (bad = Enum.find(next, fn {k, v} -> k not in @statuses or not MapSet.member?(known, v) end)) != nil ->
        {k, v} = bad
        {:error, ~s("next": #{inspect(k)} → #{inspect(v)} is not a status and a step of this flow)}
      true ->
        {:ok, %{step: n, target: s["target"], msg: if(is_binary(s["msg"]), do: s["msg"], else: ""), status: status, next: next}}
    end
  end

  defp step(_, _, _, _), do: {:error, "must be an object"}

  defp last(%{"step" => s, "status" => st} = l) when is_integer(s) and st in @statuses, do: %{step: s, status: st, at: l["at"]}
  defp last(_), do: nil

  @doc "A work given as a name of one of `works`, or a path -> `{:ok, path, name}` (`works`: the paths of the configuration's works)."
  def resolve(w, works) do
    listed =
      Enum.find_value(works, fn p ->
        case load(p) do
          {:ok, %{name: ^w}} -> p
          _ -> nil
        end
      end)

    path = listed || Path.expand(w)

    case load(path) do
      {:ok, work} -> {:ok, path, work.name}
      {:error, why} -> if listed || File.exists?(path), do: {:error, why}, else: {:error, "no work #{inspect(w)} (not among witness's works, not a file)"}
    end
  end

  def find(work, n), do: Enum.find(work.steps, &(&1.step == n))

  @doc "Where giving step `n` the status `status` leads: `next[status]` if the flow has it, else `n`."
  def after_status(work, n, status) do
    case find(work, n) do
      %{next: %{^status => to}} -> if find(work, to), do: to, else: n
      _ -> n
    end
  end

  @doc "Where `/resume` goes: where the last status leads, else step 1 (else the first step)."
  def resume_step(%{last: %{step: s, status: st}} = work) do
    if find(work, s), do: after_status(work, s, st), else: first(work)
  end

  def resume_step(work), do: first(work)

  def first(%{steps: []}), do: nil
  def first(%{steps: steps} = work), do: if(find(work, 1), do: 1, else: hd(steps).step)

  @doc "The step before / after `n` by number (`n` itself at either end)."
  def neighbour(work, n, dir) do
    nums = Enum.map(work.steps, & &1.step)

    case dir do
      :next -> Enum.find(nums, n, &(&1 > n))
      :prev -> nums |> Enum.reverse() |> Enum.find(n, &(&1 < n))
    end
  end

  @doc "The raw document with step `n` given `status` and `flow.last` set; `{:error, why}` if the document has no such step."
  def set_status(doc, n, status, at) when status in @statuses do
    steps = get_in(doc, ["flow", "steps"]) || []

    if Enum.any?(steps, &(is_map(&1) and &1["step"] == n)) do
      steps = Enum.map(steps, fn s -> if is_map(s) and s["step"] == n, do: Map.put(s, "status", status), else: s end)
      flow = doc["flow"] |> Map.put("steps", steps) |> Map.put("last", %{"step" => n, "status" => status, "at" => at})
      {:ok, Map.put(doc, "flow", flow)}
    else
      {:error, "the file has no step #{n} now"}
    end
  end

  @doc "Writes the raw document (to a temporary file, then renamed)."
  def write_doc(path, doc) do
    tmp = path <> ".tmp-#{System.os_time(:millisecond)}"

    with :ok <- File.write(tmp, encode(doc)),
         :ok <- File.rename(tmp, path) do
      :ok
    else
      {:error, reason} ->
        File.rm(tmp)
        {:error, "cannot write #{path}: #{:file.format_error(reason)}"}
    end
  end

  # -- the layout witness tui writes: keys in a fixed order, one line a step and a target ----------

  @top ~w(version name targets flow watch map)
  @step ~w(step target msg status next)
  @target ~w(name cwd command env stop)
  @flow ~w(last steps)

  @doc "The document as witness tui writes it (docs/work.md)."
  def encode(doc) do
    body =
      ordered(doc, @top)
      |> Enum.map(fn {k, v} -> "  #{key(k)}: " <> top_value(k, v) end)
      |> Enum.join(",\n")

    "{\n" <> body <> "\n}\n"
  end

  defp top_value("targets", t) when is_map(t) and map_size(t) > 0 do
    rows = t |> Enum.sort() |> Enum.map(fn {id, v} -> "    #{key(id)}: " <> one_line(v, @target) end)
    "{\n" <> Enum.join(rows, ",\n") <> "\n  }"
  end

  defp top_value("flow", f) when is_map(f) do
    rows =
      ordered(f, @flow)
      |> Enum.map(fn
        {"steps", steps} when is_list(steps) and steps != [] ->
          "    \"steps\": [\n" <> Enum.map_join(steps, ",\n", &("      " <> one_line(&1, @step))) <> "\n    ]"

        {k, v} ->
          "    #{key(k)}: " <> one_line(v, [])
      end)

    "{\n" <> Enum.join(rows, ",\n") <> "\n  }"
  end

  defp top_value(_, v), do: one_line(v, [])

  defp one_line(m, _) when map_size(m) == 0, do: "{}"

  defp one_line(m, order) when is_map(m) do
    "{ " <> Enum.map_join(ordered(m, order), ", ", fn {k, v} -> "#{key(k)}: " <> one_line(v, []) end) <> " }"
  end

  defp one_line(l, _) when is_list(l), do: "[" <> Enum.map_join(l, ", ", &one_line(&1, [])) <> "]"
  defp one_line(v, _), do: JSON.encode!(v)

  defp key(k), do: JSON.encode!(k)

  defp ordered(m, order) do
    known = for k <- order, Map.has_key?(m, k), do: {k, m[k]}
    rest = m |> Map.drop(order) |> Enum.sort()
    known ++ rest
  end
end
