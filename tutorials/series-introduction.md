# Series introduction

Nine drafts about reading and writing BAM from Elixir. They follow one synthetic file, `test/fixtures/tiny.bam`, and the modules under `lib/bam/`. The drafts are unpublished. `reviewed: false` on each article means a person has not signed off.

## Dependencies

| Article | Needs |
| --- | --- |
| 01 SAM and BAM | Elixir 1.18 and this repository |
| 02 BGZF | 01 |
| 03 Header | 01, 02 |
| 04 Alignment record | 01–03 |
| 05 Streaming | 04 |
| 06 Tags and qualities | 04 |
| 07 BAI and CSI | 02, 05 |
| 08 Writing | 03, 04, 07 |
| 09 Storage and CRAM | 02, 08 |

Article 06 can be read before article 05. The others are easier in order.

## Suggested sequence

The publication plan's list is a reading order, not a calendar. A reader who only wants region queries can stop after article 07. A reader who wants to emit BAM continues through 08. Article 09 is the boundary: CRAM is named so the series does not pretend this library covers it.

## Citations

- SAMv1, format 1.6, PDF dated 12 Aug 2025, hts-specs printing `b5341fb`. <https://samtools.github.io/hts-specs/SAMv1.pdf>
- SAMtags. <https://samtools.github.io/hts-specs/SAMtags.pdf>
- CSIv1. <https://samtools.github.io/hts-specs/CSIv1.pdf>
- samtools 1.25 and htslib 1.25, used as an oracle on 2026-11-30. Not a compile dependency.
- This tree, version 0.1.0, untagged. `docs/specification-notes.md` records the pin.

## Review checklist

- [ ] The `# check` fences still pass under `mix bam.tutorials`
- [ ] Positions in the prose use zero-based BAM coordinates when they talk about `BAM.Alignment.pos`, and one-based coordinates when they talk about SAM or samtools
- [ ] No sentence claims CRAM support, cloud IO, or a Hex release
- [ ] Benchmark figures match `docs/benchmarks.md` and name the machine
- [ ] The fixture is still the synthetic file described in `test/fixtures/PROVENANCE.md`
- [ ] Diagrams in `tutorials/assets/` match the figures in the articles
- [ ] A reviewer who knows SAMv1 has set `reviewed: true` only after reading the draft

## Inventory

| File | Title | Snippet |
| --- | --- | --- |
| `01-sam-bam-alignment-files.md` | SAM, BAM, and Why Sequencing Needs Alignment Files | Opens `tiny.bam`, checks version, references, and query names |
| `02-bgzf-seekable-compression.md` | Inside BGZF | Builds a level-0 member, parses the EOF block, splits a virtual offset |
| `03-bam-header-dictionary.md` | Header and reference dictionary | Encodes and decodes a one-reference header |
| `04-decoding-alignments.md` | Flags, CIGAR, packed bases | Reads `r1` and `r3` from the fixture |
| `05-streaming-alignments.md` | Streaming | Counts, filters `chr1`, and shows the handle closes |
| `06-tags-and-qualities.md` | Tags and qualities | Checks `NM` and `IIII` |
| `07-bai-and-csi.md` | Region queries | `chr1:1-4` returns `r1`, `[4, 5)` returns nothing |
| `08-writing-bam.md` | Writing | SAM text to memory BAM and back |
| `09-bam-cram-storage.md` | Storage and CRAM | Confirms the fixture is a small readable BAM and states CRAM is out of scope |
