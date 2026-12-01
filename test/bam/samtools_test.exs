defmodule BAM.SamtoolsTest do
  use ExUnit.Case, async: false

  @text """
  @HD\tVN:1.6\tSO:coordinate
  @SQ\tSN:chr1\tLN:1000
  @SQ\tSN:chr2\tLN:500
  r1\t0\tchr1\t1\t30\t4M\t*\t0\t0\tACGT\tIIII
  r2\t0\tchr1\t10\t30\t2M\t*\t0\t0\tTT\tII
  r3\t16\tchr2\t1\t30\t2M\t*\t0\t0\tGG\tII
  """

  @samtools System.find_executable("samtools")

  if is_nil(@samtools) do
    IO.puts("samtools differential: not run")
    @moduletag skip: "samtools not installed"
  end

  setup do
    dir = Path.join(System.tmp_dir!(), "bam-samtools-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)
    {:ok, samtools: @samtools, dir: dir}
  end

  test "samtools view agrees with BAM.stream and BAM.read on interval edges", %{
    samtools: samtools,
    dir: dir
  } do
    sam = Path.join(dir, "sample.sam")
    bam = Path.join(dir, "sample.bam")
    File.write!(sam, @text)
    assert {_, 0} = System.cmd(samtools, ["view", "-b", "-o", bam, sam], stderr_to_stdout: true)
    assert {_, 0} = System.cmd(samtools, ["index", bam], stderr_to_stdout: true)

    {:ok, handle} = BAM.open(bam)
    ours = BAM.stream(handle) |> Enum.map(&fields/1)
    theirs = view(samtools, [bam])
    assert ours == theirs

    for region <- ["chr1:1-4", "chr1:5-5", "chr1:11-12", "chr2"] do
      {:ok, handle} = BAM.open(bam)
      {:ok, stream} = BAM.read(handle, region)
      assert Enum.map(stream, & &1.qname) == view(samtools, [bam, region]) |> Enum.map(& &1.qname)
    end
  end

  test "samtools quickcheck accepts a BAM file this library wrote", %{
    samtools: samtools,
    dir: dir
  } do
    assert {:ok, header, records} = BAM.SAM.parse(@text)
    bam = Path.join(dir, "written.bam")
    assert :ok = BAM.write(bam, header, records, index: :bai, compression_level: 6)
    assert {_, 0} = System.cmd(samtools, ["quickcheck", "-v", bam], stderr_to_stdout: true)

    {:ok, handle} = BAM.open(bam)
    ours = BAM.stream(handle) |> Enum.map(&fields/1)
    assert ours == view(samtools, [bam])

    {:ok, handle} = BAM.open(bam)
    {:ok, stream} = BAM.read(handle, "chr1:5-5")

    assert Enum.map(stream, & &1.qname) ==
             view(samtools, [bam, "chr1:5-5"]) |> Enum.map(& &1.qname)
  end

  defp view(samtools, args) do
    {out, 0} = System.cmd(samtools, ["view" | args], stderr_to_stdout: true)

    out
    |> String.split("\n", trim: true)
    |> Enum.map(&sam_fields/1)
  end

  defp fields(alignment) do
    {:ok, qual} = BAM.Quality.to_sam(alignment.quality_raw)

    %{
      qname: alignment.qname,
      flag: alignment.flag,
      rname: alignment.reference || "*",
      pos: if(alignment.pos < 0, do: 0, else: alignment.pos + 1),
      mapq: alignment.mapq,
      cigar: BAM.Cigar.format(alignment.cigar),
      seq: if(alignment.sequence == "", do: "*", else: alignment.sequence),
      qual: qual
    }
  end

  defp sam_fields(line) do
    [qname, flag, rname, pos, mapq, cigar, _rnext, _pnext, _tlen, seq, qual | _] =
      String.split(line, "\t")

    %{
      qname: qname,
      flag: String.to_integer(flag),
      rname: rname,
      pos: String.to_integer(pos),
      mapq: String.to_integer(mapq),
      cigar: cigar,
      seq: seq,
      qual: qual
    }
  end
end
