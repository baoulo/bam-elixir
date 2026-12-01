# Stage 2 — records and stream

`BAM.Record` decodes `block_size`, the 32-byte core, the read name, CIGAR words, the packed sequence, qualities, and auxiliary tags, and it checks each slice against the record boundary. A CIGAR whose query length disagrees with `l_seq` is an error. Encode recomputes the BAI bin and rejects an exclusive end past `2^29`.

`BAM.stream/2` is an `Enumerable` that pulls one BGZF member at a time. Creating the stream does not read. `Enum.take/2` closes the source, which the tracking source records. `:reference`, `:flag_require`, and `:flag_exclude` filter records. Strict mode raises. Permissive mode yields an error element when the boundary is known.

A record split across two members is reassembled. A missing EOF block is `:missing_eof`. The golden comparison with `samtools view` is in `test/bam/samtools_test.exs` and ran against samtools 1.25.

No commit was created for this stage.
