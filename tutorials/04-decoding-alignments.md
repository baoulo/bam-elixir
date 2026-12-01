---
title: "Decoding a BAM Alignment: Flags, CIGAR, and Packed Bases"
abstract: An alignment record is a 32-byte core, a read name, CIGAR words, a nybble-packed sequence, quality bytes, and tags. This article decodes the first read of the synthetic fixture and checks the flag, the CIGAR, and the bases.
stage: 5
status: draft
date: 2026-11-30
keywords: [CIGAR, flags, sequence, BAM record]
prerequisites: [Tutorials 1 through 3]
reading_time: 10 minutes
library: 0.1.0 (working tree, not a tagged commit)
reviewed: false
---

# Decoding a BAM Alignment: Flags, CIGAR, and Packed Bases

After the header, the file is a sequence of alignment records. Each record begins with `block_size`, a signed 32-bit count of the bytes that follow. Those bytes are the core, the read name including its NUL, the CIGAR words, the packed sequence, the quality bytes, and the auxiliary tags. `BAM.Record.decode/4` checks every slice against that count. A `block_size` below 32 is corrupt. A `block_size` above `max_record_bytes` is a resource-limit error.

The core holds `refID`, `pos`, the read-name length, MAPQ, the bin, the CIGAR count, the flag, `l_seq`, the mate reference, the mate position, and the template length. `pos` is zero-based or `-1`. `BAM.Alignment.end_pos` is the zero-based exclusive end. It follows the HTSlib `bam_endpos` rule: if the CIGAR consumes no reference bases, the length used for the end is 1, so a placed read ends at `pos + 1`.

```mermaid
flowchart LR
  core[32-byte core] --> name[Read name]
  name --> cigar[CIGAR words]
  cigar --> seq[Packed sequence]
  seq --> qual[Quality bytes]
  qual --> aux[Tags]
```

Source: `tutorials/assets/04-record.mmd`.

Flags are a 16-bit integer. `BAM.Flags` names the twelve bits from the specification and returns any other bits in `:unknown_bits`. The names are atoms owned by the module. They are not built by interning file text. Flag 16 is `:reverse`. Flag `0x63` is paired, proper pair, mate reverse, and read 1.

CIGAR operations are 32-bit words. The low 4 bits are the operation, the high 28 bits are the length. The operation codes are the fixed binaries `M I D N S H P = X`. Query-consuming operations are `M I S = X`. Their lengths must sum to `l_seq` when `l_seq` is positive. `BAM.Cigar.reference_length/1` ignores insertions and clips.

Sequence bytes pack two bases per byte, high nybble first. The alphabet is `=ACMGRSVTWYHKDBN`. An odd length leaves the low nybble zero. Qualities are raw Phred bytes. A run of `0xFF` means the qualities are missing, which SAM writes as `*`.

```elixir
# check
{:ok, handle} = BAM.open("test/fixtures/tiny.bam")
[first, _second, third] = BAM.stream(handle) |> Enum.to_list()

assert first.qname == "r1"
assert first.pos == 0
assert first.end_pos == 4
assert first.sequence == "ACGT"
assert BAM.Cigar.format(first.cigar) == "4M"
assert BAM.Flags.decode(first.flag).set == []

assert third.reference == "chr2"
assert :reverse in BAM.Flags.decode(third.flag).set
assert BAM.Cigar.decode_word(0xA0) == {:ok, {"M", 10}}
```

`r1` is unflagged, starts at BAM position 0, ends at 4, and the CIGAR is `4M`. `r3` is on `chr2` and the reverse bit is set. `decode_word(0xA0)` is the operation `M` with length 10, which is the example used in the module doctest. The stream decoder filled `reference` from the header dictionary and `end_pos` from the CIGAR.

## Exercise

Build a CIGAR of `3M2I1D` with `BAM.Cigar.parse/1`. What do `reference_length/1` and `query_length/1` return, and which one has to match the sequence length?

## What can go wrong

A CIGAR operation in the low 4 bits that is not one of the nine codes is `:bad_cigar`. A sequence nybble above 15 cannot occur in a packed byte, but a length that disagrees with the CIGAR is `:cigar_sequence_mismatch`. The long-CIGAR `CG` tag is unsupported. `n_cigar_op` is 16 bits, and a record that needs more than 65,535 operations is rejected. Strict mode raises. Permissive mode yields `{:error, %BAM.Error{}}` when the record boundary is still known, which it is for a bad CIGAR inside a framed `block_size`.

## References

- [SAMv1 alignment section](https://samtools.github.io/hts-specs/SAMv1.pdf)
- `lib/bam/record.ex`, `lib/bam/flags.ex`, `lib/bam/cigar.ex`, `lib/bam/sequence.ex`
