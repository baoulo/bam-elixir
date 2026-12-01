---
title: Understanding BAM Tags and Quality Scores
abstract: Optional fields hang off the end of a record. Integer tags are stored in the smallest BAM code that fits. Quality bytes are Phred scores, and SAM can only print scores 0 through 93. This article reads the NM tag and the IIII qualities on the synthetic fixture.
stage: 5
status: draft
date: 2026-11-30
keywords: [SAM tags, Phred, quality, NM]
prerequisites: [Tutorial 4]
reading_time: 8 minutes
library: 0.1.0 (working tree, not a tagged commit)
reviewed: false
---

# Understanding BAM Tags and Quality Scores

Tags are the optional columns at the end of a SAM line, written `TAG:TYPE:VALUE`. BAM stores the same payload in a typed binary. The type byte is one of `A c C s S i I f Z H B`. `BAM.Tag` decodes and encodes that list. Tag names stay two-byte binaries. The module does not turn `NM` into an atom.

Integers use the narrowest code that fits. A value that fits in a signed byte becomes `c`. An unsigned byte that does not fit in `c` becomes `C`, then `s`, `S`, `i`, and `I`. SAM text usually prints every integer as `i`. Parsing `NM:i:0` therefore comes back from a BAM round trip as a small integer code, often `C` or `c`, with the same numeric value. A value outside the int32 and uint32 ranges is a SAM error. It is not a crash inside `smallest_integer/1`, because the SAM parser rejects it first.

Float tags keep the original four bytes on `:raw`. Two encodings of the same float can round-trip as the same number and still differ in those bytes. The writer uses `:raw` when it is present.

Qualities are one byte per base. The byte is the Phred score, not the printable character. SAM stores `score + 33`, and that character must sit between `!` and `~`, so the printable range is 0 through 93. `BAM.Quality.to_sam/1` returns an error for a higher score instead of clamping it. The raw bytes remain on the alignment. A string of `0xFF` bytes, or an empty binary, is missing, and SAM writes `*`.

```mermaid
flowchart LR
  sam[NM:i:0] --> parse[BAM.Tag.parse_sam]
  parse --> bam[type C or c and value 0]
  qual[IIII] --> phred[scores 40 40 40 40]
```

Source: `tutorials/assets/06-tags.mmd`.

Array tags, type `B`, carry an element type and a count, then that many values. The count is checked against `max_aux_array`. A hostile count is a resource-limit error.

```elixir
# check
{:ok, handle} = BAM.open("test/fixtures/tiny.bam")
[first | _] = BAM.stream(handle) |> Enum.to_list()
tag = hd(first.tags)
assert tag.name == "NM"
assert tag.value == 0
assert tag.type in ["c", "C"]
assert {:ok, "IIII"} = BAM.Quality.to_sam(first.quality_raw)

assert {:ok, %{name: "NM", value: 1}} = BAM.Tag.parse_sam("NM:i:1")
assert BAM.Quality.missing?(<<0xFF, 0xFF>>)
```

The fixture stores `NM:i:0` and qualities `IIII`. After a BAM round trip the value is still 0 and the type is a one-byte integer code. `to_sam/1` turned the four Phred-40 bytes back into `IIII`. `parse_sam/1` accepted `NM:i:1`. Two `0xFF` bytes count as missing qualities.

## Exercise

Call `BAM.Quality.to_sam(<<94>>)`. What error comes back, and why is 94 outside the SAM range when 93 is inside it?

## What can go wrong

An unknown type byte in the middle of the auxiliary area means the rest of the record cannot be split into tags. That error is fatal in permissive mode as well, because the reader would otherwise invent a boundary. A `Z` string that is not NUL-terminated inside the record is `:bad_tag`. Printing a Phred score above 93 as SAM fails on purpose. Callers that need the score can read `quality_raw`.

## References

- [SAMtags](https://samtools.github.io/hts-specs/SAMtags.pdf)
- `lib/bam/tag.ex`, `lib/bam/quality.ex`
