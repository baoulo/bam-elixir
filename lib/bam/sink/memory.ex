defmodule BAM.Sink.Memory do
  @moduledoc """
  In-memory sink. Chunks are kept in reverse order and concatenated on
  `to_binary/1`.
  """

  @behaviour BAM.Sink

  defstruct iodata: [], closed: false

  @type t :: %__MODULE__{iodata: iodata(), closed: boolean()}

  @spec new() :: t()
  def new, do: %__MODULE__{}

  @impl BAM.Sink
  def write(%__MODULE__{closed: true}, _data), do: {:error, BAM.Error.closed(:write)}

  def write(%__MODULE__{} = state, data) do
    {:ok, %{state | iodata: [data | state.iodata]}}
  end

  @impl BAM.Sink
  def close(%__MODULE__{} = state), do: {:ok, %{state | closed: true}}

  @doc """
  Concatenates every chunk written so far.
  """
  @spec to_binary(t()) :: binary()
  def to_binary(%__MODULE__{iodata: iodata}) do
    IO.iodata_to_binary(Enum.reverse(iodata))
  end
end
