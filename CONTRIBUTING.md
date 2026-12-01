# Contributing

The library is Elixir `~> 1.18` and has no runtime dependencies. BGZF uses the `:zlib` module that ships with OTP. Do not add Rustler, HTSlib, or a dependency on another genomics package for this tree.

Before opening a change:

- `mix test --cover`
- `mix format`
- `mix credo --strict`
- `mix bam.tutorials` when a tutorial fence changed

`samtools` is an optional oracle. A machine without it should record the differential checks as not run in `docs/compatibility.md`. A green unit suite does not turn a skipped oracle into a pass.

Keep tag names and reference names as binaries. Keep raw CIGAR words, sequence nybbles, quality bytes, and float-tag bytes so a round trip can preserve them. Coordinates in the alignment struct stay zero-based, matching the BAM file. SAM text stays one-based.

BAI is only for references whose length is at most `2^29`. Longer references use CSI. Do not stretch the BAI bin field.

This repository does not publish from CI.

Tutorial drafts in `tutorials/` stay unpublished until a person reviews them. Do not describe a draft as externally reviewed.
