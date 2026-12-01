---
title: "BAI and CSI: Fetching Only Reads in a Region"
abstract: A BAI or CSI index maps a reference interval to virtual offsets. BAM.read/3 seeks to those offsets and then drops records that miss the half-open range. BAI stops at 512 Mbp. Longer references need CSI.
stage: 5
status: draft
date: 2026-11-30
keywords: [BAI, CSI, binning, region query]
prerequisites: [Tutorials 2 and 5]
reading_time: 10 minutes
library: 0.1.0 (working tree, not a tagged commit)
reviewed: false
---

# BAI and CSI: Fetching Only Reads in a Region

Scanning a BAM to answer "what overlaps this exon" reads every record on the reference. An index stores, for each bin that contains alignments, the virtual-offset range of those records. `BAM.read/3` loads the index, computes the bins that can overlap the query, seeks to each chunk, and then checks the alignment itself. The index is a candidate list. The overlap test is the authority.

BAI is the CSI scheme with `min_shift` 14 and `depth` 5. The finest bins are 16 kbp. The scheme names an exclusive end up to `2^29`, which is 512 Mbp. A reference of that length fits. One more base does not. The 16-bit `bin` field on the BAM record always uses this BAI formula, even when the sidecar is CSI. `BAM.Index.Bin.reg2bin/4` is the function. `reg2bin(0, 1, 14, 5)` is 4681. `reg2bin(0, 536_870_912, 14, 5)` is 0.

```mermaid
flowchart LR
  region[chr1:1-4] --> bins[reg2bins]
  bins --> chunks[BAI chunks]
  chunks --> seek[pread at virtual offset]
  seek --> overlap[end_pos overlaps the interval]
```

Source: `tutorials/assets/07-index.mmd`.

`BAM.SAM.region/1` parses the samtools string. `chr1:1-4` is one-based and inclusive, so the half-open BAM interval is `[0, 4)`. A read at position 0 with CIGAR `4M` ends at 4. It overlaps `[0, 4)` and misses `[4, 5)`. `chr1:5-5` is that second interval. The samtools comparison in `test/bam/samtools_test.exs` checks both edges.

The pseudo-bin 37450 stores the reference's mapped and unmapped counts and its offset span. Those chunks are not seek ranges. Linear-index entries of all-ones mean "no alignment observed in this 16 kbp window" and are stored as `nil`.

CSI uses the same recurrence with a caller-chosen shift and depth, and it may wrap the payload in BGZF. This library writes CSI as well as BAI. A query against a long reference that only has a BAI returns `:needs_csi`.

```elixir
# check
{:ok, handle} = BAM.open("test/fixtures/tiny.bam")
{:ok, overlapping} = BAM.read(handle, "chr1:1-4")
assert Enum.map(overlapping, & &1.qname) == ["r1"]

{:ok, handle} = BAM.open("test/fixtures/tiny.bam")
{:ok, edge} = BAM.read(handle, %{reference: "chr1", start: 4, stop: 5})
assert Enum.map(edge, & &1.qname) == []

assert BAM.Index.Bin.reg2bin(0, 1, 14, 5) == 4681
assert BAM.Index.Bin.bai_reference?(536_870_912)
refute BAM.Index.Bin.bai_reference?(536_870_913)
```

`chr1:1-4` returned `r1`. The half-open interval `[4, 5)` returned no reads, because `r1` ends at 4 and `r2` starts at 10. Bin 4681 is the finest bin for a one-base interval at the start of the reference. Length `2^29` fits in BAI. Length `2^29 + 1` does not.

## Exercise

Query `chr2` with `BAM.read/3` and the string `"chr2"`. Which read do you get, and what interval does a bare reference name become?

## What can go wrong

An index is not a filter. A chunk can contain reads that miss the query, and the overlap test drops them. A file with no `.bai` and no `.csi` makes `read/3` return `:not_found`. Records passed to `BAM.write/4` with `index: :bai` must be grouped by reference and sorted by `pos`. An out-of-order list is `:unsorted`, and the partial BAM is removed. Building a BAI for a reference longer than 512 Mbp and then querying it returns `:needs_csi`.

## References

- [CSIv1](https://samtools.github.io/hts-specs/CSIv1.pdf)
- `lib/bam/index/bin.ex`, `lib/bam/index/bai.ex`, `lib/bam/index/csi.ex`, and `BAM.read/3` in `lib/bam.ex`
- `test/bam/samtools_test.exs`
