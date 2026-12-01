# Release checklist

Version 0.1.0 is a working tree. It is not a release.

- [x] ExUnit suite, including the synthetic fixture, the samtools differential, and the StreamData properties, run on 2026-11-30
- [x] `mix bam.bench --records 500` recorded in `docs/benchmarks.md` with the machine and the OTP that produced the numbers
- [x] `docs/compatibility.md` lists what ran and what is unimplemented
- [x] Tutorial drafts exist and `mix bam.tutorials` evaluates their `# check` fences
- [x] Fixtures are synthetic and described in `test/fixtures/PROVENANCE.md`
- [ ] Version tagged and CHANGELOG dated for that tag
- [ ] Dialyzer run and its result recorded (not run for this tree)
- [ ] A person who knows SAMv1 reviews the tutorial drafts (`reviewed: false` on every article)
- [ ] No patient data in the tree
- [ ] CI green on `ubuntu-latest` for Elixir 1.18/OTP 27, 1.19/OTP 28, and 1.20/OTP 29

Do not publish from this checklist alone.
