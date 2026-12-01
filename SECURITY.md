# Security

BAM and BGZF files are untrusted input. Length fields in a header, a record, an auxiliary array, or an index can ask a parser to allocate far more memory than the file contains. This library checks those lengths against `BAM.Limits` before using them as slice or allocation sizes. The defaults are large enough for ordinary alignment files and small enough to reject the obvious hostile values. Callers who accept files from outside their own pipeline should pass a tighter `:limits` map.

`BAM.Error` messages name the format, the path, and an offset. They do not include file bytes. Tag names and reference names stay binaries. The decoder does not turn file text into atoms.

The library reads local files and in-memory binaries. It does not fetch objects, open network sockets, or shell out to `samtools`. A crash in the decoder is a bug. The fuzz properties write a minimized file under `test/fixtures/regressions/` when an exception other than `%BAM.Error{}` escapes. The run on 2026-11-30 did not produce one.

Do not commit patient, donor, or other identifiable sequence data. The fixtures in this repository are synthetic. See `test/fixtures/PROVENANCE.md`.

Report a vulnerability privately to the maintainers of the repository that distributes your copy. This tree has no published security contact because it has not been released.
