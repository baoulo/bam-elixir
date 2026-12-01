# Publication plan

The nine articles are drafts. They stay in this repository until someone reviews them. Nothing here is a schedule, a CMS entry, or a promise to post.

Suggested order, which is also the dependency order:

1. SAM, BAM, and why sequencing needs alignment files.
2. BGZF and virtual offsets.
3. The header and the reference dictionary.
4. Flags, CIGAR, and packed bases.
5. Streaming.
6. Tags and qualities. Can be read after article 4.
7. BAI and CSI. Needs articles 2 and 5.
8. Writing a BAM and checking it with samtools.
9. BAM, CRAM, and storage cost. Needs articles 2 and 8.

Short descriptions, for a table of contents rather than a search page:

1. What an alignment file holds, shown on a three-read synthetic BAM.
2. How BGZF members and virtual offsets make a gzip stream seekable.
3. How the SAM text and the binary reference dictionary share one header.
4. How one alignment record lays out flags, CIGAR, bases, and qualities.
5. How `BAM.stream/2` pulls one block at a time and closes the file.
6. How optional tags and Phred bytes are stored, and where SAM cannot print a score.
7. How BAI and CSI turn a region string into a seek, and where BAI stops.
8. How `BAM.write/4` emits a file samtools can quickcheck.
9. Why BAM spends bytes on seeking, and why CRAM is a different project.

Each article's checked fence is the runnable session. `mix bam.tutorials` evaluates it. Observed results in the prose match those assertions as of 2026-11-30.

Do not publish automatically. A review notes whether the specification citations still match the pinned PDF, whether the fixture is still the one in `test/fixtures/`, and whether any sentence claims a behaviour the tests do not cover.
