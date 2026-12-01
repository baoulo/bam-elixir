defmodule BAM.Source.Memory do
  @moduledoc """
  In-memory byte source.

  The binary is the whole input. `pread/3` slices it. Closing drops the
  reference held by this struct so the caller can release a large binary
  before the process ends.
  """

  @behaviour BAM.Source

  defstruct [:data, :size, closed: false]

  @type t :: %__MODULE__{data: binary(), size: non_neg_integer(), closed: boolean()}

  @doc """
  Wraps `binary`.
  """
  @spec open(binary()) :: {:ok, t()}
  def open(binary) when is_binary(binary) do
    {:ok, %__MODULE__{data: binary, size: byte_size(binary)}}
  end

  @impl BAM.Source
  def size(%__MODULE__{closed: true}), do: {:error, BAM.Error.closed(:size)}
  def size(%__MODULE__{size: size}), do: {:ok, size}

  @impl BAM.Source
  def pread(%__MODULE__{closed: true}, _offset, _length), do: {:error, BAM.Error.closed(:pread)}

  def pread(%__MODULE__{data: data, size: size}, offset, length)
      when is_integer(offset) and offset >= 0 and is_integer(length) and length >= 0 do
    cond do
      offset >= size ->
        {:ok, <<>>}

      offset + length >= size ->
        {:ok, binary_part(data, offset, size - offset)}

      true ->
        {:ok, binary_part(data, offset, length)}
    end
  end

  def pread(%__MODULE__{}, _offset, _length) do
    {:error,
     BAM.Error.invalid_argument(:offset, "offset and length must be non-negative integers", %{})}
  end

  @impl BAM.Source
  def close(%__MODULE__{} = state), do: {:ok, %{state | data: <<>>, closed: true}}
end
