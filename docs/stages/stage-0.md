# Stage 0 — model and notes

The Mix application is `:bam`, the public module is `BAM`, and the license is MIT. Elixir is `~> 1.18`. Runtime dependencies are none. Dev and test dependencies are `ex_doc`, `stream_data`, `credo`, `dialyxir`, `benchee`, and `mox`.

The stage pins SAMv1 format 1.6, SAMtags, CSIv1, and the samtools version that was actually installed. Those notes are in `docs/specification-notes.md`. The same file records the decision to use OTP `:zlib` for BGZF.

`BAM.Flags`, `BAM.Cigar`, `BAM.Sequence`, `BAM.Quality`, `BAM.Tag`, `BAM.Alignment`, and `BAM.Index.Bin` define the coordinate, flag, CIGAR, and tag contracts. ExUnit doctests cover the specification tables those modules claim. No file decoder was required for those tables.

`docs/spec-coverage.md` started as the coverage inventory and was filled as later stages landed. `docs/compatibility.md` is the honest list. Tutorial outlines became full drafts in Stage 5. `tutorials/editorial-style.md`, `tutorials/publication-plan.md`, and `tutorials/README.md` are in the tree. GitHub Actions runs `mix test --cover`, `mix format --check-formatted`, and `mix credo --strict` on `ubuntu-latest` and `macos-latest`. Coverage below 90% fails the test step.

This stage was not given its own git commit. The plan says to commit only when asked.
