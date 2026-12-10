Code.require_file("../config.exs", __DIR__)

defmodule Witness.TUI.Keymap do
  @moduledoc """
  The keys and the commands of `witness tui` (tui/bindings.json, tui/commands.json, docs/work.md): the
  files shipped with witness, with a file of the same name in $XDG_CONFIG_HOME/witness/ laid over each.
  And the bytes a terminal sends, as key names. Pure except `load/1`.
  """

  @actions ~w(next prev enter command status:todo status:doing status:done status:stopped)
  @command_actions ~w(open resume layout reload quit)

  def actions, do: @actions
  def command_actions, do: @command_actions

  @doc "`{:ok, keymap, problems}`: `share` is the directory of the shipped `tui/`, `user` the configuration directory."
  def load(share, user \\ Witness.Config.config_dir()) do
    with {:ok, b} <- read(Path.join(share, "bindings.json")),
         {:ok, c} <- read(Path.join(share, "commands.json")) do
      {ub, p1} = optional(Path.join(user, "bindings.json"))
      {uc, p2} = optional(Path.join(user, "commands.json"))
      {km, p3} = build(b, c, ub, uc)
      {:ok, km, p1 ++ p2 ++ p3}
    end
  end

  defp read(path) do
    with {:ok, t} <- File.read(path), {:ok, d} <- JSON.decode(t) do
      {:ok, d}
    else
      _ -> {:error, "#{path}: cannot be read as JSON"}
    end
  end

  defp optional(path) do
    if File.exists?(path) do
      case read(path) do
        {:ok, d} -> {d, []}
        {:error, why} -> {%{}, [why <> " (the shipped one is used)"]}
      end
    else
      {%{}, []}
    end
  end

  @doc "The shipped documents with the person's laid over them -> `{keymap, problems}`."
  def build(b, c, ub \\ %{}, uc \\ %{}) do
    keys = Map.merge(map(b["keys"]), map(ub["keys"]))
    {keys, p1} = keep(keys, fn {k, a} -> if a in @actions, do: :ok, else: "key #{k}: no action #{inspect(a)}" end)
    tmux = Map.merge(map(b["tmux"]), map(ub["tmux"]))
    status = Map.merge(map(b["status"]), map(ub["status"]))

    shipped = list(c["commands"])
    mine = list(uc["commands"])
    names = Enum.map(mine, & &1["name"])
    commands = Enum.reject(shipped, &(&1["name"] in names)) ++ mine

    {commands, p2} =
      Enum.reduce(commands, {[], []}, fn x, {ok, probs} ->
        if is_binary(x["name"]) and x["name"] != "" and x["action"] in @command_actions,
          do: {ok ++ [%{name: x["name"], action: x["action"], args: x["args"] || "", desc: x["desc"] || ""}], probs},
          else: {ok, probs ++ ["command #{inspect(x["name"])}: no action #{inspect(x["action"])}"]}
      end)

    {%{keys: keys, back: tmux["back"] || "C-]", marks: status, commands: commands}, p1 ++ p2}
  end

  defp map(m) when is_map(m), do: m
  defp map(_), do: %{}
  defp list(l) when is_list(l), do: Enum.filter(l, &is_map/1)
  defp list(_), do: []

  defp keep(m, f) do
    Enum.reduce(m, {%{}, []}, fn kv, {ok, probs} ->
      case f.(kv) do
        :ok -> {Map.put(ok, elem(kv, 0), elem(kv, 1)), probs}
        why -> {ok, probs ++ [why]}
      end
    end)
  end

  def action(km, key), do: Map.get(km.keys, key)
  def mark(km, status), do: Map.get(km.marks, status, status)

  @doc "The commands whose name starts with `prefix`."
  def complete(km, prefix), do: Enum.filter(km.commands, &String.starts_with?(&1.name, prefix))

  @doc "A command line (without its `/`) -> `{:ok, command, args}` | `{:error, why}`."
  def command(km, line) do
    case String.split(String.trim(line), ~r/\s+/, parts: 2) do
      [""] -> {:error, "no command"}
      [name | rest] ->
        case Enum.find(km.commands, &(&1.name == name)) do
          nil -> {:error, "no command /#{name}"}
          c -> {:ok, c, String.trim(Enum.at(rest, 0, ""))}
        end
    end
  end

  @doc "The bytes a terminal sent -> key names (several keys may come in one read)."
  def decode(bytes), do: decode(bytes, [])

  defp decode("", acc), do: Enum.reverse(acc)
  defp decode("\e[A" <> r, acc), do: decode(r, ["Up" | acc])
  defp decode("\e[B" <> r, acc), do: decode(r, ["Down" | acc])
  defp decode("\e[C" <> r, acc), do: decode(r, ["Right" | acc])
  defp decode("\e[D" <> r, acc), do: decode(r, ["Left" | acc])
  defp decode("\eOA" <> r, acc), do: decode(r, ["Up" | acc])
  defp decode("\eOB" <> r, acc), do: decode(r, ["Down" | acc])

  defp decode("\e[" <> r, acc) do
    # another CSI sequence: skipped whole
    case Regex.run(~r/\A[0-?]*[ -\/]*[@-~]/, r) do
      [seq] -> decode(binary_part(r, byte_size(seq), byte_size(r) - byte_size(seq)), acc)
      _ -> Enum.reverse(acc)
    end
  end

  defp decode("\e" <> r, acc), do: decode(r, ["Esc" | acc])
  defp decode("\r\n" <> r, acc), do: decode(r, ["Enter" | acc])
  defp decode("\r" <> r, acc), do: decode(r, ["Enter" | acc])
  defp decode("\n" <> r, acc), do: decode(r, ["Enter" | acc])
  defp decode("\t" <> r, acc), do: decode(r, ["Tab" | acc])
  defp decode(<<127, r::binary>>, acc), do: decode(r, ["Backspace" | acc])
  defp decode(<<8, r::binary>>, acc), do: decode(r, ["Backspace" | acc])
  defp decode(<<c, r::binary>>, acc) when c >= 1 and c <= 26, do: decode(r, ["C-" <> <<c + 96>> | acc])
  defp decode(<<c, r::binary>>, acc) when c < 32, do: decode(r, acc)

  defp decode(bytes, acc) do
    case String.next_grapheme(bytes) do
      {g, r} -> if String.valid?(g), do: decode(r, [g | acc]), else: decode(r, acc)
      nil -> Enum.reverse(acc)
    end
  end
end
