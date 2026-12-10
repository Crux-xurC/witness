Code.require_file("../config.exs", __DIR__)

defmodule Witness.TUI.Lock do
  @moduledoc """
  One writer a work (docs/work.md "One writer"): `$XDG_STATE_HOME/witness/works/<name>.lock` holds the
  pid of the `witness tui` that writes the work's statuses. A lock whose process is gone is taken over.
  """

  def path(name), do: Path.join([Witness.Config.state_dir(), "works", name <> ".lock"])

  @doc "`:writer` (the lock is ours now) or `{:reader, pid}`."
  def take(name, me \\ System.pid()) do
    p = path(name)

    case holder(name) do
      pid when pid != nil and pid != me -> {:reader, pid}
      _ ->
        File.mkdir_p!(Path.dirname(p))
        File.write!(p, me)
        :writer
    end
  end

  @doc "The live process holding the lock, or nil."
  def holder(name) do
    with {:ok, text} <- File.read(path(name)),
         pid = String.trim(text),
         true <- pid =~ ~r/\A\d+\z/ and File.exists?("/proc/" <> pid) do
      pid
    else
      _ -> nil
    end
  end

  def release(name, me \\ System.pid()) do
    if holder(name) == me, do: File.rm(path(name))
    :ok
  end
end
