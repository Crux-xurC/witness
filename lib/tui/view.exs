Code.require_file("../work.exs", __DIR__)
Code.require_file("keymap.exs", __DIR__)

defmodule Witness.TUI.View do
  @moduledoc """
  ① of `witness tui` drawn (docs/work.md "The window"): the steps with their marks, the chosen one's
  target, text and `next`, a note, and the line being typed. `lines/3` is pure (the tests read it);
  `frame/3` adds the escape sequences that clear and redraw the pane.
  """

  alias Witness.Work
  alias Witness.TUI.Keymap

  def frame(st, cols, rows) do
    body = lines(st, cols, rows) |> Enum.map_join("\r\n", &(&1 <> "\e[K"))
    # the hardware cursor stays hidden: the line being typed shows its own (▏)
    _ = {st, rows}
    "\e[?25l\e[H" <> body <> "\e[J"
  end

  @doc "The pane's lines (at most `rows`, each at most `cols` wide)."
  def lines(st, cols, rows) do
    head = [title(st), rule(cols)]
    foot = [rule(cols)] ++ note(st) ++ [input(st)]
    room = max(rows - length(head) - length(foot), 1)

    middle =
      cond do
        st.mode == :pick -> picks(st)
        st.mode == :command -> completions(st) ++ [""] ++ steps(st, cols, room)
        st.work == nil -> ["", "  no work open", "", "  /open <work>    a work of witness's \"works\", or a path", "  /resume         choose one and go back to where it was"]
        true -> steps(st, cols, room - 6) ++ [rule(cols)] ++ detail(st, cols)
      end

    (head ++ Enum.take(middle, room) ++ List.duplicate("", max(room - length(middle), 0)) ++ foot)
    |> Enum.take(rows)
    |> Enum.map(&cut(&1, cols))
  end

  defp title(%{work: nil}), do: " witness"
  defp title(%{work: w, reader: nil}), do: " witness · #{w.name}"
  defp title(%{work: w, reader: pid}), do: " witness · #{w.name} · read only (process #{pid} has it)"

  defp rule(cols), do: String.duplicate("─", max(cols, 1))

  defp steps(%{work: nil}, _, _), do: []

  defp steps(st, cols, room) do
    width = st.work.steps |> Enum.map(&String.length(&1.target)) |> Enum.max(fn -> 4 end)
    all = Enum.map(st.work.steps, &step_line(st, &1, width, cols))
    i = Enum.find_index(st.work.steps, &(&1.step == st.cur)) || 0
    room = max(room, 1)
    start = min(max(i - div(room, 2), 0), max(length(all) - room, 0))
    Enum.slice(all, start, room)
  end

  defp step_line(st, s, width, _cols) do
    pick = if s.step == st.cur, do: "▶", else: " "
    " #{pick} #{String.pad_leading(Integer.to_string(s.step), 3)} #{Keymap.mark(st.km, s.status)} #{String.pad_trailing(s.target, width)}  #{s.msg}"
  end

  defp detail(st, cols) do
    case Work.find(st.work, st.cur) do
      nil ->
        []

      s ->
        t = st.work.targets[s.target]
        next = s.next |> Enum.sort() |> Enum.map_join("  ", fn {k, v} -> "#{Keymap.mark(st.km, k)}→#{v}" end)
        last = if st.work.last, do: "last: #{st.work.last.step} #{Keymap.mark(st.km, st.work.last.status)}", else: ""

        [" step #{s.step} · #{t.name} (#{t.id}) · #{t.cwd}"] ++
          wrap(" " <> s.msg, cols, 3) ++ [" next: " <> if(next == "", do: "(stays)", else: next), " " <> last]
    end
  end

  defp wrap(text, cols, max) do
    w = max(cols - 1, 10)
    text |> String.graphemes() |> Enum.chunk_every(w) |> Enum.map(&Enum.join/1) |> Enum.take(max)
  end

  defp picks(st) do
    [" /resume: a number, then Enter (Esc: back)", ""] ++
      (st.picks
       |> Enum.with_index(1)
       |> Enum.map(fn {p, i} ->
         last = if p.last, do: "last #{p.last.step} #{Keymap.mark(st.km, p.last.status)} #{p.last.at || ""}", else: "not started"
         " #{String.pad_leading(Integer.to_string(i), 3)}  #{String.pad_trailing(p.name, 16)} #{last}#{if p.open, do: "  (open)", else: ""}"
       end))
  end

  defp completions(st) do
    name = st.buf |> String.split(" ") |> hd()

    Keymap.complete(st.km, name)
    |> Enum.map(fn c -> "  /#{String.pad_trailing(c.name <> " " <> c.args, 22)} #{c.desc}" end)
  end

  defp note(%{note: nil}), do: [""]
  defp note(%{note: n}), do: [" " <> n]

  defp input(%{mode: :command, buf: b}), do: " /" <> b <> "▏"
  defp input(%{mode: :number, buf: b}), do: " step " <> b <> "▏ (Enter)"
  defp input(%{mode: :pick, buf: b}), do: " number " <> b <> "▏"
  defp input(%{work: nil}), do: " / commands"
  defp input(_), do: " number+Enter go · Enter into ③ · n/p · d● x⊘ w◐ o○ · / commands · C-] back from ③"

  defp cut(s, cols) do
    if String.length(s) > cols, do: String.slice(s, 0, max(cols - 1, 0)) <> "…", else: s
  end
end
