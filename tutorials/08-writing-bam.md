---
title: Writing BAM and Checking with samtools
abstract: BAM.write/4 emits BGZF, the empty terminator, and an optional BAI or CSI sidecar. samtools quickcheck and samtools view are the differential check. This article writes one read in memory and reads it back.
stage: 5
status: draft
date: 2026-11-30
keywords: [BAM writer, samtools, round trip]
prerequisites: [Tutorials 3, 4, and 7]
reading_time: 8 minutes
library: 0.1.0 (working tree, not a tagged commit)
reviewed: false
---

# Writing BAM and Checking with samtools

`BAM.write/4` takes a header, a list of alignments, and either a path or `{:memory, :binary}`. A path is written to `path.partial` and renamed only after the EOF block is on disk. `index: :bai` or `index: :csi` writes the sidecar next to a path. An in-memory destination cannot grow a sidecar. The index builder requires records grouped by reference and sorted by position.

The writer resolves reference names to ids before it encodes. A struct with `reference: "chr1"` and the default `ref_id` of `-1` is placed on `chr1`. Unplaced reads, with `ref_id` still `-1`, increment `n_no_coor` and do not open a chunk. Compression level defaults to 6. Level 0 stores the payload. Higher levels can differ across OTP `:zlib` builds, so tests that compare compressed bytes use level 0, and tests that compare records accept either level.

On 2026-11-30, samtools 1.25 `quickcheck -v` exited 0 on a level-6 file this library wrote, and `samtools view` matched name, flag, reference, one-based position, MAPQ, CIGAR, sequence, and quality. That run is recorded in `docs/compatibility.md`. A machine without samtools skips `test/bam/samtools_test.exs`. The skip is not a pass.

```mermaid
flowchart LR
  sam[SAM text] --> parse[BAM.SAM.parse]
  parse --> write[BAM.write]
  write --> bgzf[BGZF plus EOF]
  bgzf --> read[BAM.stream]
```

Source: `tutorials/assets/08-write.mmd`.

`BAM.SAM.parse/1` reads the header and the alignment lines. SAM position 1 becomes BAM position 0. `BAM.SAM.format/2` writes the text back. Unknown header lines such as `@CO` survive the trip. The committed fixture was produced by this writer and then checked with samtools. See `test/fixtures/PROVENANCE.md`.

```elixir
# check
text = """
@HD\tVN:1.6\tSO:coordinate
@SQ\tSN:chr1\tLN:1000
r1\t0\tchr1\t1\t30\t4M\t*\t0\t0\tACGT\tIIII
"""

{:ok, header, [record]} = BAM.SAM.parse(text)
assert record.pos == 0
{:ok, binary} = BAM.write({:memory, :binary}, header, [record], compression_level: 0)
{:ok, handle} = BAM.open({:memory, binary})
[got] = BAM.stream(handle) |> Enum.to_list()
assert got.qname == "r1"
assert got.sequence == "ACGT"
assert got.pos == 0
{:ok, block, _rest} = BAM.BGZF.parse_member(binary)
assert match?(<<"BAM", 1, _::binary>>, block.uncompressed)
```

SAM position 1 became BAM `pos` 0. The memory BAM inflated to a buffer that starts with the real magic byte, not the character `1`. The streamed record kept the name `r1` and the sequence `ACGT`. `parse_member/2` stopped at the first BGZF member, which is the header and the record at level 0, because both fit in one block. The EOF member is the tail.

## Exercise

Write the same record to a temporary path with `index: :bai` and compression level 6. If samtools is installed, run `samtools quickcheck -v` on the BAM and `samtools view` on `chr1:1-4`. Which query name do both tools return?

## What can go wrong

An index written from unsorted records returns `:unsorted` and deletes the partial file. Forgetting the EOF block makes strict readers raise `:missing_eof`. samtools reports that class of file as an exec-format error rather than a tidy BAM error. A Phred score above 93 cannot be formatted as SAM. The BAM file can still store the byte. `compression_level` outside 0..9 is `:invalid_argument`.

## References

- [SAMv1](https://samtools.github.io/hts-specs/SAMv1.pdf)
- `lib/bam/writer.ex`, `lib/bam/sam.ex`
- `test/bam/samtools_test.exs`
- `docs/compatibility.md`
