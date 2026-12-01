defmodule BAM.Source.File do
  @moduledoc """
  File source.

  The descriptor lives in a process linked to the caller. `close/1` is
  idempotent across copies of the source struct, which is what lets a
  stream and `BAM.close/1` both release the same file. If that process
  exits first, it closes the descriptor.
  """

  @behaviour BAM.Source

  use GenServer

  defstruct [:owner, :path, :size]

  @type t :: %__MODULE__{owner: pid() | nil, path: Path.t(), size: non_neg_integer()}

  @doc """
  Opens `path` for reading.
  """
  @spec open(Path.t()) :: {:ok, t()} | {:error, BAM.Error.t()}
  def open(path) when is_binary(path) do
    case GenServer.start(__MODULE__, path) do
      {:ok, owner} ->
        Process.link(owner)

        case GenServer.call(owner, :info) do
          {:ok, size} ->
            {:ok, %__MODULE__{owner: owner, path: path, size: size}}

          {:error, error} ->
            _ = GenServer.stop(owner)
            {:error, error}
        end

      {:error, :enoent} ->
        {:error, BAM.Error.not_found(path)}

      {:error, reason} ->
        {:error, io_error(reason, path)}
    end
  end

  @impl BAM.Source
  def size(%__MODULE__{size: size}), do: {:ok, size}

  @impl BAM.Source
  def pread(%__MODULE__{owner: nil}, _offset, _length), do: {:error, BAM.Error.closed(:pread)}

  def pread(%__MODULE__{owner: pid, path: path}, offset, length)
      when is_integer(offset) and offset >= 0 and is_integer(length) and length >= 0 do
    if Process.alive?(pid) do
      try do
        GenServer.call(pid, {:pread, offset, length, path})
      catch
        :exit, _reason -> {:error, BAM.Error.closed(:pread)}
      end
    else
      {:error, BAM.Error.closed(:pread)}
    end
  end

  def pread(%__MODULE__{}, _offset, _length) do
    {:error,
     BAM.Error.invalid_argument(:offset, "offset and length must be non-negative integers", %{})}
  end

  @impl BAM.Source
  def close(%__MODULE__{owner: nil} = state), do: {:ok, state}

  def close(%__MODULE__{owner: pid} = state) do
    if is_pid(pid) and Process.alive?(pid) do
      try do
        GenServer.call(pid, :close)
      catch
        :exit, _reason -> :ok
      end
    end

    {:ok, %{state | owner: nil}}
  end

  @impl GenServer
  def init(path) when is_binary(path) do
    case :file.open(path, [:binary, :read, :raw]) do
      {:ok, fd} ->
        case :file.position(fd, {:eof, 0}) do
          {:ok, size} ->
            {:ok, %{fd: fd, path: path, size: size, closed: false}}

          {:error, reason} ->
            :file.close(fd)
            {:stop, reason}
        end

      {:error, reason} ->
        {:stop, reason}
    end
  end

  def init(state) when is_map(state), do: {:ok, state}

  @impl GenServer
  def handle_call(:info, _from, %{size: size} = state) do
    {:reply, {:ok, size}, state}
  end

  def handle_call({:pread, _offset, _length, _path}, _from, %{closed: true} = state) do
    {:reply, {:error, BAM.Error.closed(:pread)}, state}
  end

  def handle_call({:pread, offset, length, path}, _from, %{fd: fd} = state) do
    reply =
      case :file.pread(fd, offset, length) do
        {:ok, bin} when is_binary(bin) -> {:ok, bin}
        :eof -> {:ok, <<>>}
        {:error, reason} -> {:error, io_error(reason, path)}
      end

    {:reply, reply, state}
  end

  def handle_call(:close, _from, %{closed: true} = state) do
    {:stop, :normal, :ok, state}
  end

  def handle_call(:close, _from, %{fd: fd} = state) do
    :file.close(fd)
    {:stop, :normal, :ok, %{state | fd: nil, closed: true}}
  end

  @impl GenServer
  def terminate(_reason, %{closed: true}), do: :ok

  def terminate(_reason, %{fd: fd}) when fd != nil do
    :file.close(fd)
    :ok
  end

  def terminate(_reason, _state), do: :ok

  defp io_error(reason, path) do
    BAM.Error.new(:io, reason, "file error #{inspect(reason)} on #{path}", %{
      path: path,
      format: :bam
    })
  end
end
