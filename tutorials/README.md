# BAM tutorial drafts

Nine unpublished articles about SAM and BAM in Elixir. Start with [series-introduction.md](series-introduction.md) for the order, the citations, and the review checklist. The writing rules are in [editorial-style.md](editorial-style.md). The suggested sequence is in [publication-plan.md](publication-plan.md).

| | Draft | Status |
| --- | --- | --- |
| 01 | [SAM, BAM, and Why Sequencing Needs Alignment Files](01-sam-bam-alignment-files.md) | draft |
| 02 | [Inside BGZF: Seekable Compression on the BEAM](02-bgzf-seekable-compression.md) | draft |
| 03 | [The BAM Header and Reference Sequence Dictionary](03-bam-header-dictionary.md) | draft |
| 04 | [Decoding a BAM Alignment: Flags, CIGAR, and Packed Bases](04-decoding-alignments.md) | draft |
| 05 | [Streaming Millions of Alignments in Elixir](05-streaming-alignments.md) | draft |
| 06 | [Understanding BAM Tags and Quality Scores](06-tags-and-qualities.md) | draft |
| 07 | [BAI and CSI: Fetching Only Reads in a Region](07-bai-and-csi.md) | draft |
| 08 | [Writing BAM and Checking with samtools](08-writing-bam.md) | draft |
| 09 | [BAM, CRAM and the Cost of Genomic Storage](09-bam-cram-storage.md) | draft |

`mix bam.tutorials` evaluates every fence that starts with `# check`. Diagrams live in [assets/](assets/). The sample file is the synthetic BAM described in [fixtures/README.md](fixtures/README.md).

[reading-a-bam.livemd](reading-a-bam.livemd) is a Livebook that writes a three-read BAM, streams it, and queries `chr1:1-2`. Open it with `livebook server tutorials/reading-a-bam.livemd` from this repository.

These pages are not externally reviewed and are not posted anywhere from this repository.
