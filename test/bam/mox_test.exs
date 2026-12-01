defmodule BAM.MoxTest do
  use ExUnit.Case, async: true

  import Mox
  import Bitwise

  setup :verify_on_exit!

  test "a mocked source fails close, header load, and stream reads" do
    serve(<<>>)

    stub(BAM.SourceMock, :close, fn _state ->
      {:error, BAM.Error.new(:io, :eio, "close failed", %{})}
    end)

    {:ok, handle} = BAM.open("mock.bam", source: {BAM.SourceMock, <<>>})
    assert {:error, %{reason: :eio}} = BAM.close(handle)

    {:ok, handle} = open_served(BAM.BGZF.eof_block())
    assert {:error, %{reason: :truncated}} = BAM.info(handle)

    binary = sample_bam()
    eof = BAM.BGZF.eof_block()
    body = binary_part(binary, 0, byte_size(binary) - byte_size(eof))
    {:ok, handle} = open_served(body)

    assert_raise BAM.Error, ~r/terminator/, fn ->
      BAM.stream(handle) |> Enum.to_list()
    end

    {:ok, handle} = open_served(truncated_record())

    assert_raise BAM.Error, ~r/truncated/, fn ->
      BAM.stream(handle) |> Enum.to_list()
    end

    {:ok, handle} = open_served(binary, limits: [max_header_bytes: 8])
    assert {:error, %{category: :resource_limit}} = BAM.info(handle)

    {:ok, handle} = open_served(binary)

    assert_raise BAM.Error, ~r/mode/, fn ->
      BAM.stream(handle, mode: :nope) |> Enum.to_list()
    end

    {:ok, handle} = open_served(binary)

    assert_raise BAM.Error, ~r/flag_require/, fn ->
      BAM.stream(handle, flag_require: -1) |> Enum.to_list()
    end

    {:ok, handle} = open_served(binary)

    assert [_] =
             BAM.stream(handle,
               reference: 0,
               flag_require: 0,
               flag_exclude: 4,
               max_records: 1,
               limits: [max_records: 1]
             )
             |> Enum.to_list()

    stub(BAM.SourceMock, :size, fn _state -> {:error, :boom} end)
    {:ok, handle} = BAM.open("mock.bam", source: {BAM.SourceMock, <<>>}, mode: :permissive)
    assert [{:error, :boom}] = BAM.stream(handle) |> Enum.to_list()
  end

  test "a mocked source fails region seeks and accepts an in-memory CSI index" do
    binary = sample_bam()
    {:ok, _block, rest} = BAM.BGZF.parse_member(binary)
    record_offset = byte_size(binary) - byte_size(rest)

    serve(binary)

    stub(BAM.SourceMock, :pread, fn _state, offset, length ->
      if offset == record_offset do
        {:error, BAM.Error.new(:io, :eio, "pread failed", %{})}
      else
        slice(binary, offset, length)
      end
    end)

    {:ok, handle} = BAM.open("mock.bam", source: {BAM.SourceMock, binary}, mode: :permissive)
    {:ok, voff} = BAM.BGZF.virtual_offset(record_offset, 0)

    {:ok, stream} =
      BAM.read(handle, %{reference: "chr1", start: 0, stop: 10}, index: chunk_index(voff))

    assert [{:error, %{reason: :eio}}] = Enum.to_list(stream)

    {:ok, handle} = open_served(binary, mode: :permissive)
    {:ok, past} = BAM.BGZF.virtual_offset(0, 50_000)

    {:ok, stream} =
      BAM.read(handle, %{reference: "chr1", start: 0, stop: 10}, index: chunk_index(past))

    assert [{:error, %{reason: :virtual_offset}}] = Enum.to_list(stream)

    {:ok, handle} = open_served(binary)
    {:ok, csi} = BAM.Index.CSI.encode(empty_csi())
    {:ok, stream} = BAM.read(handle, "chr1:1-2", index: {:memory, csi})
    assert stream |> Enum.to_list() == []

    {:ok, memory} = BAM.open({:memory, binary})
    assert {:error, %{reason: :index}} = BAM.read(memory, "chr1:1-2")
  end

  test "a mocked sink fails writes and closes, and a large record pins its offset" do
    {header, record} = sample_pair()

    stub(BAM.SinkMock, :write, fn _state, _data ->
      {:error, BAM.Error.new(:io, :eio, "write failed", %{})}
    end)

    stub(BAM.SinkMock, :close, fn state -> {:ok, state} end)

    assert {:error, %{reason: :eio}} =
             BAM.Writer.write({:sink, BAM.SinkMock, 0}, header, [record], [])

    stub(BAM.SinkMock, :write, fn state, data -> {:ok, state + IO.iodata_length(data)} end)

    stub(BAM.SinkMock, :close, fn _state ->
      {:error, BAM.Error.new(:io, :eio, "close failed", %{})}
    end)

    assert {:error, %{reason: :eio}} =
             BAM.Writer.write({:sink, BAM.SinkMock, 0}, header, [record], compression_level: 0)

    assert {:error, %{reason: :index}} =
             BAM.Writer.write({:sink, BAM.SinkMock, 0}, header, [record], index: :bai)

    assert {:error, %{reason: :unknown_reference}} =
             BAM.Writer.write(
               {:sink, BAM.SinkMock, 0},
               header,
               [%{record | reference: "missing"}],
               compression_level: 0
             )

    assert {:error, %{reason: :read_name}} =
             BAM.Writer.write({:sink, BAM.SinkMock, 0}, header, [%{record | qname: ""}],
               compression_level: 0
             )

    stub(BAM.SinkMock, :close, fn state -> {:ok, state} end)
    n = 50_000

    big = %{
      record
      | cigar: [{"M", n}],
        sequence: String.duplicate("A", n),
        quality_raw: :binary.copy(<<10>>, n)
    }

    assert :ok =
             BAM.Writer.write({:sink, BAM.SinkMock, 0}, header, [big], compression_level: 0)
  end

  test "index builds report unsorted reads and refuse a blocked destination" do
    {header, record} = sample_pair()
    path = Path.join(System.tmp_dir!(), "bam-mox-#{System.unique_integer([:positive])}.bam")

    on_exit(fn ->
      File.rm(path)
      File.rm(path <> ".bai")
      File.rm_rf(path <> ".partial")
      File.rm_rf(path)
    end)

    assert {:error, %{reason: :unsorted}} =
             BAM.write(path, header, [record, %{record | qname: "b", pos: 0}], index: :bai)

    loose = %BAM.Alignment{
      qname: "x",
      flag: 4,
      ref_id: -1,
      pos: -1,
      cigar: [],
      sequence: "",
      quality_raw: <<>>
    }

    assert {:error, %{reason: :unsorted}} = BAM.write(path, header, [loose, record], index: :bai)

    :ok =
      BAM.write(path, header, [record, %{record | qname: "u", flag: 4, pos: 4}],
        index: [format: :bai]
      )

    File.rm(path <> ".bai")
    File.rm(path)

    partial = path <> ".partial"
    File.mkdir_p!(partial)
    assert {:error, %{category: :io}} = BAM.write(path, header, [])
    File.rmdir!(partial)

    File.mkdir_p!(path)
    assert {:error, %{category: :io}} = BAM.write(path, header, [record])
    File.rm(path <> ".partial")
    File.rmdir!(path)
  end

  test "mocked member reads and crafted BGZF bytes cover parser failures" do
    {:ok, member} = BAM.BGZF.build_member("hi")
    assert {:ok, _} = BAM.BGZF.compress("hi")
    assert {:ok, <<>>} = BAM.BGZF.decompress_all(<<>>)

    assert {:error, %{reason: :compression_level}} =
             BAM.BGZF.compress("hi", compression_level: 99)

    assert {:error, %{reason: :bgzf_block}} =
             BAM.BGZF.build_member(:binary.copy(<<0>>, 65_537))

    assert {:error, %{reason: :trailing_bytes}} =
             BAM.BGZF.decompress_all(BAM.BGZF.eof_block() <> <<1>>)

    assert {:error, _} = BAM.BGZF.decompress_all("not gzip")

    named = set_flags(insert_after_extra(member, "A\0"), 0x04 ||| 0x08)
    assert {:ok, %{uncompressed: "hi"}, <<>>} = BAM.BGZF.parse_member(named)

    crc = set_flags(insert_after_extra(member, <<1, 2>>), 0x04 ||| 0x02)
    assert {:ok, _, <<>>} = BAM.BGZF.parse_member(crc)

    assert {:error, %{reason: :truncated}} =
             BAM.BGZF.parse_member(
               <<0x1F, 0x8B, 8, 0x0C, 0::little-32, 0, 255, 6::little-16, ?B, ?C, 2::little-16,
                 20::little-16, 1, 1, 1, 1, 1, 1, 1, 1>>
             )

    assert {:error, %{reason: :gzip_flags}} = BAM.BGZF.parse_member(set_flags(member, 0xE4))
    assert {:error, %{reason: :gzip_method}} = BAM.BGZF.parse_member(set_method(member, 0))
    assert {:error, %{reason: :not_gzip}} = BAM.BGZF.parse_member("not-gzip!!")
    assert {:error, %{reason: :truncated}} = BAM.BGZF.parse_member(<<1, 2, 3>>)

    short_extra =
      <<0x1F, 0x8B, 8, 4, 0::little-32, 0, 255, 1::little-16, 9, 0, 0, 0, 0, 0, 0>>

    assert {:error, %{reason: :extra_field}} = BAM.BGZF.parse_member(short_extra)

    size = byte_size(member)
    <<prefix::binary-size(size - 8), crc32::little-32, isize::little-32>> = member
    bad_crc = <<prefix::binary, crc32 + 1::little-32, isize::little-32>>
    bad_isize = <<prefix::binary, crc32::little-32, isize + 1::little-32>>
    assert {:error, %{reason: :crc32}} = BAM.BGZF.parse_member(bad_crc)
    assert {:error, %{reason: :isize}} = BAM.BGZF.parse_member(bad_isize)
    assert {:error, %{reason: :deflate}} = BAM.BGZF.parse_member(frame(<<1, 2, 3, 4>>, 0, 4))

    inflated = raw_deflate(:binary.copy(<<0>>, 70_000))
    assert {:error, %{reason: :bgzf_block}} = BAM.BGZF.parse_member(frame(inflated, 0, 70_000))

    {:ok, wide} = BAM.BGZF.build_member(:binary.copy(<<0>>, 40_000), compression_level: 0)
    assert {:ok, %{uncompressed: plain}, <<>>} = BAM.BGZF.parse_member(wide)
    assert byte_size(plain) == 40_000

    serve(member)

    stub(BAM.SourceMock, :pread, fn _state, _offset, _length -> {:ok, <<1, 2>>} end)

    assert {:error, %{category: :truncated}} =
             BAM.BGZF.read_member(BAM.SourceMock, member, 0, %{})

    serve(member)

    stub(BAM.SourceMock, :pread, fn _state, _offset, _length ->
      {:error, BAM.Error.new(:io, :eio, "pread failed", %{})}
    end)

    assert {:error, %{reason: :eio}} = BAM.BGZF.read_member(BAM.SourceMock, member, 0, %{})
    assert {:error, _} = BAM.BGZF.read_member(BAM.SourceMock, "not-gzip!!", 0, %{})
  end

  defp serve(binary) do
    stub(BAM.SourceMock, :size, fn _state -> {:ok, byte_size(binary)} end)
    stub(BAM.SourceMock, :pread, fn _state, offset, length -> slice(binary, offset, length) end)
    stub(BAM.SourceMock, :close, fn state -> {:ok, state} end)
  end

  defp open_served(binary, opts \\ []) do
    serve(binary)
    BAM.open("mock.bam", Keyword.merge([source: {BAM.SourceMock, binary}], opts))
  end

  defp slice(binary, offset, length) do
    if offset >= byte_size(binary) do
      {:ok, <<>>}
    else
      n = min(length, byte_size(binary) - offset)
      {:ok, binary_part(binary, offset, n)}
    end
  end

  defp sample_pair do
    {:ok, header} = BAM.Header.new([%{name: "chr1", length: 80_000}])

    record = %BAM.Alignment{
      qname: "r",
      flag: 0,
      reference: "chr1",
      pos: 1,
      mapq: 1,
      cigar: [{"M", 1}],
      sequence: "A",
      quality_raw: <<10>>
    }

    {header, record}
  end

  defp sample_bam do
    {header, record} = sample_pair()
    {:ok, binary} = BAM.write({:memory, :binary}, header, [record])
    binary
  end

  defp truncated_record do
    {:ok, header} = BAM.Header.new([%{name: "chr1", length: 20}])
    {:ok, plain} = BAM.Header.encode_bam(header)
    {:ok, header_bgzf} = BAM.BGZF.build_member(IO.iodata_to_binary(plain), compression_level: 0)
    {:ok, partial} = BAM.BGZF.build_member(<<1000::little-signed-32>>, compression_level: 0)
    IO.iodata_to_binary([header_bgzf, partial, BAM.BGZF.eof_block()])
  end

  defp chunk_index(voff) do
    %BAM.Index{
      format: :bai,
      min_shift: 14,
      depth: 5,
      references: [
        %{
          bins: %{0 => %{loff: nil, chunks: [%{beg: voff, end: voff + 10}]}},
          linear: [],
          meta: nil
        }
      ],
      n_no_coor: 0
    }
  end

  defp empty_csi do
    %BAM.Index{
      format: :csi,
      min_shift: 14,
      depth: 5,
      aux: <<>>,
      references: [%{bins: %{}, linear: [], meta: nil}],
      n_no_coor: 0
    }
  end

  defp set_flags(member, flags) do
    <<prefix::binary-size(3), _flags, rest::binary>> = member
    <<prefix::binary, flags, rest::binary>>
  end

  defp set_method(member, method) do
    <<prefix::binary-size(2), _method, rest::binary>> = member
    <<prefix::binary, method, rest::binary>>
  end

  defp insert_after_extra(member, bytes) do
    <<prefix::binary-size(16), bsize::little-16, rest::binary>> = member
    <<prefix::binary, bsize + byte_size(bytes)::little-16, bytes::binary, rest::binary>>
  end

  defp frame(compressed, crc, isize) do
    total = 26 + byte_size(compressed)
    bsize = total - 1

    <<
      0x1F,
      0x8B,
      8,
      4,
      0::little-32,
      0,
      255,
      6::little-16,
      ?B,
      ?C,
      2::little-16,
      bsize::little-16,
      compressed::binary,
      crc::little-32,
      isize::little-32
    >>
  end

  defp raw_deflate(data) do
    z = :zlib.open()

    try do
      :ok = :zlib.deflateInit(z, 1, :deflated, -15, 8, :default)
      iodata = :zlib.deflate(z, data, :finish)
      :ok = :zlib.deflateEnd(z)
      IO.iodata_to_binary(iodata)
    after
      :zlib.close(z)
    end
  end
end
