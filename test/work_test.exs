ExUnit.start()
Code.require_file("../lib/work.exs", __DIR__)
Code.require_file("../lib/mirror.exs", __DIR__)
Code.require_file("../lib/tui/core.exs", __DIR__)
Code.require_file("../lib/tui/view.exs", __DIR__)

# Works (docs/work.md) and the pure parts of `witness tui`.
defmodule Witness.WorkTest do
  use ExUnit.Case, async: false

  alias Witness.{Config, Mirror, Work}
  alias Witness.TUI.{Core, Keymap, View}

  setup do
    dir = Path.join(System.tmp_dir!(), "witness-work-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    %{dir: dir}
  end

  def doc do
    %{
      "version" => 1,
      "name" => "lean",
      "targets" => %{
        "xipe" => %{"name" => "Xipe Totec", "cwd" => "xt", "command" => ["nix", "develop"], "stop" => %{"command" => ["xipe", "stop"], "ports" => [4200]}},
        "crevice" => %{},
        "bad id!" => %{}
      },
      "flow" => %{
        "steps" => [
          %{"step" => 1, "target" => "xipe", "msg" => "Do nix develop", "next" => %{"done" => 2, "stopped" => 4}},
          %{"step" => 2, "target" => "crevice", "msg" => "Check", "status" => "doing", "next" => %{"done" => 3}},
          %{"step" => 3, "target" => "xipe", "msg" => "Eval", "custom" => "kept"},
          %{"step" => 4, "target" => "crevice", "msg" => "Stop"},
          %{"step" => 5, "target" => "nobody"},
          %{"step" => 6, "target" => "xipe", "next" => %{"done" => 99}},
          %{"step" => 7, "target" => "xipe"},
          %{"step" => 7, "target" => "xipe"}
        ]
      },
      "watch" => %{"applications" => [%{"name" => "eval", "command" => ["true"]}], "mirrors" => [%{"name" => "t", "source" => "xt", "path" => "t.jsonl"}]},
      "map" => "maps/activity.json",
      "zzz" => 1
    }
  end

  test "a work file: targets, steps (bad ones left out and said), sources prefixed, the panes' mirrors", %{dir: dir} do
    {:ok, w} = Work.normalize(doc(), Path.join(dir, "work_lean.json"))
    assert w.name == "lean"
    assert Map.keys(w.targets) |> Enum.sort() == ["crevice", "xipe"]
    assert w.targets["xipe"].cwd == Path.join(dir, "xt")
    assert w.targets["crevice"].cwd == dir and w.targets["crevice"].command == nil
    assert w.targets["xipe"].stop == %{command: ["xipe", "stop"], ports: [4200], wait_ms: 3000}
    assert Enum.map(w.steps, & &1.step) == [1, 2, 3, 4]
    assert hd(w.steps).status == "todo"
    probs = Enum.join(w.problems, "\n")
    assert probs =~ ~s(target "bad id!") and probs =~ ~s(step 5: no target "nobody") and probs =~ ~s(step 6: "next") and probs =~ "step 7: the number is used twice"
    assert [%{name: "lean.eval"}] = w.applications
    assert Enum.map(w.mirrors, &{&1.source, &1.name}) == [{"lean.xt", "t"}, {"lean.crevice", "pane"}, {"lean.xipe", "pane"}]
    assert Enum.at(w.mirrors, 1).ansi and Enum.at(w.mirrors, 1).path =~ ~r{witness/panes/lean/crevice\.log$}
    assert {:error, _} = Work.normalize(Map.put(doc(), "name", "a.b"), "/x.json")
    assert {:error, _} = Work.normalize(Map.delete(doc(), "flow"), "/x.json")
    assert {:error, _} = Work.normalize(Map.put(doc(), "version", 2), "/x.json")
  end

  test "where a status leads, neighbours, resume", %{dir: dir} do
    {:ok, w} = Work.normalize(doc(), Path.join(dir, "w.json"))
    assert Work.after_status(w, 1, "done") == 2
    assert Work.after_status(w, 1, "stopped") == 4
    assert Work.after_status(w, 1, "doing") == 1
    assert Work.neighbour(w, 2, :next) == 3 and Work.neighbour(w, 4, :next) == 4 and Work.neighbour(w, 1, :prev) == 1
    assert Work.resume_step(w) == 1
    {:ok, w2} = Work.normalize(put_in(doc(), ["flow", "last"], %{"step" => 1, "status" => "done", "at" => "t"}), "/w.json")
    assert Work.resume_step(w2) == 2
  end

  test "a status written back: that step and last, everything else as it was, a fixed layout", %{dir: dir} do
    path = Path.join(dir, "work_lean.json")
    {:ok, d} = Work.set_status(doc(), 3, "done", "2026-12-10T00:00:00.000Z")
    :ok = Work.write_doc(path, d)
    text = File.read!(path)
    {:ok, back} = Work.read_doc(path)
    assert back == d
    assert get_in(back, ["flow", "last"]) == %{"step" => 3, "status" => "done", "at" => "2026-12-10T00:00:00.000Z"}
    step3 = back["flow"]["steps"] |> Enum.at(2)
    assert step3["status"] == "done" and step3["custom"] == "kept"
    assert Enum.at(back["flow"]["steps"], 4) == %{"step" => 5, "target" => "nobody"}
    assert text =~ ~s(\n      { "step": 3, "target": "xipe", "msg": "Eval", "status": "done", "custom": "kept" },\n)
    assert String.starts_with?(text, ~s({\n  "version": 1,\n  "name": "lean",\n  "targets": {\n))
    assert {:error, _} = Work.set_status(doc(), 42, "done", "t")
    assert File.ls!(dir) == ["work_lean.json"]
  end

  test "the configuration's works", %{dir: dir} do
    {:ok, c} = Config.normalize(%{"works" => ["work_a.json", 3]}, dir)
    assert c.works == [Path.join(dir, "work_a.json")]
    assert [p] = c.problems
    assert p =~ "not a path"
  end

  test "a terminal's line as text" do
    assert Mirror.plain("\e[1;32mok\e[0m done") == "ok done"
    assert Mirror.plain("\e]0;title\aprompt$ ls") == "prompt$ ls"
    assert Mirror.plain("10%\r50%\r100%") == "100%"
    assert Mirror.plain("a\e[?2004hb\x07") == "ab"
  end

  defp km do
    share = Path.expand("../tui", __DIR__)
    {:ok, km, []} = Keymap.load(share, "/nonexistent")
    km
  end

  test "keys: bytes to names, the files laid over" do
    assert Keymap.decode("a\r\e[A\e[B\e\x7f\t\x03é") == ["a", "Enter", "Up", "Down", "Esc", "Backspace", "Tab", "C-c", "é"]
    assert Keymap.decode("\e[1;5C1") == ["1"]
    k = km()
    assert Keymap.action(k, "d") == "status:done" and k.back == "C-]" and Keymap.mark(k, "done") == "●"
    {k2, probs} =
      Keymap.build(%{"keys" => %{"d" => "status:done"}}, %{"commands" => [%{"name" => "quit", "action" => "quit"}]},
        %{"keys" => %{"D" => "status:done", "z" => "explode"}}, %{"commands" => [%{"name" => "q", "action" => "quit"}, %{"name" => "quit", "action" => "quit", "desc" => "mine"}]})
    assert Keymap.action(k2, "D") == "status:done" and Keymap.action(k2, "z") == nil
    assert [p] = probs
    assert p =~ "explode"
    assert Enum.map(k2.commands, &{&1.name, &1.desc}) == [{"q", ""}, {"quit", "mine"}]
    assert {:ok, %{action: "layout"}, "v"} = Keymap.command(k, "layout  v")
    assert {:error, _} = Keymap.command(k, "nope")
  end

  defp st do
    {:ok, w} = Work.normalize(doc(), "/w/work_lean.json")
    Core.with_work(Core.new(km()), w)
  end

  defp keys(st, ks), do: Enum.reduce(ks, {st, []}, fn k, {s, acc} -> {s, i} = Core.key(s, k); {s, acc ++ i} end)

  test "core: numbers, moves, statuses, commands, resume's list, read only" do
    s = st()
    assert s.cur == 1
    {s1, i} = keys(s, ["3", "Enter"])
    assert s1.cur == 3 and i == [{:show, 3}]
    {_, i} = keys(s, ["9", "Enter"])
    assert i == []
    assert {_, [{:show, 2}]} = keys(s, ["n"])
    assert {_, [{:status, 1, "done"}]} = keys(s, ["d"])
    assert {_, [:enter]} = keys(s, ["Enter"])
    assert {_, [{:command, "layout", "v"}]} = keys(s, ["/", "l", "a", "y", "o", "u", "t", " ", "v", "Enter"])
    {s2, []} = keys(s, ["/", "r", "e", "l", "Tab"])
    assert s2.buf == "reload "
    {s3, []} = keys(s, ["/", "x", "Enter"])
    assert s3.mode == :normal and s3.note =~ "no command"
    pick = %{s | mode: :pick, picks: [%{name: "a"}, %{name: "b"}]}
    assert {_, [{:pick, %{name: "b"}}]} = keys(pick, ["2", "Enter"])
    r = %{s | reader: 1234}
    {r1, []} = keys(r, ["d"])
    assert r1.note =~ "read only"
    {r2, []} = keys(r, ["2", "Enter"])
    assert r2.cur == 2
    {e, []} = keys(Core.new(km()), ["d"])
    assert e.note =~ "no work open"
  end

  test "view: the steps, the chosen one, its next, the line typed" do
    s = %{st() | cur: 2}
    ls = View.lines(s, 80, 20)
    assert length(ls) == 20
    assert Enum.at(ls, 0) == " witness · lean"
    text = Enum.join(ls, "\n")
    assert text =~ " ▶   2 ◐ crevice  Check" and text =~ "     1 ○ xipe     Do nix develop"
    assert text =~ "next: ●→3" and text =~ "step 2 · crevice (crevice)"
    {c, _} = keys(s, ["/", "q"])
    assert Enum.join(View.lines(c, 80, 20), "\n") =~ "/quit [stop|kill]"
    assert Enum.all?(View.lines(s, 30, 8), &(String.length(&1) <= 30))
  end
end
