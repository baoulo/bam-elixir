defmodule BAM.Stage0Test do
  use ExUnit.Case, async: true

  import Bitwise

  doctest BAM.Flags
  doctest BAM.Cigar
  doctest BAM.Sequence
  doctest BAM.Alignment
  doctest BAM.BGZF
  doctest BAM.Index.Bin
  doctest BAM.SAM
  doctest BAM

  test "flag round trip keeps unknown bits" do
    {:ok, flag} = BAM.Flags.encode([:paired, 0x1000])
    decoded = BAM.Flags.decode(flag)
    assert :paired in decoded.set
    assert decoded.unknown_bits == 0x1000
    assert BAM.Flags.encode(flag) == {:ok, flag}
  end

  test "cigar reference and query lengths" do
    {:ok, ops} = BAM.Cigar.parse("8M2I4D1H")
    assert BAM.Cigar.reference_length(ops) == 12
    assert BAM.Cigar.query_length(ops) == 10
    assert BAM.Cigar.format(ops) == "8M2I4D1H"
  end

  test "zero-reference cigar is length 1 for the bin" do
    assert BAM.Index.Bin.bai_bin(0, 0) == BAM.Index.Bin.reg2bin(0, 1, 14, 5)
    assert BAM.Index.Bin.reg2bins(0, 1, 14, 5) == [0, 1, 9, 73, 585, 4681]
  end

  test "a 512 Mbp reference fits in BAI and one more base does not" do
    assert BAM.Index.Bin.bai_reference?(1 <<< 29)
    refute BAM.Index.Bin.bai_reference?((1 <<< 29) + 1)
    assert BAM.Index.Bin.bai_meta_bin() == 37_450
  end

  test "integer tags pick the narrowest BAM code" do
    assert BAM.Tag.smallest_integer(-1) == "c"
    assert BAM.Tag.smallest_integer(200) == "C"
    assert BAM.Tag.smallest_integer(1_000) == "s"
    assert BAM.Tag.smallest_integer(40_000) == "S"
    assert BAM.Tag.smallest_integer(-40_000) == "i"
    assert BAM.Tag.smallest_integer(3_000_000_000) == "I"
  end

  test "tag names stay binaries" do
    {:ok, [tag]} = BAM.Tag.decode(<<"NM", ?C, 2>>, BAM.Limits.default(), :strict)
    assert tag.name == "NM"
    assert tag.type == "C"
    assert tag.value == 2
    {:ok, blob} = BAM.Tag.encode([tag])
    assert blob == <<"NM", ?C, 2>>
  end
end
