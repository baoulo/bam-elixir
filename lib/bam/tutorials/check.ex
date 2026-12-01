defmodule BAM.Tutorials.Check do
  @moduledoc """
  Runs the fenced Elixir examples in `tutorials/` that are marked `# check`.

  A block is checked when its first code line is `# check`. The block is
  evaluated with `ExUnit.Assertions` imported. Other fences are prose and
  are left alone.
  """

  @doc """
  Checks every numbered tutorial. Returns `{:ok, count}` or `{:error, failures}`.
  """
  @spec run(Path.t()) :: {:ok, non_neg_integer()} | {:error, [{Path.t(), term()}]}
  def run(root \\ "tutorials") do
    files =
      root
      |> Path.join("*.md")
      |> Path.wildcard()
      |> Enum.filter(&numbered?/1)
      |> Enum.sort()

    results =
      Enum.flat_map(files, fn file ->
        file
        |> blocks()
        |> Enum.map(fn {code, index} -> eval(file, index, code) end)
      end)

    failures = for {:error, file, reason} <- results, do: {file, reason}

    if failures == [] do
      {:ok, length(results)}
    else
      {:error, failures}
    end
  end

  defp numbered?(path) do
    Path.basename(path) =~ ~r/^[0-9]{2}-/
  end

  defp blocks(path) do
    path
    |> File.read!()
    |> then(fn text -> Regex.scan(~r/```elixir\n(.*?)```/s, text, capture: :all_but_first) end)
    |> Enum.map(fn [code] -> code end)
    |> Enum.with_index(1)
    |> Enum.filter(fn {code, _index} ->
      String.starts_with?(String.trim_leading(code), "# check")
    end)
  end

  defp eval(file, index, code) do
    Code.eval_string("import ExUnit.Assertions\n" <> code, [], file: "#{file}:snippet-#{index}")
    {:ok, file, index}
  rescue
    error -> {:error, file, Exception.message(error)}
  catch
    kind, reason -> {:error, file, {kind, reason}}
  end
end
