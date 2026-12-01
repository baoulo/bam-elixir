defmodule Mix.Tasks.Bam.Bench do
  @shortdoc "Benchmark BAM streaming and region queries"
  @moduledoc """
  Builds a synthetic BAM file and measures `BAM.stream/2` and `BAM.read/3`.

      mix bam.bench
      mix bam.bench --records 2000

  The report includes fixture size, record count, OTP and Elixir versions,
  the machine architecture, and the samtools version when that binary is
  on `PATH`. Numbers come from the run. A missing samtools binary is
  reported as not run.
  """

  use Mix.Task

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.start")

    {opts, _rest, _invalid} =
      OptionParser.parse(args, strict: [records: :integer, time: :float, memory_time: :float])

    count = Keyword.get(opts, :records, 2000)
    time = Keyword.get(opts, :time, 2.0)
    memory_time = Keyword.get(opts, :memory_time, 1.0)
    dir = Path.join(System.tmp_dir!(), "bam-bench-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    path = Path.join(dir, "bench.bam")

    {header, records} = fixture(count)
    :ok = BAM.write!(path, header, records, index: :bai, compression_level: 1)
    size = File.stat!(path).size

    IO.puts("fixture_bytes: #{size}")
    IO.puts("records: #{count}")
    IO.puts("elixir: #{System.version()}")
    IO.puts("otp: #{System.otp_release()}")
    IO.puts("arch: #{:erlang.system_info(:system_architecture)}")
    IO.puts("schedulers: #{System.schedulers_online()}")
    IO.puts("samtools: #{samtools_version()}")

    Benchee.run(
      %{
        "stream" => fn ->
          {:ok, handle} = BAM.open(path)
          BAM.stream(handle) |> Enum.count()
        end,
        "region" => fn ->
          {:ok, handle} = BAM.open(path)
          {:ok, stream} = BAM.read(handle, %{reference: "chr1", start: 0, stop: 200})
          Enum.count(stream)
        end
      },
      time: time,
      memory_time: memory_time,
      print: [configuration: false, fast_warning: false]
    )
  end

  defp fixture(count) do
    {:ok, header} = BAM.Header.new([%{name: "chr1", length: 1_000_000}], sort_order: "coordinate")

    records =
      Enum.map(0..(count - 1), fn index ->
        %BAM.Alignment{
          qname: "r#{index}",
          flag: 0,
          reference: "chr1",
          pos: index,
          mapq: 30,
          cigar: [{"M", 8}],
          sequence: "ACGTACGT",
          quality_raw: :binary.copy(<<20>>, 8)
        }
      end)

    {header, records}
  end

  defp samtools_version do
    case System.find_executable("samtools") do
      nil ->
        "not run"

      path ->
        {out, status} = System.cmd(path, ["--version"], stderr_to_stdout: true)

        if status == 0,
          do: out |> String.split("\n") |> Enum.take(2) |> Enum.join(" | "),
          else: "not run"
    end
  end
end
