# BAM for Elixir — Detailed Staged Implementation Prompt

**Project:** `bam` (proposed Hex package; verify availability before reserving)  
**Elixir module:** `BAM`  
**Subject:** Binary Alignment/Map  
**Prepared:** 2026-11-02  
**Status:** implementation instructions, not claims of implemented functionality.

> Paste this complete document into an implementation agent with access to the working repository. Keep it in `docs/IMPLEMENTATION_PROMPT.md` and check stage reports into `docs/stages/`.

## Goal and architectural decision

Create an Elixir BAM reader/writer with a disciplined streaming API, correct SAM semantics, independently tested BGZF handling and region queries. Leverage common HTS conventions with VCF/CRAM, but avoid hard coupling and avoid trying to reimplement all samtools functionality. Start with inspection, decompression and read-only streaming; add indexed access and writing only after validated decoding.

Create a library that can stand independently, with no mandatory dependence on the other proposed Elixir libraries (F3, FITS, ASDF, BAM, CRAM, VCF). Share patterns for `Source`, error structures and streaming, but extract a shared package only after demonstrated cross-project need. A genomics-specific common layer (BGZF, HTS indexes, alignment representations) may eventually be appropriate, provided its package boundary stays explicit and optional.

## Authoritative sources to read before coding

- SAM/BAM/BAI canonical specification: https://samtools.github.io/hts-specs/SAMv1.pdf
- Standard alignment tags: https://samtools.github.io/hts-specs/SAMtags.pdf
- CSI index reference: https://samtools.github.io/hts-specs/CSIv1.pdf
- HTSlib/samtools: https://www.htslib.org/
- GA4GH specification index: https://samtools.github.io/hts-specs/

Document which sections of the standards are mandatory and which are extensions or interoperability conventions. Keep a specification-to-tests traceability table at `docs/spec-coverage.md`; include authoritative source URLs, test case ID, implemented feature and status. Consult reference software for behavior, but the written specification controls when they disagree.


## Execution contract for the coding agent

You are a principal Elixir/OTP and binary-format engineer. **Implement the code**, do not merely sketch a design. Work in independently verifiable stages; at the end of each stage produce running code, ExUnit tests, documentation, a changelog entry, and a brief stage report. Do not skip a stage to produce superficially broad support. Prefer an idiomatic small API over a one-to-one translation of foreign bindings.

### Non-negotiable engineering rules

1. Read the official specification(s) at the links in this prompt. Record the exact standard versions, the date/revision of upstream tools, and any ambiguity in `docs/specification-notes.md`. Verify that documentation has not changed since this prompt was authored (November 2026).
2. Audit existing Hex packages, pure-Elixir libraries, Rust crates, and authoritative reference implementations before adding dependencies. Respect licenses; pin revisions for compatibility fixtures. Do not claim features implemented merely because dependencies provide them.
3. Support macOS Apple Silicon (arm64) and Linux x86_64 in CI; run real integration tests on each when runners exist. If not available, mark checks **not run**, never passed.
4. Keep the public namespace concise, idiomatic, and consistent: `{:ok, value} | {:error, %...Error{}}`, bang variants where useful, `Enumerable` streams with bounded memory, and explicit resource lifecycle where needed. Never create atoms from untrusted file contents.
5. Keep parsing safe for hostile/corrupt inputs: integer overflow, bounds checks, offset validation, maximum allocation, recursion and field-count limits, decompression bombs, fuzzing, timeout/cancellation and informative errors. Provide strict and permissive modes with documented behavior, not silent recovery.
6. Prefer pure Elixir for metadata, parsing, orchestration and file access. Use Rustler only for demonstrably hard or computationally intensive portions, behind a minimal NIF boundary. Dirty schedulers do not make indefinite computations safe: bound work and permit cancellation. Where useful, consider a supervised Port as an isolation alternative and document the decision.
7. Separate raw on-disk values from interpreted scientific values. Preserve fidelity and unknown-but-valid fields for round trips. Protect precision, missing-data semantics, coordinate conventions and large integers.
8. Do not materialize full large inputs in memory just to implement streaming. Instrument memory allocation and throughput; establish baselines rather than inventing benchmark claims.
9. Maintain a capability matrix: read, write, stream, validate, index, compression, versions, extensions; distinguish native, delegated, experimental and unsupported. Release notes must describe compatibility limitations.
10. Never present a proposed example as working until it passes CI. Keep all documentation snippets executable as doctests or extracted example programs where practical.

### Standard public API conventions

- `open/2`, `close/1`, `info/1`, `metadata/1`, `stream/2`, `read/2`, `write/3` where the format permits. Format-specific functions and structs should be clear rather than forced to imitate an unsuitable common interface.
- A user can open a local file; streams are lazy and close resources on early termination; error values give format, file/offset or line, machine-readable reason and safe human explanation.
- Provide `Source`/`Sink` abstractions for local files and in-memory binaries first; later seekable-range readers and object storage, without binding the core API to a cloud SDK.
- Provide a CLI inspector (`mix ...` or escript) that reports metadata without decoding the whole dataset. Include an example of producing compact extracted context suitable for Gnosis integration, but do not make Gnosis a dependency.

### Repository baseline and CI

Create `mix.exs`, formatter, Credo/optional Dialyzer, ExUnit, StreamData or equivalent property testing, docs/ExDoc, GitHub Actions for supported runtimes, fixture licensing and provenance manifest, reproducible benchmark harness, README, CHANGELOG, SECURITY.md, CONTRIBUTING.md, and `docs/compatibility.md`. Use semantic versions; do not publish to Hex without explicit approval. Ensure all stages are committed separately. Use a test generator for both well-formed and adversarial byte streams. Record any feature intentionally deferred.

### Definition of done for every stage

- Working code with meaningful tests and measured coverage of the stage's key parsers/behaviors.
- At least one success fixture and one corrupted/truncated fixture; where relevant compare against an authoritative external reader/writer.
- Memory/CPU profiling for any new large-data operation; evidence that lazy iteration is actually lazy.
- Updated compatibility matrix, `CHANGELOG.md`, examples, and tutorials affected by the stage.
- Stage report: completed, tests executed and their results, unresolved issues, next-stage prerequisites; do not overstate success.

## Publication and tutorial program — mandatory parallel workstream

The tutorials are **part of the deliverable**, not optional post-release marketing. Create `tutorials/` with numbered source Markdown files, `tutorials/README.md` (series landing page), `tutorials/assets/` (source-based diagrams), `tutorials/fixtures/`, `tutorials/publication-plan.md`, and a build/check task validating code fragments and links.

**Editorial requirements for every article:** explain the problem before code; introduce the actual on-disk format and its historical context; distinguish standard requirements from implementation choices; provide a reproducible running example with outputs and a small redistributable fixture; include a diagram or clearly described layout; add a common failure case, limitations, performance implications, links to official specifications and the related source modules, and an end-to-end runnable exercise. Write for technical practitioners unfamiliar with the field; define specialist terminology precisely without simplifying it into errors. Use original prose, attribution and figure licensing. Never publish unsupported performance figures or claim comprehensive compliance before conformance tests pass.

Tutorials should read like a coherent technical essay series rather than autogenerated API documentation. Include `tutorials/editorial-style.md` prescribing concise, precise, curious, mildly skeptical prose with concrete technical examples, clear trade-offs and minimal hype. Do not invent first-person anecdotes. Draft article outlines in Stage 0, create complete drafts as relevant features land, and finish a publication-ready editorial pass in the final stage. Add front matter (title, abstract, stage/status, date, keywords, prerequisites, estimated reading time, tested library commit/tag, reference links) to each article. Keep all article drafts unpublished until separately approved.

### Final deliverables

A complete repository with code, tests, provenance-tagged fixtures, benchmarks, documentation, a numbered publishable tutorial series, an independent compatibility report, release checklist, and honest limitations. End with a concise inventory of which capabilities truly work and which require further work.


## Format-specific work stages

### Stage 0 — SAM/BAM semantics and BGZF design

**Implementation objectives:** Pin SAMv1, SAMtags, BAI and CSI revisions. Define alignment structs, header/reference dictionary, CIGAR op model, AUX tags, flags and coordinate contract. Inventory common BGZF decompression and index code shared with VCF; compare native Erlang zlib and optional native Rust implementation. Prepare fixtures from samtools and small synthetic reads.

**Acceptance gate:** run stage-specific ExUnit tests, malformed-input cases, a golden fixture, and reference-implementation comparisons when applicable; update `docs/compatibility.md`, tutorials and release notes. No stage advances until failures and exclusions are documented.

### Stage 1 — BGZF streaming and BAM headers

**Implementation objectives:** Implement BGZF block parser, gzip extra BC subfield, compressed/uncompressed length bounds, CRC and ISIZE validation, EOF terminator handling, truncated-block errors, virtual offsets. Decode BAM magic/header text/reference sequences with strict checked lengths; preserve unknown header lines. Provide metadata inspector without reading all alignments.

**Acceptance gate:** run stage-specific ExUnit tests, malformed-input cases, a golden fixture, and reference-implementation comparisons when applicable; update `docs/compatibility.md`, tutorials and release notes. No stage advances until failures and exclusions are documented.

### Stage 2 — binary alignment records

**Implementation objectives:** Parse BAM records with variable-length read names, CIGAR operations, packed 4-bit sequences, qualities, MAPQ, flags, mates/template and AUX tags including integer, float, string and arrays. Translate BAM 0-based storage coordinates to documented public conventions; retain raw fields where needed. Provide `BAM.stream/2` with lazy, bounded decoding, filtering and record validation.

**Acceptance gate:** run stage-specific ExUnit tests, malformed-input cases, a golden fixture, and reference-implementation comparisons when applicable; update `docs/compatibility.md`, tutorials and release notes. No stage advances until failures and exclusions are documented.

### Stage 3 — indexed region queries

**Implementation objectives:** Implement BAI index parsing, bins/chunks/linear index, virtual-offset seek and overlap filtering; distinguish query coordinate semantics from BAM/SAM display coordinates. Support CSI for long references, verify standard limits and bin calculations. Compare requested-region results and edge boundaries with `samtools view`.

**Acceptance gate:** run stage-specific ExUnit tests, malformed-input cases, a golden fixture, and reference-implementation comparisons when applicable; update `docs/compatibility.md`, tutorials and release notes. No stage advances until failures and exclusions are documented.

### Stage 4 — writer, SAM bridge and ecosystem

**Implementation objectives:** Implement SAM text representations and BAM serialization, BGZF compressor with block-size checks, deterministic writer close and EOF. Keep SAM parser/writer separately testable; use known flags, CIGAR and tag semantics. Differential verify outputs with samtools quickcheck/view, index creation when supported, and round-trip record semantics.

**Acceptance gate:** run stage-specific ExUnit tests, malformed-input cases, a golden fixture, and reference-implementation comparisons when applicable; update `docs/compatibility.md`, tutorials and release notes. No stage advances until failures and exclusions are documented.

### Stage 5 — throughput, fault tolerance and publication

**Implementation objectives:** Benchmark streaming throughput, allocations, parallel BGZF decompression (where proven beneficial), record projection, region seek and writing. Fuzz malformed block sizes, AUX arrays, sequence/quality mismatches and invalid CIGAR. Publish technical tutorials and a compatibility matrix, with a clear list of unsupported tags/auxiliary index features.

**Acceptance gate:** run stage-specific ExUnit tests, malformed-input cases, a golden fixture, and reference-implementation comparisons when applicable; update `docs/compatibility.md`, tutorials and release notes. No stage advances until failures and exclusions are documented.

## Format-specific technical hazards and test priorities

- A BAM file is usually BGZF-compressed; do not mistake it for arbitrary gzip, and do not assume BGZF virtual offsets are byte offsets.
- SAM/BAM coordinate conventions differ between on-disk and display; document and test boundaries.
- Read name, sequence, CIGAR, quality and AUX lengths must be validated against record boundaries.
- Long-reference indexing calls for CSI, not an overextended BAI implementation.
- Handle synthetic/public genome data in tutorials; avoid disclosing real patient datasets.

In addition to fixed fixtures, perform mutation fuzzing around length fields, offsets, endianness, compression structures, nesting, record boundaries, checksums, missing data and unknown extensions. Capture and minimize any discovered crashing input in the permanent regression corpus. For interoperability tests, document exact reference tool version and CLI arguments; capture expected results in portable text/JSON files rather than requiring remote services.

## Proposed API, subject to validation during Stage 0

```elixir
{:ok, handle} = BAM.open("example.bam")
{:ok, info} = BAM.info(handle)
# Type-specific operations (images, records, arrays, variants, or alignments)
# are defined during Stage 0 and tested at each subsequent stage.
:ok = BAM.close(handle)
```

Only include this skeleton in documentation as **proposed API** until implemented. Extend with format-specific, typed structs, function contracts, and tested examples. Where a format is primarily line-oriented, prefer `stream/2`; where it is structured into HDUs/blocks/containers, expose inspectable units and lazy value access.

## Tutorial series: publishable Markdown deliverables

Write complete drafts of these **nine original tutorials** in `tutorials/01-*.md` through `tutorials/09-*.md`:

1. **SAM, BAM, and Why Sequencing Needs Alignment Files.** Include a conceptual figure, verified runnable Elixir sample, one validation exercise, and links to the source code and official specifications.
2. **Inside BGZF: Seekable Compression on the BEAM.** Include a conceptual figure, verified runnable Elixir sample, one validation exercise, and links to the source code and official specifications.
3. **The BAM Header and Reference Sequence Dictionary.** Include a conceptual figure, verified runnable Elixir sample, one validation exercise, and links to the source code and official specifications.
4. **Decoding a BAM Alignment: Flags, CIGAR, and Packed Bases.** Include a conceptual figure, verified runnable Elixir sample, one validation exercise, and links to the source code and official specifications.
5. **Streaming Millions of Alignments in Elixir.** Include a conceptual figure, verified runnable Elixir sample, one validation exercise, and links to the source code and official specifications.
6. **Understanding BAM Tags and Quality Scores.** Include a conceptual figure, verified runnable Elixir sample, one validation exercise, and links to the source code and official specifications.
7. **BAI and CSI: Fetching Only Reads in a Region.** Include a conceptual figure, verified runnable Elixir sample, one validation exercise, and links to the source code and official specifications.
8. **Writing BAM and Checking with samtools.** Include a conceptual figure, verified runnable Elixir sample, one validation exercise, and links to the source code and official specifications.
9. **BAM, CRAM and the Cost of Genomic Storage.** Include a conceptual figure, verified runnable Elixir sample, one validation exercise, and links to the source code and official specifications.

Each tutorial must contain a genuine runnable session (mix project, fixture generation or a vetted distributable sample), observed output, an explanation of what the parser actually did, cross-references to module/function names, and a short 'what can go wrong' section. Where tutorial code is impossible before a later implementation stage, commit the outline with a clearly marked placeholder and replace it before final release. Avoid unlicensed scientific images or patient data.

At the end generate `tutorials/series-introduction.md`, an index with article dependencies, a publication calendar as a suggested sequence (not a scheduled action), SEO-neutral short descriptions, citation list, and a checklist for technical review by someone familiar with the format. Do not publish automatically or represent drafts as externally reviewed.

## Required acceptance checklist before an initial release candidate

- [ ] Versioned standards and reference tools inventoried with links and license notes.
- [ ] Feature/format-version matrix accurate, tested and publicly visible.
- [ ] Parsing of corrupted, truncated, adversarial and large files fails safely.
- [ ] Strict I/O, bounded memory, early stream termination, resource cleanup, and explicit source/offset errors tested.
- [ ] Native/Port dependency strategy documented; CI tests arm64 macOS and Linux x86_64 where available.
- [ ] Round trips and differential comparisons against reference implementations executed and reported.
- [ ] Benchmarks reproducible with fixture size, hardware and tool versions stated.
- [ ] Hex/ExDoc README, guides, CHANGELOG, license, security and contributor documentation ready.
- [ ] Nine tutorial drafts complete, code snippets checked, internal links valid and permissions/provenance documented.
- [ ] Unsupported features and issues prominently listed; no unsupported conformance claims.

## Final coding-agent response format

Report (1) concrete files changed and commits by stage, (2) test commands/results, (3) compatibility coverage and remaining gaps, (4) measured performance and memory data, (5) tutorial draft inventory and tested snippets, (6) release blockers and next sensible stage. If the code or checks were not actually run, say so. Avoid claiming production readiness solely because the suite passes.
