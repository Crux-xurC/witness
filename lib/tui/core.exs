Code.require_file("../work.exs", __DIR__)
Code.require_file("keymap.exs", __DIR__)

defmodule Witness.TUI.Core do
  @moduledoc """
  What a key means in ① of `witness tui` (docs/work.md "Keys in ①"): `key(state, key)` gives the new
  state and the intents for the runner (lib/tui/main.exs) -- switching ③, writing a status, running a
  command. Pure: nothing here touches tmux, the file or witness.

  Modes: `:normal`; `:number` (a step number being typed); `:command` (after `/`); `:pick` (the list of
  `/resume`, a number being typed).
  """

  alias Witness.Work
  alias Witness.TUI.Keymap

  def new(km), do: %{km: km, work: nil, cur: nil, mode: :normal, buf: "", reader: nil, note: nil, picks: [], layout: "h"}

  @doc "Puts a (re)loaded work in; keeps the step chosen if it is still there."
  def with_work(st, work, cur \\ nil) do
    cur = if cur && Work.find(work, cur), do: cur, else: Work.first(work)
    %{st | work: work, cur: cur}
  end

  def note(st, text), do: %{st | note: text}

  def key(st, key), do: in_mode(st.mode, %{st | note: nil}, key)

  defp in_mode(:normal, st, key) do
    cond do
      digit?(key) -> {%{st | mode: :number, buf: key}, []}
      true -> act(st, Keymap.action(st.km, key))
    end
  end

  defp in_mode(:number, st, key) do
    cond do
      digit?(key) -> {%{st | buf: st.buf <> key}, []}
      key == "Backspace" -> back(st)
      key == "Esc" -> {normal(st), []}
      key == "Enter" -> goto(normal(st), String.to_integer(st.buf))
      true -> in_mode(:normal, normal(st), key)
    end
  end

  defp in_mode(:command, st, key) do
    cond do
      key == "Esc" -> {normal(st), []}
      key == "Backspace" -> back(st)
      key == "Tab" -> {complete(st), []}
      key == "Enter" ->
        case Keymap.command(st.km, st.buf) do
          {:ok, c, args} -> {normal(st), [{:command, c.action, args}]}
          {:error, why} -> {%{normal(st) | note: why}, []}
        end

      String.length(key) == 1 -> {%{st | buf: st.buf <> key}, []}
      true -> {st, []}
    end
  end

  defp in_mode(:pick, st, key) do
    cond do
      digit?(key) -> {%{st | buf: st.buf <> key}, []}
      key == "Backspace" -> {%{st | buf: String.slice(st.buf, 0..-2//1)}, []}
      key == "Esc" -> {%{normal(st) | picks: []}, []}
      key == "Enter" and st.buf != "" ->
        case Enum.at(st.picks, String.to_integer(st.buf) - 1) do
          nil -> {%{st | buf: "", note: "no #{st.buf} in the list"}, []}
          p -> {%{normal(st) | picks: []}, [{:pick, p}]}
        end

      true -> {st, []}
    end
  end

  defp normal(st), do: %{st | mode: :normal, buf: ""}

  defp back(st) do
    case st.buf do
      "" -> {normal(st), []}
      b -> b = String.slice(b, 0..-2//1); if b == "" and st.mode == :number, do: {normal(st), []}, else: {%{st | buf: b}, []}
    end
  end

  defp complete(st) do
    if String.contains?(st.buf, " ") do
      st
    else
      case Keymap.complete(st.km, st.buf) do
        [c] -> %{st | buf: c.name <> " "}
        [] -> %{st | note: "no command starts with /#{st.buf}"}
        _ -> st
      end
    end
  end

  defp digit?(k), do: byte_size(k) == 1 and k >= "0" and k <= "9"

  defp act(st, "command"), do: {%{st | mode: :command, buf: ""}, []}
  defp act(st, nil), do: {st, []}
  defp act(%{work: nil} = st, _), do: {note(st, "no work open: /open <work> or /resume"), []}
  defp act(st, "next"), do: goto(st, Work.neighbour(st.work, st.cur, :next))
  defp act(st, "prev"), do: goto(st, Work.neighbour(st.work, st.cur, :prev))
  defp act(%{reader: r} = st, "enter") when r != nil, do: {note(st, read_only(st)), []}
  defp act(st, "enter"), do: {st, [:enter]}
  defp act(%{reader: r} = st, "status:" <> _) when r != nil, do: {note(st, read_only(st)), []}
  defp act(st, "status:" <> s), do: {st, [{:status, st.cur, s}]}
  defp act(st, _), do: {st, []}

  defp read_only(st), do: "read only: process #{st.reader} has this work open"

  defp goto(%{work: nil} = st, _), do: {note(st, "no work open: /open <work> or /resume"), []}

  defp goto(st, n) do
    cond do
      Work.find(st.work, n) == nil -> {note(st, "no step #{n}"), []}
      st.reader != nil -> {%{st | cur: n}, []}
      true -> {%{st | cur: n}, [{:show, n}]}
    end
  end
end
