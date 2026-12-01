defmodule BAM.Sink.File do
  @moduledoc """
  File sink. The caller chooses the path. This module overwrites an existing
  file at that path.
  """

  @behaviour BAM.Sink

  defstruct [:fd, :path, closed: false]

  @type t :: %__MODULE__{fd: :file.fd() | nil, path: Path.t(), closed: boolean()}

  @spec open(Path.t()) :: {:ok, t()} | {:error, BAM.Error.t()}
  def open(path) when is_binary(path) do
    case :file.open(path, [:binary, :write, :raw]) do
      {:ok, fd} -> {:ok, %__MODULE__{fd: fd, path: path}}
      {:error, reason} -> {:error, io_error(reason, path)}
    end
  end

  @impl BAM.Sink
  def write(%__MODULE__{closed: true}, _data), do: {:error, BAM.Error.closed(:write)}

  def write(%__MODULE__{fd: fd, path: path} = state, data) do
    case :file.write(fd, data) do
      :ok -> {:ok, state}
      {:error, reason} -> {:error, io_error(reason, path)}
    end
  end

  @impl BAM.Sink
  def close(%__MODULE__{closed: true} = state), do: {:ok, state}

  def close(%__MODULE__{fd: fd} = state) do
    :file.close(fd)
    {:ok, %{state | fd: nil, closed: true}}
  end

  defp io_error(reason, path) do
    BAM.Error.new(:io, reason, "file error #{inspect(reason)} on #{path}", %{
      path: path,
      format: :bam
    })
  end
end
