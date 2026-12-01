---
title: The BAM Header and Reference Sequence Dictionary
abstract: The BAM header is a length-prefixed SAM header plus a binary list of reference names and lengths. The binary list is what record ref_id values point at. This article builds a header, encodes it, and reads it back with BAM.info/1.
stage: 5
status: draft
date: 2026-11-30
keywords: [BAM header, reference dictionary, SQ]
prerequisites: [Tutorials 1 and 2]
reading_time: 8 minutes
library: 0.1.0 (working tree, not a tagged commit)
reviewed: false
---

# The BAM Header and Reference Sequence Dictionary

Every BAM file starts with four bytes, `BAM` and the version byte 1, then a little-endian length and that many bytes of SAM header text. The text may be padded with NULs. `BAM.Header` keeps the raw bytes and also parses the lines. After the text comes `n_ref` and, for each reference, a NUL-terminated name and a length.

`@HD` carries the SAM version and the sort order. `@SQ` lines repeat the reference names. In strict mode, when both the text and the binary dictionary exist, they must agree in order. The binary dictionary is still the authority for `ref_id`. A missing `@SQ` list does not erase the binary names. Unknown line types, including `@CO`, stay in `:lines` so a writer can emit them again. `BAM.Header.new/2` builds this structure from maps of the form `%{name: name, length: length}`.

```mermaid
flowchart TB
  magic[BAM and version byte] --> text[l_text and SAM text]
  text --> nref[n_ref]
  nref --> dict[name and length pairs]
```

Source: `tutorials/assets/03-header.mmd`.

`BAM.info/1` calls the header decoder and returns a small map: version, sort order, references, read groups, programs, comments, and the origin. It does not decode alignments. The implementation reads BGZF members until the header lengths are satisfied, and no further. A test places the header in member one and a record in member two, then asserts that every `pread` offset is inside member one.

Lengths are checked against `BAM.Limits` before they are used. The default header cap is 64 MiB. The hostile-input test sets `max_header_bytes: 1024` and a claimed `l_text` of two billion. The result is `category: :resource_limit`, and the decoder does not try to allocate the claimed size.

```elixir
# check
{:ok, header} =
  BAM.Header.new([%{name: "chr1", length: 1000}], version: "1.6", sort_order: "coordinate")

{:ok, bytes} = BAM.Header.encode_bam(header)
plain = IO.iodata_to_binary(bytes)
assert <<"BAM", 1, _rest::binary>> = plain

{:ok, decoded, consumed} = BAM.Header.decode_bam(plain, BAM.Limits.default())
assert consumed == byte_size(plain)
assert hd(decoded.references).name == "chr1"
assert hd(decoded.references).length == 1000
assert decoded.version == "1.6"
```

The encoded preface began with the four-byte magic. Decoding consumed the whole buffer. The dictionary held `chr1` at length 1000, and the version string was `1.6`. `encode_bam/1` wrote the raw text it was given, including the `@HD` and `@SQ` lines `new/2` generated. `decode_bam/3` then parsed those lines and checked them against the binary dictionary.

`mix bam.inspect test/fixtures/tiny.bam` prints the same summary for the committed file: version 1.6, two references, and no read sequence. The task calls `BAM.info/1` only.

## Exercise

Add a comment with `BAM.Header.new/2` and the option `lines: [%{raw: "@CO\tkeep me"}]`. Encode, decode, and find the comment in `decoded.lines`.

## What can go wrong

A text length that does not fit in the buffer yet is `{:incomplete, :header}`. The reader fetches another member and tries again. A negative `l_text` is corrupt. In strict mode an `@SQ` name that disagrees with the binary dictionary is an error. Duplicate reference names are not rejected yet. That gap is listed in `docs/compatibility.md`.

## References

- [SAMv1 header section](https://samtools.github.io/hts-specs/SAMv1.pdf)
- `lib/bam/header.ex`, `lib/bam/limits.ex`, `lib/mix/tasks/bam.inspect.ex`
