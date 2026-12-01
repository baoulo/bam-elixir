---
title: SAM, BAM, and Why Sequencing Needs Alignment Files
abstract: A read is a string. An alignment file says where that string sits on a reference, how sure the aligner was, and which bases were clipped or inserted. SAM is the text form. BAM is the same information in BGZF-compressed binary. This article uses a three-read synthetic file to show both.
stage: 5
status: draft
date: 2026-11-30
keywords: [SAM, BAM, alignment, Elixir]
prerequisites: [Elixir 1.18, this repository]
reading_time: 8 minutes
library: 0.1.0 (working tree, not a tagged commit)
reviewed: false
---

# SAM, BAM, and Why Sequencing Needs Alignment Files

A sequencer reports bases. An aligner then decides where those bases belong on a reference sequence, which of them matched, and which of them were inserted, deleted, or clipped. That decision is the alignment. A pipeline that calls variants, counts coverage, or checks a gene needs the decision, not only the original read.

SAM writes the decision as text. One line is one segment. The columns are the read name, a bit field of flags, the reference name, a one-based position, a mapping quality, a CIGAR string, the mate's location, the sequence, the per-base qualities, and optional tags. The header above those lines names the references and their lengths. The format is defined by [SAMv1](https://samtools.github.io/hts-specs/SAMv1.pdf). This library pins format 1.6, the PDF dated 12 Aug 2025. See `docs/specification-notes.md`.

BAM stores the same header and the same records. The text header is length-prefixed. Reference names live again in a binary dictionary, and each record points at a reference by integer id. Positions in the file are zero-based. The bytes are wrapped in BGZF so a reader can jump to a virtual offset instead of scanning from the first byte. `BAM.open/2`, `BAM.info/1`, and `BAM.stream/2` are the entry points in `lib/bam.ex`.

```mermaid
flowchart LR
  sam[SAM text] --> bam[BAM records]
  bam --> bgzf[BGZF members]
  bgzf --> query[Region query]
```

The figure is also `tutorials/assets/01-alignment.mmd`.

The repository ships a synthetic file, `test/fixtures/tiny.bam`. It has two references and three reads. Nothing in it comes from a person. `test/fixtures/PROVENANCE.md` records how it was built and that samtools 1.25 accepted it.

```elixir
# check
{:ok, handle} = BAM.open("test/fixtures/tiny.bam")
{:ok, info} = BAM.info(handle)
assert info.version == "1.6"
assert Enum.map(info.references, & &1.name) == ["chr1", "chr2"]
:ok = BAM.close(handle)

{:ok, handle} = BAM.open("test/fixtures/tiny.bam")
names = BAM.stream(handle) |> Enum.map(& &1.qname)
assert names == ["r1", "r2", "r3"]
```

`BAM.info/1` returned version 1.6 and the names `chr1` and `chr2`. The stream then yielded `r1`, `r2`, and `r3` in file order. The first call closes the handle before the second open. `stream/2` closes the handle when the `Enum` finishes. The parser read the BGZF member that holds the header, checked the magic byte after `BAM`, and decoded the reference dictionary. It then walked alignment records until the empty terminator.

The same three reads as SAM text look like this:

```text
r1  0   chr1  1   30  4M  *  0  0  ACGT  IIII  NM:i:0
r2  0   chr1  10  30  2M  *  0  0  TT    II
r3  16  chr2  1   30  2M  *  0  0  GG    II
```

`r1` sits at SAM position 1, which is BAM position 0. `r3` has flag 16, the reverse-strand bit. The library keeps that integer and can name the bit with `BAM.Flags.decode/1`.

## Exercise

Open `test/fixtures/tiny.bam` and print `pos` and `sequence` for each record. Explain why `r1` has `pos` 0 while a SAM viewer prints position 1.

## What can go wrong

A file that starts with gzip bytes but has no `BC` subfield is not BGZF, and `BAM.open/2` followed by `info/1` returns `%BAM.Error{}` rather than a header. A BAM magic whose fourth byte is not 1 is rejected even when the first three bytes are `BAM`. Elixir string escapes do not turn `\1` into that byte. The codec uses `<<"BAM", 1>>`.

## References

- [SAMv1](https://samtools.github.io/hts-specs/SAMv1.pdf)
- `lib/bam.ex`, `lib/bam/header.ex`, `lib/bam/alignment.ex`
- `docs/specification-notes.md`
