# Stage 3 — region queries

`BAM.Index.BAI` and `BAM.Index.CSI` parse and encode their on-disk forms. CSI may be raw or BGZF. The pseudo-bin that stores mapped and unmapped counts is metadata, not a seek range. Linear-index slots of `2^64 - 1` become `nil`.

`BAM.Index.Bin` holds `reg2bin` and `reg2bins`, tested at the level edges in the doctests, including a span that reaches `2^29` and a CIGAR that consumes no reference bases.

`BAM.read/3` seeks with `pread/3` to the virtual offset of each overlapping chunk and then drops records that miss the half-open interval. `test/bam/samtools_test.exs` compares query names with `samtools view` at both sides of a read's exclusive end. A malformed index is an error. A reference of length `2^29 + 1` with only a BAI returns `:needs_csi`.

No commit was created for this stage.
