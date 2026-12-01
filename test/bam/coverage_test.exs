defmodule BAM.CoverageTest do
  use ExUnit.Case, async: false

  test "tag types round-trip through BAM and SAM text" do
    limits = BAM.Limits.default()

    tags = [
      %BAM.Tag{name: "XA", type: "A", value: "Z"},
      %BAM.Tag{name: "Xc", type: "c", value: -3},
      %BAM.Tag{name: "XC", type: "C", value: 200},
      %BAM.Tag{name: "Xs", type: "s", value: -400},
      %BAM.Tag{name: "XS", type: "S", value: 40_000},
      %BAM.Tag{name: "Xi", type: "i", value: -90_000},
      %BAM.Tag{name: "XI", type: "I", value: 3_000_000_000},
      %BAM.Tag{name: "Xf", type: "f", value: 1.5},
      %BAM.Tag{name: "XZ", type: "Z", value: "run"},
      %BAM.Tag{name: "XH", type: "H", value: "AC1"},
      %BAM.Tag{name: "XB", type: "B", value: %{element_type: "C", values: [1, 2, 3]}}
    ]

    assert {:ok, blob} = BAM.Tag.encode(tags)
    assert {:ok, decoded} = BAM.Tag.decode(blob, limits)
    assert Enum.map(decoded, & &1.value) == Enum.map(tags, & &1.value)

    assert {:ok, "NM:i:256"} = BAM.Tag.format_sam(%BAM.Tag{name: "NM", type: "C", value: 256})
    assert {:ok, %{type: "s", value: -400}} = BAM.Tag.parse_sam("Xs:i:-400")
    assert {:ok, %{type: "S", value: 40_000}} = BAM.Tag.parse_sam("XS:i:40000")
    assert {:ok, %{type: "i", value: -90_000}} = BAM.Tag.parse_sam("Xi:i:-90000")
    assert {:ok, %{type: "I", value: 3_000_000_000}} = BAM.Tag.parse_sam("XI:i:3000000000")
    assert {:ok, %{type: "f", value: value}} = BAM.Tag.parse_sam("Xf:f:1.5")
    assert value == 1.5
    assert {:ok, %{type: "B"}} = BAM.Tag.parse_sam("XB:B:f,1.5,2.5")
    assert {:ok, "XB:B:C,1,2"} = BAM.Tag.format_sam(Enum.at(tags, 10) |> put_values([1, 2]))
  end

  test "tag parsers reject malformed fields and hostile lengths" do
    limits = BAM.Limits.default()
    assert {:error, %{reason: :bad_tag}} = BAM.Tag.parse_sam("nope")
    assert {:error, %{reason: :bad_tag}} = BAM.Tag.parse_sam("NM:i:nope")
    assert {:error, %{reason: :bad_tag}} = BAM.Tag.parse_sam("NM:i:9999999999")
    assert {:error, %{reason: :bad_tag}} = BAM.Tag.parse_sam("Xf:f:nope")
    assert {:error, %{reason: :bad_tag}} = BAM.Tag.parse_sam("XH:H:zz")
    assert {:error, %{reason: :bad_tag}} = BAM.Tag.parse_sam("XA:A:ab")
    assert {:error, %{reason: :bad_tag}} = BAM.Tag.parse_sam("XB:B:f,nope")
    assert {:error, %{reason: :bad_tag}} = BAM.Tag.parse_sam("XB:B:C,nope")
    assert {:error, %{reason: :bad_tag}} = BAM.Tag.parse_sam("NM:Q:1")

    assert {:error, %{reason: :bad_tag}} =
             BAM.Tag.encode([%BAM.Tag{name: "n*", type: "A", value: "A"}])

    assert {:error, %{reason: :bad_tag}} =
             BAM.Tag.encode([%BAM.Tag{name: "NM", type: "A", value: "AB"}])

    assert {:error, %{reason: :bad_tag}} =
             BAM.Tag.encode([%BAM.Tag{name: "NM", type: "c", value: 10_000}])

    assert {:error, %{reason: :bad_tag}} =
             BAM.Tag.encode([%BAM.Tag{name: "NM", type: "Z", value: "a\0b"}])

    assert {:error, %{reason: :bad_tag}} =
             BAM.Tag.format_sam(%BAM.Tag{name: "NM", type: "A", value: "AB"})

    assert {:error, %{category: :resource_limit}} =
             BAM.Tag.decode(<<"NM", ?A, "x">>, %BAM.Limits{max_aux_bytes: 1})

    assert {:error, %{reason: :bad_tag}} = BAM.Tag.decode(<<"N">>, limits)
    assert {:error, %{reason: :bad_tag}} = BAM.Tag.decode(<<"NM", ?Z, "abc">>, limits)
    assert {:error, %{reason: :bad_tag}} = BAM.Tag.decode(<<"NM", ?H, "zz", 0>>, limits)
    assert {:error, %{reason: :bad_tag}} = BAM.Tag.decode(<<"NM", ?Q, 0>>, limits)

    assert {:error, %{reason: :bad_tag}} =
             BAM.Tag.decode(<<"NM", ?B, ?Q, 1::little-signed-32>>, limits)

    assert {:error, %{reason: :bad_tag}} =
             BAM.Tag.decode(<<"NM", ?B, ?C, -1::little-signed-32>>, limits)

    assert {:error, %{reason: :bad_tag}} =
             BAM.Tag.decode(<<"NM", ?B, ?C, 1::little-signed-32>>, limits)

    assert {:error, %{category: :resource_limit}} =
             BAM.Tag.decode(<<"NM", ?B, ?C, 5::little-signed-32, 1>>, %BAM.Limits{
               max_aux_array: 1
             })

    assert_raise ArgumentError, fn -> BAM.Tag.smallest_integer(1_099_511_627_776) end

    assert {:ok, [%{name: <<1, 2>>}]} = BAM.Tag.decode(<<1, 2, ?A, "Z">>, limits, :permissive)
    assert {:error, %{reason: :bad_tag}} = BAM.Tag.decode(<<0, 1, ?A, "Z">>, limits, :permissive)
  end

  test "codec edges for flags, CIGAR, quality, and limits" do
    assert BAM.Flags.set?(16, :reverse)
    refute BAM.Flags.set?(16, :not_a_flag)
    assert BAM.Flags.unmapped?(4)
    assert BAM.Flags.bit(:supplementary) == 0x800
    assert BAM.Flags.bit(:nope) == nil
    assert {:error, %{reason: :flag}} = BAM.Flags.encode(0x1_0000)
    assert {:error, %{reason: :flag}} = BAM.Flags.encode([:nope])
    assert {:error, %{reason: :flag}} = BAM.Flags.encode(["paired"])
    assert Exception.message(BAM.Error.not_found("missing.bam")) =~ "missing.bam"
    assert BAM.Error.closed(:read).category == :closed
    assert BAM.Error.invalid_argument(:mode, "bad", %{}).category == :invalid_argument
    assert BAM.Error.unsupported(:cram, "no cram", %{}).category == :unsupported

    assert {:error, %{reason: :bad_cigar}} = BAM.Cigar.parse("")
    assert {:error, %{reason: :bad_cigar}} = BAM.Cigar.parse("M8")
    assert {:error, %{reason: :bad_cigar}} = BAM.Cigar.parse("8Q")
    assert {:error, %{reason: :bad_cigar}} = BAM.Cigar.encode_word({"Q", 1})
    assert {:error, %{reason: :bad_cigar}} = BAM.Cigar.encode_word({"M", 268_435_456})
    assert {:error, %{reason: :bad_cigar}} = BAM.Cigar.encode_word(:nope)
    assert :error = BAM.Cigar.decode_word(-1)
    assert BAM.Cigar.op(9) == nil
    assert BAM.Cigar.reference_length([{"H", 2}, {"N", 3}]) == 3
    assert BAM.Cigar.query_length([{"S", 2}, {"P", 4}]) == 2

    assert {:ok, "*"} = BAM.Quality.to_sam(<<0xFF, 0xFF>>)
    assert {:error, %{reason: :quality_out_of_sam_range}} = BAM.Quality.to_sam(<<94>>)
    assert {:ok, <<10>>} = BAM.Quality.from_sam("+")
    assert {:error, %{reason: :bad_quality}} = BAM.Quality.from_sam(<<7>>)
    assert {:error, %{reason: :bad_quality}} = BAM.Quality.from_sam("")
    assert BAM.Quality.missing_bytes(2) == <<0xFF, 0xFF>>

    assert {:ok, %BAM.Limits{max_records: nil}} = BAM.Limits.merge(max_records: nil)
    assert {:error, %{reason: :unknown_limit}} = BAM.Limits.merge(nope: 1)
    assert {:error, %{reason: :limit_value}} = BAM.Limits.merge(max_bins: 0)
    assert {:error, %{reason: :limits}} = BAM.Limits.merge(:nope)
    assert {:ok, %BAM.Limits{}} = BAM.Limits.merge(BAM.Limits.default())
  end

  test "memory and file sources and sinks report closed and truncated reads" do
    {:ok, memory} = BAM.Source.Memory.open("abcd")
    assert {:ok, "bc"} = BAM.Source.Memory.pread(memory, 1, 2)
    assert {:ok, "d"} = BAM.Source.Memory.pread(memory, 3, 9)
    assert {:ok, <<>>} = BAM.Source.Memory.pread(memory, 9, 1)
    assert {:error, %{reason: :offset}} = BAM.Source.Memory.pread(memory, -1, 1)
    {:ok, closed} = BAM.Source.Memory.close(memory)
    assert {:error, %{category: :closed}} = BAM.Source.Memory.size(closed)
    assert {:error, %{category: :closed}} = BAM.Source.Memory.pread(closed, 0, 1)

    assert {:error, %{category: :truncated}} =
             BAM.Source.pread_exact(BAM.Source.Memory, memory, 0, 10, %{format: :bam})

    assert {:error, %{category: :closed}} =
             BAM.Source.pread_exact(BAM.Source.Memory, closed, 0, 1, %{})

    path = Path.join(System.tmp_dir!(), "bam-src-#{System.unique_integer([:positive])}.bin")
    File.write!(path, "hello")
    on_exit(fn -> File.rm(path) end)

    assert {:ok, file} = BAM.Source.File.open(path)
    assert {:ok, 5} = BAM.Source.File.size(file)
    assert {:ok, "he"} = BAM.Source.File.pread(file, 0, 2)
    assert {:ok, <<>>} = BAM.Source.File.pread(file, 20, 2)
    assert {:error, %{reason: :offset}} = BAM.Source.File.pread(file, -1, 1)
    assert {:ok, _} = BAM.Source.File.close(file)
    assert {:ok, _} = BAM.Source.File.close(file)
    assert {:error, %{category: :closed}} = BAM.Source.File.pread(file, 0, 1)
    assert {:error, %{category: :not_found}} = BAM.Source.File.open(path <> ".missing")

    sink_path = Path.join(System.tmp_dir!(), "bam-sink-#{System.unique_integer([:positive])}.bin")
    on_exit(fn -> File.rm(sink_path) end)
    assert {:ok, sink} = BAM.Sink.File.open(sink_path)
    assert {:ok, sink} = BAM.Sink.File.write(sink, "ab")
    assert {:ok, sink} = BAM.Sink.File.close(sink)
    assert {:ok, sink} = BAM.Sink.File.close(sink)
    assert {:error, %{category: :closed}} = BAM.Sink.File.write(sink, "c")
    assert File.read!(sink_path) == "ab"
    assert {:error, %{category: :io}} = BAM.Sink.File.open(Path.join(sink_path, "nested"))

    memory_sink = BAM.Sink.Memory.new()
    assert {:ok, memory_sink} = BAM.Sink.Memory.write(memory_sink, "xy")
    assert {:ok, memory_sink} = BAM.Sink.Memory.close(memory_sink)
    assert {:error, %{category: :closed}} = BAM.Sink.Memory.write(memory_sink, "z")
    assert BAM.Sink.Memory.to_binary(memory_sink) == "xy"
  end

  test "public API rejects bad arguments and bang helpers raise" do
    assert {:error, %{reason: :path}} = BAM.open(:nope)
    assert {:error, %{reason: :source}} = BAM.open("x.bam", source: :nope)

    assert_raise BAM.Error, fn ->
      BAM.open!("missing-#{System.unique_integer([:positive])}.bam")
    end

    {:ok, handle} = BAM.open({:memory, <<>>})
    assert {:error, %{category: :truncated}} = BAM.info(handle)
    assert_raise BAM.Error, fn -> BAM.info!(handle) end
    :ok = BAM.close(handle)
    :ok = BAM.close(handle)
    assert {:error, %{category: :closed}} = BAM.metadata(handle)

    {:ok, header} = BAM.Header.new([%{name: "chr1", length: 20}])

    record = %BAM.Alignment{
      qname: "r",
      flag: 0,
      reference: "chr1",
      pos: 0,
      mapq: 1,
      cigar: [{"M", 1}],
      sequence: "A",
      quality_raw: <<10>>
    }

    assert {:ok, binary} = BAM.write({:memory, :binary}, header, [record])
    assert is_binary(BAM.write!({:memory, :binary}, header, [record]))

    assert {:error, %{reason: :index}} =
             BAM.write({:memory, :binary}, header, [record], index: :bai)

    assert {:error, %{reason: :compression_level}} =
             BAM.write({:memory, :binary}, header, [record], compression_level: 12)

    assert_raise BAM.Error, fn -> BAM.write!(:nope, header, []) end

    {:ok, handle} = BAM.open({:memory, binary})

    assert {:error, %{reason: :region}} =
             BAM.read(handle, %{reference: "chr1", start: 5, stop: 1})

    assert {:error, %{reason: :region}} = BAM.read(handle, %{start: 0})
    assert_raise BAM.Error, fn -> BAM.read!(handle, "missing") end
    :ok = BAM.close(handle)
  end

  test "mix tasks for inspect, tutorials, and a short bench run" do
    import ExUnit.CaptureIO

    assert_raise Mix.Error, fn -> Mix.Tasks.Bam.Inspect.run([]) end
    assert capture_io(fn -> Mix.Tasks.Bam.Tutorials.run([]) end) =~ "checked"

    capture_io(fn ->
      Mix.Tasks.Bam.Bench.run(["--records", "2", "--time", "0.05", "--memory-time", "0"])
    end)
  end

  test "public codecs cover the remaining SAM, index, and source branches" do
    assert Exception.message(BAM.Error.exception(reason: :x, category: :io, message: "hello")) ==
             "hello"

    assert BAM.Error.new(:io, :reason, "m").context == %{}
    assert BAM.Error.invalid_argument(:mode, "bad").context.format == :bam
    assert BAM.Error.unsupported(:cram, "no").category == :unsupported
    assert BAM.Flags.bits() |> Keyword.get(:paired) == 1
    assert {:ok, :missing} = BAM.Quality.from_sam("*")
    assert BAM.Cigar.format([]) == "*"
    assert {:error, %{reason: :bad_cigar}} = BAM.Cigar.parse(String.duplicate("9", 12) <> "M")
    assert BAM.Sequence.alphabet() =~ "="
    assert {:error, %{reason: :bad_sequence}} = BAM.Sequence.encode("X")
    assert {:error, %{reason: :bad_sequence}} = BAM.Sequence.encode("AX")

    mapped =
      BAM.Alignment.put_end(%BAM.Alignment{
        flag: 0,
        ref_id: 0,
        pos: 0,
        cigar: [{"M", 4}]
      })

    assert BAM.Alignment.overlaps?(mapped, 0, 0, :end)
    refute BAM.Alignment.overlaps?(mapped, 1, 0, 10)
    refute BAM.Alignment.overlaps?(%BAM.Alignment{flag: 4, ref_id: 0, pos: 0}, 0, 0, 10)

    assert {:ok, %{start: 0, stop: :end, reference: "chr1:nope"}} = BAM.SAM.region("chr1:nope")
    assert {:error, %{reason: :region}} = BAM.SAM.region("chr1:10-1")
    assert {:ok, %{reference: "chr1:1-x"}} = BAM.SAM.region("chr1:1-x")
    assert {:error, %{reason: :region}} = BAM.SAM.region(1)

    {:ok, header} = BAM.Header.new([%{name: "chr1", length: 20}])
    assert BAM.Header.format_text(%BAM.Header{lines: []}) == ""
    assert BAM.Header.ref_name(header, -1) == nil
    assert {:incomplete, :header} = BAM.Header.decode_bam(<<>>, BAM.Limits.default())

    assert {:error, %{reason: :bam_magic}} =
             BAM.Header.decode_bam("XXXXYYYY", BAM.Limits.default())

    assert {:error, %{reason: :bam_magic}} =
             BAM.Header.decode_bam(<<"BAM", 2, 0::little-signed-32>>, BAM.Limits.default())

    assert {:error, %{reason: :header_length}} =
             BAM.Header.decode_bam(<<"BAM", 1, -1::little-signed-32>>, BAM.Limits.default())

    assert {:ok, %{lines: [%{type: "CO"}]}} = BAM.Header.parse_text("@CO\tnote\n")
    assert {:error, %{reason: :header_line}} = BAM.Header.parse_text("nope\n")
    assert {:error, %{reason: :header_line}} = BAM.Header.parse_text("@X\n")
    assert {:error, %{reason: :header_line}} = BAM.Header.parse_text("@HD\tSO:unsorted\n")
    assert {:error, %{reason: :header_line}} = BAM.Header.parse_text("@SQ\tSN:chr1\n")

    assert {:error, %{reason: :header_line}} =
             BAM.Header.parse_text("@SQ\tSN:chr1\tLN:20\tnotag\n")

    assert {:error, %{reason: :header_line}} =
             BAM.Header.parse_text("@HD\tVN:1.6\n@HD\tVN:1.6\n")

    star = "*\t4\t*\t0\t0\t*\t*\t0\t0\t*\t*"
    assert {:ok, %{sequence: "", pos: -1, ref_id: -1}} = BAM.SAM.parse_alignment(star, header)
    mate = "r\t0\tchr1\t1\t1\t1M\t=\t1\t0\tA\t*"
    assert {:ok, %{next_reference: "chr1", next_pos: 0}} = BAM.SAM.parse_alignment(mate, header)
    bad_tag = "r\t0\tchr1\t1\t1\t1M\t*\t0\t0\tA\t*\tNOPE"
    assert {:error, %{reason: :bad_tag}} = BAM.SAM.parse_alignment(bad_tag, header, line: 3)

    assert {:error, %{reason: :sam_line}} =
             BAM.SAM.parse_alignment("r\tnope\t*\t0\t0\t*\t*\t0\t0\t*\t*", header)

    assert {:ok, ""} = BAM.SAM.format(%BAM.Header{lines: []}, [])

    unmapped = %BAM.Alignment{
      qname: "u",
      flag: 4,
      ref_id: -1,
      pos: -1,
      mapq: 0,
      cigar: [],
      next_ref_id: -1,
      next_pos: -1,
      tlen: 0,
      sequence: "",
      quality_raw: <<>>,
      tags: []
    }

    assert {:ok, line} = BAM.SAM.format_alignment(unmapped, header)
    assert line =~ "\t*\t0\t0\t*\t*\t0\t0\t*\t*"

    bai = %BAM.Index{
      format: :bai,
      min_shift: 14,
      depth: 5,
      references: [
        %{
          bins: %{
            0 => %{
              loff: nil,
              chunks: [
                %{beg: 10, end: 30},
                %{beg: 20, end: 50},
                %{beg: 80, end: 90},
                %{beg: 100, end: 100}
              ]
            }
          },
          linear: [],
          meta: nil
        }
      ],
      n_no_coor: 0
    }

    assert {:ok, [%{beg: 10, end: 50}, %{beg: 80, end: 90}]} = BAM.Index.chunks(bai, 0, 0, 100)
    assert {:ok, []} = BAM.Index.chunks(bai, 0, 1, 1)
    assert {:ok, []} = BAM.Index.chunks(bai, 3, 0, 1)
    assert {:error, %{reason: :region}} = BAM.Index.chunks(bai, 0, 5, 1)

    wide = %{
      bai
      | references: [
          %{bins: %{0 => %{loff: nil, chunks: [%{beg: 1, end: 2}]}}, linear: [], meta: nil}
        ]
    }

    assert {:ok, [%{beg: 1, end: 2}]} = BAM.Index.chunks(wide, 0, 0, 50_000_000)

    {:ok, encoded} = BAM.Index.BAI.encode(bai)
    assert {:ok, %{format: :bai}} = BAM.Index.BAI.decode(encoded)
    assert {:error, %{category: :unsupported}} = BAM.Index.BAI.encode(%{bai | format: :csi})
    assert {:error, %{reason: :bai_magic}} = BAM.Index.BAI.decode("nope")

    assert {:error, %{category: :truncated}} =
             BAM.Index.BAI.decode(<<"BAI", 1, 1::little-signed-32>>)

    assert {:error, %{reason: :reference_count}} =
             BAM.Index.BAI.decode(<<"BAI", 1, -1::little-signed-32>>)

    assert {:error, %{reason: :trailing_bytes}} =
             BAM.Index.BAI.decode(<<"BAI", 1, 0::little-signed-32, 1>>)

    csi = %{bai | format: :csi, aux: <<>>}
    {:ok, raw} = BAM.Index.CSI.encode(csi)
    assert {:ok, %{format: :csi}} = BAM.Index.CSI.decode(raw)
    {:ok, gz} = BAM.Index.CSI.compress(csi)
    assert {:ok, %{format: :csi}} = BAM.Index.CSI.decode(gz)
    assert {:error, %{category: :unsupported}} = BAM.Index.CSI.encode(bai)
    assert {:error, %{reason: :csi_magic}} = BAM.Index.CSI.decode("nope")
    assert {:error, %{category: :truncated}} = BAM.Index.CSI.decode(<<"CSI", 1>>)

    arrays = [
      {"c", [-1, 2]},
      {"s", [-400, 5]},
      {"S", [400, 5]},
      {"i", [-90_000, 1]},
      {"I", [3_000_000_000, 1]},
      {"f", [1.25, 2.5]}
    ]

    for {type, values} <- arrays do
      tag = %BAM.Tag{name: "XA", type: "B", value: %{element_type: type, values: values}}
      assert {:ok, blob} = BAM.Tag.encode([tag])
      assert {:ok, [decoded]} = BAM.Tag.decode(blob, BAM.Limits.default())
      assert decoded.value.element_type == type

      if type == "f" do
        Enum.zip(decoded.value.values, values)
        |> Enum.each(fn {got, want} -> assert_in_delta got, want, 0.001 end)
      else
        assert decoded.value.values == values
      end
    end

    raw_array = <<?C, 1::little-signed-32, 9>>

    assert {:ok, _} =
             BAM.Tag.encode([
               %BAM.Tag{
                 name: "XA",
                 type: "B",
                 value: %{element_type: "C", values: [9]},
                 raw: raw_array
               }
             ])

    assert {:error, %{reason: :bad_tag}} =
             BAM.Tag.encode([%BAM.Tag{name: "N", type: "A", value: "A"}])

    assert {:ok, "XA:A:Z"} = BAM.Tag.format_sam(%BAM.Tag{name: "XA", type: "A", value: "Z"})
    assert {:ok, text} = BAM.Tag.format_sam(%BAM.Tag{name: "Xf", type: "f", value: 1.5})
    assert text =~ "Xf:f:"

    path = Path.join(System.tmp_dir!(), "bam-src-#{System.unique_integer([:positive])}.bin")
    File.write!(path, "hello")
    on_exit(fn -> File.rm(path) end)
    assert {:ok, file} = BAM.Source.File.open(path)
    assert {:ok, released} = BAM.Source.File.close(file)
    assert {:error, %{category: :closed}} = BAM.Source.File.pread(released, 0, 1)
    assert {:ok, _} = BAM.Source.File.close(released)
    assert {:error, %{category: :io}} = BAM.Source.File.open(System.tmp_dir!())

    {:ok, owner} = BAM.Source.File.open(path)
    GenServer.stop(owner.owner)
    {:ok, idle} = GenServer.start(BAM.Source.File, %{closed: false})
    GenServer.stop(idle)

    {:ok, closed_pid} =
      GenServer.start(BAM.Source.File, %{fd: nil, path: "x", size: 0, closed: true})

    assert {:error, %{category: :closed}} = GenServer.call(closed_pid, {:pread, 0, 1, "x"})
    assert :ok = GenServer.call(closed_pid, :close)

    assert {:error, %{reason: :mode}} = BAM.open({:memory, <<>>}, mode: :nope)
    assert {:error, %{reason: :limits}} = BAM.open({:memory, <<>>}, limits: :nope)

    {:ok, written} = BAM.Header.new([%{name: "chr1", length: 20}])

    record = %BAM.Alignment{
      qname: "r",
      flag: 0,
      reference: "chr1",
      pos: 0,
      mapq: 1,
      cigar: [{"M", 1}],
      sequence: "A",
      quality_raw: <<10>>
    }

    bam_path = Path.join(System.tmp_dir!(), "bam-cov-#{System.unique_integer([:positive])}.bam")
    on_exit(fn -> File.rm(bam_path) end)
    :ok = BAM.write(bam_path, written, [record])
    {:ok, handle} = BAM.open(bam_path)
    assert %BAM.Header{} = BAM.metadata!(handle)
    assert {:error, %{category: :not_found}} = BAM.read(handle, "chr1:1-2")
    assert {:error, %{category: :io}} = BAM.read(handle, "chr1:1-2", index: System.tmp_dir!())
    :ok = BAM.close!(handle)

    empty = Path.join(System.tmp_dir!(), "bam-empty-#{System.unique_integer([:positive])}.bam")
    File.write!(empty, <<>>)
    on_exit(fn -> File.rm(empty) end)

    assert_raise Mix.Error, fn -> Mix.Tasks.Bam.Inspect.run([empty]) end
    assert_raise Mix.Error, fn -> Mix.Tasks.Bam.Inspect.run(["#{empty}.missing"]) end
  end

  defp put_values(%BAM.Tag{value: value} = tag, values) do
    %{tag | value: %{value | values: values}}
  end
end
