defmodule Mix.Tasks.Bam.Inspect do
  @shortdoc "Print BAM header metadata without decoding alignments"
  @moduledoc """
  Prints the header summary of a BAM file.

      mix bam.inspect path/to/file.bam

  The task calls `BAM.info/1`. It does not stream alignment records.
  """

  use Mix.Task

  @impl Mix.Task
  def run([path]) when is_binary(path) do
    Mix.Task.run("app.start")

    case BAM.open(path) do
      {:ok, handle} ->
        try do
          case BAM.info(handle) do
            {:ok, info} ->
              print(path, info)

            {:error, error} ->
              Mix.raise(Exception.message(error))
          end
        after
          BAM.close(handle)
        end

      {:error, error} ->
        Mix.raise(Exception.message(error))
    end
  end

  def run(_args) do
    Mix.raise("usage: mix bam.inspect PATH")
  end

  defp print(path, info) do
    IO.puts("path: #{path}")
    IO.puts("format: bam")
    IO.puts("version: #{info.version}")
    IO.puts("sort_order: #{info.sort_order || "unknown"}")
    IO.puts("references: #{length(info.references)}")

    Enum.each(info.references, fn ref ->
      IO.puts("  #{ref.index}\t#{ref.name}\t#{ref.length}")
    end)

    IO.puts("read_groups: #{length(info.read_groups)}")
    IO.puts("programs: #{length(info.programs)}")
    IO.puts("comments: #{length(info.comments)}")
  end
end
