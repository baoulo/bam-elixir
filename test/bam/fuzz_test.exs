defmodule BAM.FuzzTest do
  use ExUnit.Case, async: false
  use ExUnitProperties

  @moduletag timeout: 120_000

  property "generated alignments survive a BAM round trip" do
    header = header()

    check all(records <- list_of(alignment_gen(), max_length: 6), max_runs: 20) do
      assert {:ok, binary} = BAM.write({:memory, :binary}, header, records, compression_level: 0)
      {:ok, handle} = BAM.open({:memory, binary})
      got = BAM.stream(handle) |> Enum.to_list()

      assert Enum.map(got, & &1.qname) == Enum.map(records, & &1.qname)
      assert Enum.map(got, & &1.pos) == Enum.map(records, & &1.pos)
      assert Enum.map(got, & &1.sequence) == Enum.map(records, & &1.sequence)
    end
  end

  property "a one-byte mutation raises BAM.Error or decodes" do
    {:ok, binary} = BAM.write({:memory, :binary}, header(), [one()], compression_level: 0)

    check all(
            index <- integer(0..(byte_size(binary) - 1)),
            value <- byte(),
            max_runs: 25
          ) do
      <<prefix::binary-size(index), _old, suffix::binary>> = binary
      mutated = prefix <> <<value>> <> suffix
      assert :ok = consume(mutated)
    end
  end

  defp consume(binary) do
    case BAM.open({:memory, binary}, mode: :permissive) do
      {:error, %BAM.Error{}} ->
        :ok

      {:ok, handle} ->
        try do
          assert is_list(BAM.stream(handle, mode: :permissive) |> Enum.to_list())
          :ok
        rescue
          _error in BAM.Error ->
            :ok = BAM.close(handle)
            :ok

          error ->
            path =
              Path.join([
                File.cwd!(),
                "test",
                "fixtures",
                "regressions",
                "mutated-#{System.unique_integer([:positive])}.bam"
              ])

            File.mkdir_p!(Path.dirname(path))
            File.write!(path, binary)
            reraise error, __STACKTRACE__
        end
    end
  end

  defp header do
    {:ok, header} = BAM.Header.new([%{name: "chr1", length: 1000}], version: "1.6")
    header
  end

  defp one do
    %BAM.Alignment{
      qname: "r",
      flag: 0,
      reference: "chr1",
      pos: 0,
      mapq: 10,
      cigar: [{"M", 2}],
      sequence: "AC",
      quality_raw: <<10, 10>>
    }
  end

  defp alignment_gen do
    gen all(
          name <- string(:alphanumeric, min_length: 1, max_length: 6),
          pos <- integer(0..40),
          len <- integer(1..6),
          base <- member_of(~w(A C G T)),
          flag <- member_of([0, 16])
        ) do
      %BAM.Alignment{
        qname: name,
        flag: flag,
        reference: "chr1",
        pos: pos,
        mapq: 20,
        cigar: [{"M", len}],
        sequence: String.duplicate(base, len),
        quality_raw: :binary.copy(<<15>>, len)
      }
    end
  end
end
