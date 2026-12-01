---
title: Inside BGZF: Seekable Compression on the BEAM
abstract: BGZF is gzip cut into independent members of at most 64 KiB uncompressed. The BC subfield stores the compressed size, which is what makes a virtual offset seekable. This article builds one member with :zlib and reads it back.
stage: 5
status: draft
date: 2026-11-30
keywords: [BGZF, gzip, zlib, virtual offset]
prerequisites: [Tutorial 1, Elixir 1.18]
reading_time: 9 minutes
library: 0.1.0 (working tree, not a tagged commit)
reviewed: false
---

# Inside BGZF: Seekable Compression on the BEAM

Ordinary gzip is one deflate stream. To read a byte near the end, a program inflates everything before it. Alignment files are queried in the middle, so BAM uses BGZF. Each member is a complete gzip member. The uncompressed payload is at most 65,536 bytes. A reader can start at any member, because that member does not depend on the previous one.

The gzip extra field carries a subfield named `BC`. Its two-byte value, `BSIZE`, is the total member length minus one. `BAM.BGZF.read_member/4` reads twelve bytes, then the extra field, then exactly `BSIZE + 1` bytes. The next member stays on disk. That behaviour is tested with a source that records every `pread`.

```mermaid
flowchart LR
  file[File offset] --> member[BGZF member]
  member --> extra[BC and BSIZE]
  extra --> inflate[":zlib" inflate]
  inflate --> plain[Uncompressed bytes]
```

The diagram source is `tutorials/assets/02-bgzf.mmd`.

A virtual offset is not a byte offset. The high bits are the file offset of the member. The low 16 bits are the offset within that member's uncompressed payload. `BAM.BGZF.virtual_offset/2` packs the pair, and `split_virtual_offset/1` unpacks it. The empty terminator is a fixed 28-byte member. `BAM.BGZF.eof_block/0` returns those bytes. A missing terminator is an error, category `:truncated`, reason `:missing_eof`. An empty member that is not that exact block is `:eof_marker`, not a clean end.

Inflation uses OTP `:zlib` with a raw deflate window. CRC32 uses `:erlang.crc32`. ISIZE must equal the inflated size. A wrong CRC is category `:checksum`. The choice of `:zlib` over a NIF is written down in `docs/specification-notes.md`. Members are small enough that the format does not require native code to be correct.

```elixir
# check
{:ok, member} = BAM.BGZF.build_member("hello", compression_level: 0)
{:ok, block, <<>>} = BAM.BGZF.parse_member(member)
assert block.uncompressed == "hello"
assert block.eof? == false

{:ok, eof, <<>>} = BAM.BGZF.parse_member(BAM.BGZF.eof_block())
assert eof.eof?
assert byte_size(BAM.BGZF.eof_block()) == 28

{:ok, packed} = BAM.BGZF.virtual_offset(100, 7)
assert BAM.BGZF.split_virtual_offset(packed) == {100, 7}
```

The level-0 member inflated to `hello`. The EOF block was 28 bytes and `eof?` was true. The virtual offset of file position 100 and uncompressed position 7 split back into `{100, 7}`. `parse_member/2` checked the gzip header flags, the `BC` subfield, the CRC, and ISIZE before it returned the payload. Level 0 stores the bytes. A higher level may produce different compressed bytes on another OTP, which is why tests that compare compressed output use level 0 or compare the inflated records.

## Exercise

Build a member from `"hello"`, flip one byte in the CRC trailer, and call `BAM.BGZF.parse_member/1`. Which `category` comes back?

## What can go wrong

A `BSIZE` of 65535 on a short buffer is a truncated member, not a license to allocate 64 KiB and hope. `framed/4` rejects a `BSIZE` past the 65,536-byte cap and a `BSIZE` smaller than the header. A gzip member without `FEXTRA` is `:not_bgzf`. Concatenating a second member and then calling `parse_member/1` returns that member in the tail. `read_member/4` errors if the tail is non-empty, because `BSIZE` did not frame the member.

## References

- [SAMv1, BGZF section](https://samtools.github.io/hts-specs/SAMv1.pdf)
- `lib/bam/bgzf.ex`
- `test/bam/bgzf_test.exs`
