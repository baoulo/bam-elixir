# Stage 5 — fuzz, benchmarks, tutorials

`test/bam/fuzz_test.exs` runs two StreamData properties. Twenty generated alignments round-trip through `BAM.write/4` and `BAM.stream/2`. Twenty-five one-byte mutations of a valid BAM either decode or fail with `%BAM.Error{}`. An exception of any other class would be written under `test/fixtures/regressions/`. The run on 2026-11-30 wrote nothing there.

`mix bam.bench --records 500` produced the numbers in `docs/benchmarks.md`. The page quotes that run only: fixture size 2393 bytes, Elixir 1.18.4, OTP 28, `aarch64-apple-darwin25.2.0`, samtools 1.25, stream average 0.78 ms, region average 1.09 ms.

The nine tutorial drafts are in `tutorials/01` through `tutorials/09`. Each has front matter, a mermaid figure, a `# check` snippet, an exercise, and a "what can go wrong" section. `mix bam.tutorials` evaluates the snippets. `tutorials/series-introduction.md` lists dependencies, a suggested order, citations, and a review checklist. The drafts are unpublished.

`docs/compatibility.md` is the final inventory. `docs/release-checklist.md` still has open items, including a tag, Dialyzer, and a human review of the tutorials.

No commit was created for this stage.
