defmodule BAM.Source do
  @moduledoc """
  Random-access byte source.

  `pread/3` reads at most `length` bytes starting at `offset`. A read that
  starts at or past the end returns `{:ok, ""}`. A read that extends past
  the end returns the bytes that remain. Implementations return a tagged
  error instead of raising.

  `BAM.Source.File` and `BAM.Source.Memory` are the built-in sources. A
  custom source implements the same three callbacks. Offsets are absolute,
  so a caller can seek to a BGZF virtual offset without consuming the bytes
  in between.
  """

  @typedoc "Opaque handle owned by one source implementation."
  @type state :: term()

  @doc """
  Byte length of the source.
  """
  @callback size(state()) :: {:ok, non_neg_integer()} | {:error, BAM.Error.t()}

  @doc """
  Reads at most `length` bytes starting at `offset`.
  """
  @callback pread(state(), non_neg_integer(), non_neg_integer()) ::
              {:ok, binary()} | {:error, BAM.Error.t()}

  @doc """
  Releases the source. Closing a closed source returns `{:ok, state}`.
  """
  @callback close(state()) :: {:ok, state()} | {:error, BAM.Error.t()}

  @doc """
  Reads exactly `length` bytes, or a truncated error.
  """
  @spec pread_exact(module(), state(), non_neg_integer(), non_neg_integer(), map()) ::
          {:ok, binary()} | {:error, BAM.Error.t()}
  def pread_exact(module, state, offset, length, context)
      when is_atom(module) and is_integer(offset) and offset >= 0 and is_integer(length) and
             length >= 0 and is_map(context) do
    case module.pread(state, offset, length) do
      {:ok, bin} when byte_size(bin) == length ->
        {:ok, bin}

      {:ok, bin} ->
        {:error,
         BAM.Error.new(
           :truncated,
           :truncated,
           "read #{byte_size(bin)} of #{length} bytes at offset #{offset}",
           Map.merge(context, %{offset: offset, expected: length, actual: byte_size(bin)})
         )}

      {:error, %BAM.Error{}} = error ->
        error
    end
  end
end
