defmodule BAM.FixtureTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO

  @fixture "test/fixtures/tiny.bam"

  test "the committed synthetic BAM matches its three reads" do
    assert File.regular?(@fixture)
    {:ok, handle} = BAM.open(@fixture)
    {:ok, info} = BAM.info(handle)
    assert info.version == "1.6"
    assert Enum.map(info.references, & &1.name) == ["chr1", "chr2"]

    {:ok, handle} = BAM.open(@fixture)
    records = BAM.stream(handle) |> Enum.to_list()
    assert Enum.map(records, & &1.qname) == ["r1", "r2", "r3"]
    assert hd(records).pos == 0
    assert hd(records).sequence == "ACGT"

    {:ok, handle} = BAM.open(@fixture)
    {:ok, region} = BAM.read(handle, "chr1:1-4")
    assert Enum.map(region, & &1.qname) == ["r1"]
  end

  test "samtools quickcheck accepts the committed fixture when samtools is installed" do
    case System.find_executable("samtools") do
      nil ->
        IO.puts("samtools differential on test/fixtures/tiny.bam: not run")

      samtools ->
        assert {_, 0} =
                 System.cmd(samtools, ["quickcheck", "-v", @fixture], stderr_to_stdout: true)

        {out, 0} = System.cmd(samtools, ["view", @fixture], stderr_to_stdout: true)
        assert out =~ "r1\t0\tchr1\t1\t30\t4M"
    end
  end

  test "mix bam.inspect prints header metadata" do
    output = capture_io(fn -> Mix.Tasks.Bam.Inspect.run([@fixture]) end)
    assert output =~ "version: 1.6"
    assert output =~ "chr1"
    assert output =~ "chr2"
    refute output =~ "ACGT"
  end
end
