defmodule BAM.RoundTripTest do
  use ExUnit.Case, async: false

  setup do
    {:ok, header} =
      BAM.Header.new(
        [%{name: "chr1", length: 1000}, %{name: "chr2", length: 500}],
        version: "1.6",
        sort_order: "coordinate",
        lines: [%{raw: "@CO\tkeep me"}]
      )

    records = [
      record("r1", "chr1", 0, "ACGT", "4M", 0, [{"NM", "C", 1}]),
      record("r2", "chr1", 10, "TT", "2M", 16, []),
      record("r3", "chr2", 0, "GG", "2M", 0, []),
      %BAM.Alignment{
        qname: "u1",
        flag: 4,
        ref_id: -1,
        pos: -1,
        mapq: 0,
        sequence: "",
        quality_raw: ""
      }
    ]

    %{header: header, records: records}
  end

  test "write and stream preserve fields", %{header: header, records: records} do
    assert {:ok, binary} = BAM.write({:memory, :binary}, header, records, compression_level: 0)
    assert {:ok, handle} = BAM.open({:memory, binary})
    assert {:ok, info} = BAM.info(handle)
    assert info.version == "1.6"
    assert info.sort_order == "coordinate"
    assert Enum.map(info.references, & &1.name) == ["chr1", "chr2"]
    assert info.comments == ["keep me"]

    got = BAM.stream(handle) |> Enum.to_list()
    assert Enum.map(got, & &1.qname) == ["r1", "r2", "r3", "u1"]
    assert hd(got).pos == 0
    assert hd(got).end_pos == 4
    assert hd(got).sequence == "ACGT"
    assert hd(got).reference == "chr1"
    assert hd(got).quality_raw == <<40, 40, 40, 40>>
    assert [%{name: "NM", type: "C", value: 1} | _] = hd(got).tags
    assert Enum.at(got, 1).flag == 16
    assert List.last(got).pos == -1
  end

  test "info reads the header member and does not pread the next member", %{
    header: header,
    records: records
  } do
    {:ok, header_bytes} = BAM.Header.encode_bam(header)
    {:ok, record} = BAM.Record.encode(hd(records), header)
    {:ok, block1} = BAM.BGZF.build_member(IO.iodata_to_binary(header_bytes), compression_level: 0)
    {:ok, block2} = BAM.BGZF.build_member(record, compression_level: 0)
    binary = block1 <> block2 <> BAM.BGZF.eof_block()
    {:ok, source} = TrackingSource.open(binary)
    {:ok, handle} = BAM.open("header-only.bam", source: {TrackingSource, source})

    assert {:ok, info} = BAM.info(handle)
    assert Enum.map(info.references, & &1.name) == ["chr1", "chr2"]
    offsets = Enum.map(TrackingSource.reads(source), &elem(&1, 0))
    assert offsets != []
    assert Enum.all?(offsets, &(&1 < byte_size(block1)))
    :ok = BAM.close(handle)
  end

  test "flag and reference filters drop records before they are yielded", %{
    header: header,
    records: records
  } do
    {:ok, binary} = BAM.write({:memory, :binary}, header, records, compression_level: 0)
    {:ok, handle} = BAM.open({:memory, binary})
    names = BAM.stream(handle, reference: "chr1", flag_exclude: 16) |> Enum.map(& &1.qname)
    assert names == ["r1"]
  end

  test "an index refuses records that are not grouped and sorted", %{
    header: header,
    records: records
  } do
    path = Path.join(System.tmp_dir!(), "bam-unsorted-#{System.unique_integer([:positive])}.bam")
    on_exit(fn -> File.rm(path) end)
    swapped = [Enum.at(records, 2), hd(records)]
    assert {:error, %{reason: :unsorted}} = BAM.write(path, header, swapped, index: :bai)
    refute File.regular?(path)
  end

  test "info stops before a later alignment block", %{header: header, records: records} do
    {:ok, header_bytes} = BAM.Header.encode_bam(header)
    header_bytes = IO.iodata_to_binary(header_bytes)
    {:ok, first} = BAM.Record.encode(hd(records), header)
    {:ok, rest} = BAM.Record.encode(Enum.at(records, 1), header)
    {:ok, block1} = BAM.BGZF.build_member(header_bytes, compression_level: 0)
    {:ok, block2} = BAM.BGZF.build_member(first, compression_level: 0)
    {:ok, block3} = BAM.BGZF.build_member(rest, compression_level: 0)
    binary = block1 <> block2 <> block3 <> BAM.BGZF.eof_block()
    {:ok, source} = TrackingSource.open(binary)
    {:ok, handle} = BAM.open("split.bam", source: {TrackingSource, source})

    stream = BAM.stream(handle)
    assert TrackingSource.reads(source) == []
    assert [%{qname: "r1"}] = Enum.take(stream, 1)
    assert TrackingSource.closed?(source)

    offsets = Enum.map(TrackingSource.reads(source), &elem(&1, 0))
    assert Enum.all?(offsets, &(&1 < byte_size(block1 <> block2)))
  end

  test "a record split across BGZF members is reassembled", %{header: header, records: records} do
    {:ok, header_bytes} = BAM.Header.encode_bam(header)
    {:ok, record} = BAM.Record.encode(hd(records), header)
    body = IO.iodata_to_binary(header_bytes) <> record
    mid = div(byte_size(body), 2)
    {:ok, left} = BAM.BGZF.build_member(binary_part(body, 0, mid), compression_level: 0)

    {:ok, right} =
      BAM.BGZF.build_member(binary_part(body, mid, byte_size(body) - mid), compression_level: 0)

    binary = left <> right <> BAM.BGZF.eof_block()
    {:ok, handle} = BAM.open({:memory, binary})
    assert [%{qname: "r1", sequence: "ACGT"}] = BAM.stream(handle) |> Enum.to_list()
  end

  test "strict mode raises on a short block and permissive mode yields it", %{
    header: header,
    records: records
  } do
    {:ok, header_bytes} = BAM.Header.encode_bam(header)
    {:ok, good} = BAM.Record.encode(hd(records), header)
    bad = <<10::little-signed-32, 0::size(80)>>
    body = IO.iodata_to_binary([header_bytes, good, bad])
    {:ok, binary} = BAM.BGZF.compress(body, compression_level: 0)

    {:ok, strict} = BAM.open({:memory, binary})
    assert_raise BAM.Error, fn -> BAM.stream(strict) |> Enum.to_list() end

    {:ok, permissive} = BAM.open({:memory, binary}, mode: :permissive)
    [ok, err] = BAM.stream(permissive) |> Enum.to_list()
    assert {:ok, %{qname: "r1"}} = ok
    assert {:error, %BAM.Error{category: :corrupt}} = err
  end

  test "BAI region query matches a full scan at both boundaries", %{
    header: header,
    records: records
  } do
    path = Path.join(System.tmp_dir!(), "bam-#{System.unique_integer([:positive])}.bam")

    on_exit(fn ->
      File.rm(path)
      File.rm(path <> ".bai")
      File.rm(path <> ".csi")
    end)

    assert :ok = BAM.write(path, header, records, index: :bai, compression_level: 0)
    assert File.regular?(path <> ".bai")

    {:ok, handle} = BAM.open(path)
    {:ok, all} = scan(path)
    {:ok, region} = BAM.read(handle, "chr1:1-5")
    assert Enum.map(region, & &1.qname) == names(all, "chr1", 0, 5)

    {:ok, handle} = BAM.open(path)
    {:ok, edge} = BAM.read(handle, %{reference: "chr1", start: 4, stop: 5})
    assert Enum.map(edge, & &1.qname) == names(all, "chr1", 4, 5)

    {:ok, handle} = BAM.open(path)
    {:ok, chr2} = BAM.read(handle, "chr2")
    assert Enum.map(chr2, & &1.qname) == ["r3"]
  end

  test "CSI round trip finds the same region", %{header: header, records: records} do
    path = Path.join(System.tmp_dir!(), "bam-csi-#{System.unique_integer([:positive])}.bam")

    on_exit(fn ->
      File.rm(path)
      File.rm(path <> ".csi")
    end)

    assert :ok = BAM.write(path, header, records, index: :csi, compression_level: 1)
    {:ok, handle} = BAM.open(path)
    {:ok, stream} = BAM.read(handle, "chr1:11-12")
    assert Enum.map(stream, & &1.qname) == ["r2"]
  end

  test "SAM text round trip" do
    text = """
    @HD\tVN:1.6\tSO:coordinate
    @SQ\tSN:chr1\tLN:1000
    @CO\tkeep me
    r1\t0\tchr1\t1\t30\t4M\t*\t0\t0\tACGT\tIIII\tNM:i:0\tRG:Z:run
    """

    assert {:ok, header, [alignment]} = BAM.SAM.parse(text)
    assert alignment.pos == 0
    assert alignment.end_pos == 4
    assert alignment.sequence == "ACGT"
    assert {:ok, formatted} = BAM.SAM.format(header, [alignment])
    assert formatted =~ "@CO\tkeep me"
    assert formatted =~ "NM:i:0"
    assert {:ok, again_header, [again]} = BAM.SAM.parse(formatted)
    assert again.qname == alignment.qname
    assert again.pos == alignment.pos
    assert again.sequence == alignment.sequence
    assert again_header.version == "1.6"
  end

  test "float tag bytes survive a BAM round trip", %{header: header} do
    raw = <<0, 0, 128, 63>>
    <<value::float-little-32>> = raw

    alignment = %BAM.Alignment{
      qname: "f1",
      flag: 0,
      reference: "chr1",
      pos: 0,
      mapq: 20,
      cigar: [{"M", 1}],
      sequence: "A",
      quality_raw: <<10>>,
      tags: [%BAM.Tag{name: "XZ", type: "f", value: value, raw: raw}]
    }

    {:ok, binary} = BAM.write({:memory, :binary}, header, [alignment], compression_level: 0)
    {:ok, handle} = BAM.open({:memory, binary})
    [got] = BAM.stream(handle) |> Enum.to_list()
    assert hd(got.tags).raw == raw
  end

  test "a hostile header length fails before allocation" do
    {:ok, tiny} =
      BAM.BGZF.build_member(<<"BAM", 1, 2_000_000_000::little-signed-32>>, compression_level: 0)

    binary = tiny <> BAM.BGZF.eof_block()
    {:ok, handle} = BAM.open({:memory, binary}, limits: [max_header_bytes: 1024])
    assert {:error, %{category: :resource_limit}} = BAM.info(handle)
  end

  test "missing terminator is an error in strict mode", %{header: header, records: records} do
    {:ok, header_bytes} = BAM.Header.encode_bam(header)
    {:ok, record} = BAM.Record.encode(hd(records), header)

    {:ok, member} =
      BAM.BGZF.build_member(IO.iodata_to_binary([header_bytes, record]), compression_level: 0)

    {:ok, handle} = BAM.open({:memory, member})
    assert_raise BAM.Error, ~r/terminator/, fn -> BAM.stream(handle) |> Enum.to_list() end
  end

  defp record(qname, reference, pos, sequence, cigar, flag, tags) do
    {:ok, ops} = BAM.Cigar.parse(cigar)

    %BAM.Alignment{
      qname: qname,
      flag: flag,
      reference: reference,
      pos: pos,
      mapq: 30,
      cigar: ops,
      sequence: sequence,
      quality_raw: :binary.copy(<<40>>, byte_size(sequence)),
      tags:
        Enum.map(tags, fn {name, type, value} ->
          %BAM.Tag{name: name, type: type, value: value}
        end)
    }
  end

  defp scan(path) do
    {:ok, handle} = BAM.open(path)
    {:ok, BAM.stream(handle) |> Enum.to_list()}
  end

  defp names(records, reference, start, stop) do
    records
    |> Enum.filter(
      &(&1.reference == reference and BAM.Alignment.overlaps?(&1, &1.ref_id, start, stop))
    )
    |> Enum.map(& &1.qname)
  end
end
