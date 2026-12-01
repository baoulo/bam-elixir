defmodule BAM.Sink do
  @moduledoc """
  Byte sink for the BAM writer.

  `write/2` appends iodata. `close/1` releases the sink. `BAM.Sink.File`
  writes a local file. `BAM.Sink.Memory` keeps the bytes so a test can
  inspect them without touching the filesystem.
  """

  @typedoc "Opaque handle owned by one sink implementation."
  @type state :: term()

  @callback write(state(), iodata()) :: {:ok, state()} | {:error, BAM.Error.t()}
  @callback close(state()) :: {:ok, state()} | {:error, BAM.Error.t()}
end
