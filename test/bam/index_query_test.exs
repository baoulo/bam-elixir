defmodule BAM.IndexQueryTest do
  use ExUnit.Case, async: false

  test "a BAI index round-trips chunk offsets" do
    path = tmp("bai-round")

    on_exit(fn ->
      File.rm(path)
      File.rm(path <> ".bai")
    end)

    {header, records} = sample()
    assert :ok = BAM.write(path, header, records, index: :bai, compression_level: 0)
    {:ok, bytes} = File.read(path <> ".bai")
    assert {:ok, index} = BAM.Index.BAI.decode(bytes)
    assert {:ok, encoded} = BAM.Index.BAI.encode(index)
    assert {:ok, ^index} = BAM.Index.BAI.decode(encoded)
    assert {:ok, chunks} = BAM.Index.chunks(index, 0, 0, 5)
    assert chunks != []
  end

  test "a reference longer than 512 Mbp is rejected when the only index is BAI" do
    path = tmp("needs-csi")

    on_exit(fn ->
      File.rm(path)
      File.rm(path <> ".bai")
    end)

    {:ok, header} = BAM.Header.new([%{name: "huge", length: 536_870_913}])

    alignment = %BAM.Alignment{
      qname: "r",
      flag: 0,
      reference: "huge",
      pos: 0,
      mapq: 20,
      cigar: [{"M", 1}],
      sequence: "A",
      quality_raw: <<10>>
    }

    assert :ok = BAM.write(path, header, [alignment], index: :bai, compression_level: 0)
    {:ok, handle} = BAM.open(path)
    assert {:error, %{reason: :needs_csi, category: :unsupported}} = BAM.read(handle, "huge:1-2")
  end

  test "a malformed index is an error and does not yield records" do
    {:ok, binary} = BAM.write({:memory, :binary}, header(), [alignment()], compression_level: 0)
    {:ok, handle} = BAM.open({:memory, binary})

    assert {:error, %{category: :invalid_magic}} =
             BAM.read(handle, "chr1:1-10", index: {:memory, "not-an-index"})

    :ok = BAM.close(handle)
  end

  test "CSI decode rejects a truncated payload" do
    assert {:error, %{category: :truncated}} = BAM.Index.CSI.decode(<<"CSI", 1>>)
  end

  defp sample do
    {header(), [alignment()]}
  end

  defp header do
    {:ok, header} = BAM.Header.new([%{name: "chr1", length: 1000}])
    header
  end

  defp alignment do
    %BAM.Alignment{
      qname: "r1",
      flag: 0,
      reference: "chr1",
      pos: 0,
      mapq: 30,
      cigar: [{"M", 4}],
      sequence: "ACGT",
      quality_raw: <<40, 40, 40, 40>>
    }
  end

  defp tmp(prefix) do
    Path.join(System.tmp_dir!(), "bam-#{prefix}-#{System.unique_integer([:positive])}.bam")
  end
end
