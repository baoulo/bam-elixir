# Times this library and pysam on one synthetic BAM.
#
#   mix run bench/python_vs_elixir.exs
#   mix run bench/python_vs_elixir.exs -- --records 500 --iterations 40 --warmup 5
#
# The file matches mix bam.bench: coordinate-sorted chr1, 8 bp matches,
# compression level 1, and a BAI sidecar. Each iteration opens, reads, and
# closes. stream counts every record. region counts chr1 [0, 200).
# A missing pysam is printed as "not run" and is not a timing result.

{opts, _rest, _invalid} =
  OptionParser.parse(System.argv(),
    strict: [records: :integer, iterations: :integer, warmup: :integer]
  )

count = Keyword.get(opts, :records, 500)
iterations = Keyword.get(opts, :iterations, 40)
warmup = Keyword.get(opts, :warmup, 5)

dir = Path.join(System.tmp_dir!(), "bam-py-#{System.unique_integer([:positive])}")
File.mkdir_p!(dir)
path = Path.join(dir, "bench.bam")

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

:ok = BAM.write!(path, header, records, index: :bai, compression_level: 1)

stream = fn ->
  {:ok, handle} = BAM.open(path)
  BAM.stream(handle) |> Enum.count()
end

region = fn ->
  {:ok, handle} = BAM.open(path)
  {:ok, query} = BAM.read(handle, %{reference: "chr1", start: 0, stop: 200})
  Enum.count(query)
end

measure = fn fun ->
  Enum.each(1..warmup, fn _ -> fun.() end)
  {microseconds, _} = :timer.tc(fn -> Enum.each(1..iterations, fn _ -> fun.() end) end)
  microseconds / iterations / 1000
end

elixir_stream_count = stream.()
elixir_region_count = region.()
elixir_stream_ms = measure.(stream)
elixir_region_ms = measure.(region)

script = Path.join(__DIR__, "pysam_bench.py")

python = fn job ->
  case System.cmd("python3", [script, path, job, to_string(iterations), to_string(warmup)]) do
    {out, 0} ->
      {:ok,
       out
       |> String.split("\n", trim: true)
       |> Map.new(fn line ->
         [key, value] = String.split(line, ": ", parts: 2)
         {key, value}
       end)}

    {_, 2} ->
      {:missing, "pysam: not run"}

    {out, status} ->
      {:error, status, String.trim(out)}
  end
end

IO.puts("records: #{count}")
IO.puts("fixture_bytes: #{File.stat!(path).size}")
IO.puts("iterations: #{iterations}")
IO.puts("warmup: #{warmup}")
IO.puts("elixir: #{System.version()}")
IO.puts("otp: #{System.otp_release()}")
IO.puts("arch: #{:erlang.system_info(:system_architecture)}")
IO.puts("elixir_stream_count: #{elixir_stream_count}")
IO.puts("elixir_stream_mean_ms: #{:erlang.float_to_binary(elixir_stream_ms, decimals: 3)}")
IO.puts("elixir_region_count: #{elixir_region_count}")
IO.puts("elixir_region_mean_ms: #{:erlang.float_to_binary(elixir_region_ms, decimals: 3)}")

case python.("stream") do
  {:missing, message} ->
    IO.puts("pysam: not run")
    IO.puts(message)

  {:error, status, message} ->
    IO.puts("pysam: not run")
    IO.puts("python_exit: #{status}")
    IO.puts(message)

  {:ok, stream_row} ->
    case python.("region") do
      {:ok, region_row} ->
        IO.puts("python: #{stream_row["python"]}")
        IO.puts("pysam: #{stream_row["pysam"]}")
        IO.puts("pysam_stream_count: #{stream_row["count"]}")
        IO.puts("pysam_stream_mean_ms: #{stream_row["mean_ms"]}")
        IO.puts("pysam_region_count: #{region_row["count"]}")
        IO.puts("pysam_region_mean_ms: #{region_row["mean_ms"]}")

      other ->
        IO.puts("pysam: not run")
        IO.inspect(other)
    end
end
