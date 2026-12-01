---
title: Streaming Millions of Alignments in Elixir
abstract: BAM.stream/2 is an Enumerable that pulls one BGZF member at a time and closes the file when the caller stops. This article counts the synthetic file, takes one record, and shows that the stream does not read ahead before the first pull.
stage: 5
status: draft
date: 2026-11-30
keywords: [Stream, Enumerable, BAM, lazy IO]
prerequisites: [Tutorial 4]
reading_time: 8 minutes
library: 0.1.0 (working tree, not a tagged commit)
reviewed: false
---

# Streaming Millions of Alignments in Elixir

A whole-genome BAM does not fit comfortably as one list of structs. `BAM.stream/2` returns an `Enumerable`. Constructing it does not call `pread`. The first pull reads the header and then one record. `Stream.resource/3` runs the stop function when the caller halts, including `Enum.take/2`. The stop function closes the source. Closing is idempotent: the file descriptor lives in a process, and a second close is a no-op.

That design is what makes a pipeline of `Stream.map` and `Stream.filter` honest. The file is released when the pipeline stops, including when it stops early because a downstream stage found what it wanted. The test uses a source that records reads and `close/1`. After `Enum.take(stream, 1)` the source is closed, and the offsets that were read stay inside the members needed for the header and the first record.

```mermaid
flowchart LR
  open[BAM.open] --> stream[BAM.stream]
  stream --> pull[First pull]
  pull --> header[Header]
  header --> record[One record]
  record --> halt[Halt closes the source]
```

Source: `tutorials/assets/05-stream.mmd`.

Options on the stream do the filtering inside the reader. `:reference` keeps one reference name or `ref_id`. `:flag_require` keeps records that have every listed bit. `:flag_exclude` drops records that have any listed bit. `:mode` overrides the handle. `:max_records` stops after a count. A strict stream yields `%BAM.Alignment{}`. A permissive stream yields `{:ok, alignment}` or `{:error, %BAM.Error{}}`.

Header errors are fatal in both modes. A short `block_size` in the middle of a file raises in strict mode and becomes an error element in permissive mode, because the boundary is known and the next record can still be found. An unknown auxiliary type that makes the remainder unparseable stops the stream. The reader does not scan forward looking for the next plausible record.

The bench in `docs/benchmarks.md` opened a 500-record synthetic file and counted it. On that machine the average iteration was 0.78 ms. That number includes the open. It is not a license to quote a throughput for a 100 GB file.

```elixir
# check
{:ok, handle} = BAM.open("test/fixtures/tiny.bam")
assert BAM.stream(handle, reference: "chr1") |> Enum.map(& &1.qname) == ["r1", "r2"]

{:ok, handle} = BAM.open("test/fixtures/tiny.bam")
assert BAM.stream(handle) |> Enum.count() == 3
assert {:error, %{category: :closed}} = BAM.info(handle)
```

The first assertion filters to `chr1` and keeps `r1` and `r2`. The second counts every record in the file, which is 3. `Enum.count/1` exhausts the stream, the stream closes the handle, and `info/1` on that same handle returns `:closed`. `info/1` before a stream is valid. A stream after that takes ownership.

## Exercise

Stream the fixture with `flag_exclude: 16` and list the query names. Which read disappears, and which flag bit is 16?

## What can go wrong

Using the handle after the stream has run returns `:closed`. Calling `info/1` first is fine, because `info/1` does not take ownership. Two streams on one handle are not supported. The first one to pull closes the descriptor. A permissive stream still raises, or rather yields a fatal error and stops, when it cannot find the next record boundary. Do not wrap `Enum.to_list` around a multi-gigabyte file unless you intend to hold every struct.

## References

- `lib/bam/reader.ex`, `lib/bam/source/file.ex`
- `docs/benchmarks.md`
- `test/bam/round_trip_test.exs`
