# Regressions

Minimized BAM or BGZF inputs that caused a crash other than `%BAM.Error{}`
belong in this directory.

The StreamData properties in `test/bam/fuzz_test.exs` were run on
2026-11-30 (20 generated round trips and 25 one-byte mutations). They
finished without writing a file here.
