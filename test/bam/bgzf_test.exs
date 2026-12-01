defmodule BAM.BGZFTest do
  use ExUnit.Case, async: true

  alias BAM.BGZF
  alias BAM.Source.Memory

  test "the empty terminator round-trips and is recognised" do
    assert {:ok, block, <<>>} = BGZF.parse_member(BGZF.eof_block())
    assert block.eof?
    assert block.uncompressed == <<>>
    assert block.isize == 0
    assert block.crc32 == 0
  end

  test "compress then parse returns the original bytes" do
    payload = "ACGT" <> :binary.copy(<<0>>, 100)
    assert {:ok, compressed} = BGZF.compress(payload, compression_level: 0)
    assert {:ok, ^payload} = BGZF.decompress_all(compressed)
  end

  test "a bad CRC is rejected" do
    {:ok, member} = BGZF.build_member("hello", compression_level: 0)
    <<head::binary-size(byte_size(member) - 5), byte, tail::binary>> = member
    flipped = head <> <<Bitwise.bxor(byte, 0xFF)>> <> tail
    assert {:error, %{category: :checksum}} = BGZF.parse_member(flipped)
  end

  test "a truncated member is rejected" do
    {:ok, member} = BGZF.build_member("hello", compression_level: 0)
    assert {:error, %{category: :truncated}} = BGZF.parse_member(binary_part(member, 0, 10))
  end

  test "plain gzip without BC is not BGZF" do
    assert {:error, %{reason: :not_bgzf}} =
             BGZF.parse_member(<<0x1F, 0x8B, 8, 0, 0, 0, 0, 0, 0, 255, 3, 0>>)
  end

  test "read_member does not pull the following member" do
    {:ok, first} = BGZF.build_member("one", compression_level: 0)
    {:ok, second} = BGZF.build_member("two", compression_level: 0)
    binary = first <> second <> BGZF.eof_block()
    {:ok, source} = Memory.open(binary)
    assert {:ok, block, next} = BGZF.read_member(Memory, source, 0)
    assert block.uncompressed == "one"
    assert next == byte_size(first)
    assert {:ok, second_block, _} = BGZF.read_member(Memory, source, next)
    assert second_block.uncompressed == "two"
  end

  test "virtual offsets split back into the same pair" do
    {:ok, voff} = BGZF.virtual_offset(123_456, 9)
    assert BGZF.split_virtual_offset(voff) == {123_456, 9}
    assert {:error, %{category: :invalid_argument}} = BGZF.virtual_offset(1, 65_536)
  end

  test "an oversized BSIZE is rejected" do
    {:ok, member} = BGZF.build_member("hello", compression_level: 0)
    # BC bsize sits at bytes 16..17 of a member we built.
    <<head::binary-size(16), _bsize::16, tail::binary>> = member
    forged = head <> <<0xFF, 0xFF>> <> tail
    assert {:error, error} = BGZF.parse_member(forged)
    assert error.category in [:corrupt, :truncated, :checksum, :resource_limit]
  end
end
