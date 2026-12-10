ExUnit.start()
Code.require_file("../lib/config.exs", __DIR__)
Code.require_file("../lib/lines.exs", __DIR__)
Code.require_file("../lib/journal.exs", __DIR__)
Code.require_file("../lib/mirror.exs", __DIR__)

defmodule Witness.UnitTest do
  use ExUnit.Case, async: false

  alias Witness.{Config, Event, Journal, Lines, Mirror}

  setup do
    dir = Path.join(System.tmp_dir!(), "witness-test-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    %{dir: dir}
  end

  test "addresses and segments" do
    assert Event.address("running", "xipe_totec", "project001/eval") == "running:xipe_totec/project001/eval"
    assert Event.path?("a/b-c.d_e")
    refute Event.path?("a//b")
    refute Event.path?("a b")
    refute Event.segment?("a/b")
    assert_raise FunctionClauseError, fn -> Event.address("other", "s", "p") end
  end

  test "configuration: defaults, relative paths, problems kept apart", %{dir: dir} do
    doc = %{
      "applications" => [
        %{"name" => "a", "command" => ["sh", "-c", "true"], "cwd" => "sub"},
        %{"name" => "bad name", "command" => ["x"]},
        %{"name" => "a", "command" => ["y"]},
        %{"name" => "b", "command" => ["z"], "mode" => "attach"}
      ],
      "mirrors" => [%{"name" => "t", "source" => "a", "path" => "t.jsonl"}, %{"name" => "u", "source" => "a", "path" => "u", "format" => "csv"}]
    }

    {:ok, c} = Config.normalize(doc, dir)
    assert c.port == 4500
    assert [%{name: "a", cwd: cwd, adapter: "none"}] = c.applications
    assert cwd == Path.join(dir, "sub")
    assert [%{name: "t", path: p, format: "jsonl", interval_ms: 1000, max_rows: 5000}] = c.mirrors
    assert p == Path.join(dir, "t.jsonl")
    assert length(c.problems) == 4
    assert Enum.any?(c.problems, &String.contains?(&1, "used twice"))
    assert {:error, _} = Config.normalize(%{"port" => 0}, dir)
    assert {:error, _} = Config.normalize([], dir)
  end

  test "lines: only complete ones, carriage returns, bad bytes, long lines" do
    assert Lines.split("", "a\nb") == {["a"], "b"}
    assert Lines.split("b", "c\r\n") == {["bc"], ""}
    assert Lines.flush("rest") == ["rest"]
    assert Lines.flush("") == []
    {[bad], ""} = Lines.split("", <<"x", 0xFF, "y\n">>)
    assert bad == "x�y"
    {[long], ""} = Lines.split("", String.duplicate("a", 5000) <> "\n")
    assert String.length(long) == 4097 and String.ends_with?(long, "…")
  end

  test "a tool's events, and what stays text" do
    assert {:event, "running", "eval", "r1", %{}} = Lines.tool_event(~s({"witness":1,"kind":"running","step":"eval","run":"r1"}))
    assert {:event, "error", "a/b", "r", %{"reason" => "x"}} =
             Lines.tool_event(~s({"witness":1,"kind":"error","step":"a/b","run":"r","reason":"x"}))

    for t <- [
          ~s({"kind":"running","step":"eval","run":"r1"}),
          ~s({"witness":1,"kind":"terminal","step":"eval","run":"r1"}),
          ~s({"witness":1,"kind":"running","step":"process","run":"r1"}),
          ~s({"witness":1,"kind":"running","step":"a b","run":"r1"}),
          ~s({"witness":1,"kind":"running","step":"eval"}),
          "plain text",
          "{not json"
        ],
        do: assert(Lines.tool_event(t) == :text, t)
  end

  test "journal: sequences carry on, open runs are found, rows are not written", %{dir: dir} do
    :ok = Journal.append(dir, %{"sequence" => 1, "kind" => "running", "run_id" => "a", "source" => "s", "step" => "p"})
    :ok = Journal.append(dir, %{"sequence" => 2, "kind" => "running", "run_id" => "b", "source" => "s", "step" => "q"})
    :ok = Journal.append(dir, %{"sequence" => 3, "kind" => "completed", "run_id" => "a"})
    :ok = Journal.append(dir, %{"sequence" => 4, "kind" => "matrix", "op" => "reset", "rows" => [1, 2, 3]})
    File.write!(Journal.file(dir), "garbage\n", [:append])

    assert {4, [%{"run_id" => "b"}]} = Journal.recover(dir)
    :ok = Journal.append(dir, %{"sequence" => 5, "kind" => "flow", "source" => "w", "step" => 1, "status" => "doing"})
    :ok = Journal.append(dir, %{"sequence" => 6, "kind" => "flow", "source" => "w", "step" => 1, "status" => "done"})
    assert %{{"w", 1} => %{"status" => "done"}} = Journal.flows(dir)
    last = dir |> Journal.file() |> File.read!() |> String.split("\n", trim: true) |> Enum.at(3) |> JSON.decode!()
    assert last["row_count"] == 3 and not Map.has_key?(last, "rows")
  end

  test "journal: prune keeps the last days", %{dir: dir} do
    for d <- ~w(2026-12-01 2026-12-05 2026-12-10), do: File.write!(Path.join(dir, d <> ".jsonl"), "")
    File.write!(Path.join(dir, "notes.txt"), "")
    Journal.prune(dir, 6, ~D[2026-12-10])
    assert File.ls!(dir) |> Enum.sort() == ~w(2026-12-05.jsonl 2026-12-10.jsonl notes.txt)
  end

  defp mirror(dir, format, extra \\ %{}),
    do: Map.merge(%{name: "t", source: "s", path: Path.join(dir, "t"), format: format, interval_ms: 100, max_rows: 3}, extra)

  # the file's modification time is in seconds: make each change visible to the next look
  defp touch_later(path, n), do: File.touch!(path, System.os_time(:second) + n)

  test "mirror jsonl: reset, append of complete lines only, unparsed lines, cap", %{dir: dir} do
    m = mirror(dir, "jsonl")
    assert {%{"op" => "gone", "reason" => _}, :gone} = Mirror.look(m, nil)
    assert {nil, :gone} = Mirror.look(m, :gone)

    File.write!(m.path, ~s({"a":1}\n{"a":2}\n{"a":))
    {f, seen} = Mirror.look(m, :gone)
    assert f["op"] == "reset" and f["rows"] == [%{"a" => 1}, %{"a" => 2}] and f["truncated"] == 0
    assert is_binary(f["sha256"]) and f["size"] == byte_size(~s({"a":1}\n{"a":2}\n{"a":))
    assert {nil, ^seen} = Mirror.look(m, seen)

    File.write!(m.path, ~s(3}\nnope\n\n), [:append])
    touch_later(m.path, 1)
    {f, seen} = Mirror.look(m, seen)
    assert f["op"] == "append" and f["rows"] == [%{"a" => 3}, %{"witness_unparsed" => "nope"}]

    File.write!(m.path, Enum.map_join(1..5, &~s({"n":#{&1}}\n)))
    touch_later(m.path, 2)
    {f, _} = Mirror.look(m, seen)
    assert f["op"] == "reset" and f["rows"] == [%{"n" => 3}, %{"n" => 4}, %{"n" => 5}] and f["truncated"] == 2

    File.rm!(m.path)
    assert {%{"op" => "gone"}, :gone} = Mirror.look(m, seen)
  end

  test "mirror: a file rewritten from its start is a reset, even when it grew", %{dir: dir} do
    m = mirror(dir, "lines")
    File.write!(m.path, "aa\nbb\n")
    {_, seen} = Mirror.look(m, nil)
    File.write!(m.path, "cc\ndd\nee\n")
    touch_later(m.path, 1)
    {f, _} = Mirror.look(m, seen)
    assert f["op"] == "reset" and f["rows"] == ["cc", "dd", "ee"]
  end

  test "mirror json: a whole document, an array a row each, a half-written one waits", %{dir: dir} do
    m = mirror(dir, "json", %{max_rows: 10})
    File.write!(m.path, ~s([{"id":1},{"id":2}]))
    {f, seen} = Mirror.look(m, nil)
    assert f["op"] == "reset" and f["rows"] == [%{"id" => 1}, %{"id" => 2}]

    File.write!(m.path, ~s([{"id":1},))
    touch_later(m.path, 1)
    assert {nil, ^seen} = Mirror.look(m, seen)

    File.write!(m.path, ~s({"one": true}))
    touch_later(m.path, 2)
    {f, _} = Mirror.look(m, seen)
    assert f["rows"] == [%{"one" => true}]
  end
end
