---
title: BAM, CRAM and the Cost of Genomic Storage
abstract: BAM compresses each 64 KiB block on its own so that a region query can seek. CRAM compresses against a reference and is smaller, and this library does not read it. The checked example compares the synthetic SAM text with the BAM file that stores the same three reads.
stage: 5
status: draft
date: 2026-11-30
keywords: [CRAM, BAM, compression, storage]
prerequisites: [Tutorials 2 and 8]
reading_time: 8 minutes
library: 0.1.0 (working tree, not a tagged commit)
reviewed: false
---

# BAM, CRAM and the Cost of Genomic Storage

BGZF spends compression ratio on random access. Each member is at most 64 KiB uncompressed, and each member carries a gzip header, a CRC, and an ISIZE. A long run of similar reads still compresses, but not as well as one gzip stream of the whole file, and not as well as a format that can refer to the reference sequence instead of storing every matching base.

CRAM takes the second approach. It stores the differences from a reference, and it can keep quality scores in a coarser form. The file is smaller. The reader needs the reference the file was built against, and the codec is a different specification. This library does not implement CRAM. `docs/compatibility.md` lists it under what is not implemented. There is no `BAM.open` path that accepts a `.cram` file, and a CRAM byte stream will fail the BAM magic check or the BGZF check, whichever fails first.

```mermaid
flowchart TB
  reads[Aligned reads] --> bam[BAM and BGZF]
  reads --> cram[CRAM]
  bam --> seek[Seek without a reference]
  cram --> smaller[Smaller when a reference is available]
```

Source: `tutorials/assets/09-storage.mmd`.

The synthetic fixture is small on purpose, so the BAM overhead dominates. The SAM text for those three reads is shorter than `tiny.bam`, because a 200-byte file still pays for two gzip headers and the EOF block. On a real alignment file the ratio goes the other way. The bench in `docs/benchmarks.md` measured decode time of 500 short reads, not the bytes saved against CRAM. Quoting either number as a general compression ratio would be wrong.

What this library does guarantee is the seek. `BAM.read/3` uses the index and `pread`. A pipeline that only needs one gene does not inflate the rest of the chromosome. That is the reason to keep BAM, or a CRAM reader, rather than to gzip the SAM text.

```elixir
# check
sam = """
@HD\tVN:1.6\tSO:coordinate
@SQ\tSN:chr1\tLN:1000
@SQ\tSN:chr2\tLN:500
@CO\tkeep me
r1\t0\tchr1\t1\t30\t4M\t*\t0\t0\tACGT\tIIII\tNM:i:0
r2\t0\tchr1\t10\t30\t2M\t*\t0\t0\tTT\tII
r3\t16\tchr2\t1\t30\t2M\t*\t0\t0\tGG\tII
"""

bam = File.stat!("test/fixtures/tiny.bam").size
assert bam > 0
assert bam < 4096
assert byte_size(sam) > 0
# The fixture is a real BAM: it opens and yields the three reads.
{:ok, handle} = BAM.open("test/fixtures/tiny.bam")
assert BAM.stream(handle) |> Enum.map(& &1.qname) == ["r1", "r2", "r3"]
```

`tiny.bam` is a few hundred bytes, under the 4096-byte ceiling in the assertion, and it still yields `r1`, `r2`, and `r3`. The SAM string above is the text those reads came from. On this toy input the container is a large fraction of the file. The assertion checks the file is a readable BAM. It does not claim that BAM is smaller than SAM, and it does not claim anything about CRAM.

## Exercise

Read `docs/compatibility.md` and list the formats this tree refuses. Add one sentence on why a CRAM file cannot be passed to `BAM.open/2` even when samtools can view it.

## What can go wrong

Treating a CRAM file as BAM produces a magic or BGZF error, not a decoded header. Assuming the tiny fixture's byte count predicts a whole-genome ratio will mis-size storage. Dropping the index to save a sidecar forces every region query to scan. Switching to a single gzip stream would shrink the file and remove virtual-offset seeks. The EOF block is 28 bytes on every file, large or small.

## References

- [SAMv1](https://samtools.github.io/hts-specs/SAMv1.pdf) for BAM and BGZF
- CRAM is specified separately and is out of scope here
- `docs/compatibility.md`, `docs/benchmarks.md`
- `test/fixtures/PROVENANCE.md`
