# Stage 4 — SAM bridge and writer

`BAM.SAM` parses and formats header lines and alignment lines. Positions convert between the one-based SAM field and the zero-based BAM field. `QUAL` `*` becomes `0xFF` bytes. An integer tag is stored in the narrowest BAM integer code. A score outside 0..93 cannot be formatted as SAM.

`BAM.Writer` emits BGZF members, the EOF block, and, for a path destination, a BAI or CSI sidecar. The destination is replaced only after the terminator is written. A failure before that removes the partial file. Index records must be grouped by reference and sorted by position. Placed unmapped reads update the unmapped count and do not open a chunk. Reads with no reference increment `n_no_coor`.

`samtools quickcheck -v` exited 0 on a level-6 file this library wrote, and `samtools view` matched the alignment fields. CSI writing is implemented and covered by a region round trip. It is not listed as unsupported.

No commit was created for this stage.
