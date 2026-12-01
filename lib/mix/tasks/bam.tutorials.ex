defmodule Mix.Tasks.Bam.Tutorials do
  @shortdoc "Evaluate the checked Elixir snippets in tutorials/"
  @moduledoc """
  Evaluates every `# check` fence in the numbered tutorial drafts.

      mix bam.tutorials

  A snippet that raises fails the task. Drafts stay unpublished.
  """

  use Mix.Task

  @impl Mix.Task
  def run(_args) do
    Mix.Task.run("app.start")

    case BAM.Tutorials.Check.run() do
      {:ok, count} ->
        Mix.shell().info("checked #{count} tutorial snippets")

      {:error, failures} ->
        Enum.each(failures, fn {file, reason} ->
          Mix.shell().error("#{file}: #{inspect(reason)}")
        end)

        Mix.raise("#{length(failures)} tutorial snippet(s) failed")
    end
  end
end
