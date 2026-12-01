# Stage 1 — BGZF and headers

`BAM.BGZF` parses a gzip member, finds the `BC` subfield, checks `BSIZE`, CRC32, and ISIZE, and recognises the 28-byte EOF block. `read_member/4` sizes the read from `BSIZE` so the following member stays unread. Virtual offsets are `coffset <<< 16 | uoffset`.

`BAM.Header` decodes `BAM` plus the version byte, the text, and the reference dictionary. Unknown `@CO` lines and unknown header tags are kept. A negative or oversized `l_text` is an error. `BAM.info/1` stops after the header. A counting source in `test/bam/round_trip_test.exs` asserts that every pread offset stays inside the first member when the alignments live in the next one.

`mix bam.inspect` prints that summary. `test/bam/fixture_test.exs` checks that the printed text contains the reference names and does not contain a read sequence.

Fixtures: `test/fixtures/tiny.bam` is a valid three-read file. Truncated members are rejected in `test/bam/bgzf_test.exs`. Provenance is in `test/fixtures/PROVENANCE.md`.

No commit was created for this stage.
