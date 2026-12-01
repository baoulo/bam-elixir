# Provenance

`tiny.bam` and `tiny.bam.bai` are synthetic. They contain three made-up
reads on two made-up reference names, `chr1` (1000 bp) and `chr2` (500 bp).
There is no patient, donor, or public-genome sequence in these files.

The library wrote them on 2026-11-30 with `BAM.write/4` at compression
level 6 and `index: :bai`. `samtools` 1.25 (`htslib` 1.25) then accepted
the BAM file: `samtools quickcheck -v` exited 0, and `samtools view`
printed the three alignment lines with the expected names, flags,
positions, CIGAR strings, sequences, and the `NM:i:0` tag.

The files are dedicated to the public domain under [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/).

`regressions/` holds minimized inputs that crashed the decoder. The
StreamData run on 2026-11-30 did not produce one. See `regressions/README.md`.
