defmodule BAM do
  @moduledoc """
  Reader and writer for BAM alignment files.

  A BAM file is BGZF-compressed SAM. `open/2` accepts a local path or
  `{:memory, binary}`. `info/1` reports the header and the reference
  dictionary and does not decode alignments. `stream/2` yields alignments
  one record at a time. The stream closes the handle when enumeration
  stops, including when the caller stops early.

  `pos` on each alignment is the BAM coordinate: zero-based, or `-1` when
  the segment has no position. `BAM.read/3` regions use the same zero-based
  half-open interval. `BAM.SAM.region/1` converts a one-based inclusive
  samtools region such as `chr1:1-100`.

  `mode: :strict` is the default. A strict stream raises `%BAM.Error{}` at
  the first record it cannot decode. `mode: :permissive` yields
  `{:ok, alignment}` and `{:error, %BAM.Error{}}` and keeps going when the
  record boundary is still known. Length fields that would allocate past
  `BAM.Limits` return `category: :resource_limit` in either mode.

  `write/4` emits BGZF, including the empty terminator. Pass `index: :bai`
  or `index: :csi` to write a sidecar next to a path. BAI refuses a
  reference longer than 512 Mbp. CSI is the index for those references.
  """

  alias BAM.Error
  alias BAM.Handle
  alias BAM.Header
  alias BAM.Index
  alias BAM.Limits
  alias BAM.Reader
  alias BAM.SAM
  alias BAM.Source.File, as: FileSource
  alias BAM.Source.Memory
  alias BAM.Writer

  @type handle :: Handle.t()

  @doc """
  Opens a local BAM file or an in-memory binary.

  Options:

    * `:mode` — `:strict` or `:permissive`. Defaults to `:strict`.
    * `:limits` — a `BAM.Limits` struct or a keyword of overrides.
    * `:source` — `{module, state}` for a custom `BAM.Source`. `path` is
      then only the name recorded on errors.

  ## Examples

      iex> {:ok, handle} = BAM.open({:memory, <<>>})
      iex> {:error, error} = BAM.info(handle)
      iex> :ok = BAM.close(handle)
      iex> error.category
      :truncated
  """
  @spec open(Path.t() | {:memory, binary()}, keyword()) :: {:ok, handle()} | {:error, Error.t()}
  def open(input, opts \\ [])

  def open({:memory, binary}, opts) when is_binary(binary) do
    with {:ok, state} <- Memory.open(binary) do
      build(Memory, state, :memory, opts)
    end
  end

  def open(path, opts) when is_binary(path) do
    case Keyword.get(opts, :source) do
      nil ->
        with {:ok, state} <- FileSource.open(path) do
          build(FileSource, state, path, opts)
        end

      {module, state} when is_atom(module) ->
        build(module, state, path, opts)

      other ->
        {:error,
         Error.invalid_argument(:source, "source must be {module, state}", %{got: inspect(other)})}
    end
  end

  def open(other, _opts) do
    {:error,
     Error.invalid_argument(:path, "path must be a string or {:memory, binary}", %{
       got: inspect(other)
     })}
  end

  @doc """
  Opens a BAM input or raises `%BAM.Error{}`.
  """
  @spec open!(Path.t() | {:memory, binary()}, keyword()) :: handle()
  def open!(input, opts \\ []) do
    bang(open(input, opts))
  end

  @doc """
  Releases the file or memory held by `handle`. Closing a closed handle
  returns `:ok`.
  """
  @spec close(handle()) :: :ok | {:error, Error.t()}
  def close(%Handle{gate: gate, source: module, state: state}) do
    already = Agent.get(gate, & &1)
    Agent.update(gate, fn _ -> true end)

    if already do
      :ok
    else
      case module.close(state) do
        {:ok, _} -> :ok
        {:error, _} = error -> error
      end
    end
  end

  @doc """
  Closes `handle` or raises.
  """
  @spec close!(handle()) :: :ok
  def close!(handle), do: bang(close(handle))

  @doc """
  Header summary. Alignments are not decoded.

  The map includes `:version`, `:sort_order`, `:references`, `:read_groups`,
  `:programs`, and `:comments`.
  """
  @spec info(handle()) :: {:ok, map()} | {:error, Error.t()}
  def info(%Handle{} = handle) do
    with {:ok, header} <- Reader.header(handle) do
      {:ok, summary(handle, header)}
    end
  end

  @doc """
  Header summary or raises.
  """
  @spec info!(handle()) :: map()
  def info!(handle), do: bang(info(handle))

  @doc """
  Parsed header, including the raw text and the reference dictionary.
  """
  @spec metadata(handle()) :: {:ok, Header.t()} | {:error, Error.t()}
  def metadata(%Handle{} = handle), do: Reader.header(handle)

  @doc """
  Parsed header or raises.
  """
  @spec metadata!(handle()) :: Header.t()
  def metadata!(handle), do: bang(metadata(handle))

  @doc """
  Lazy alignment stream.

  Options:

    * `:mode` — overrides the handle mode for this stream.
    * `:reference` — a reference name or `ref_id` to keep.
    * `:flag_require` — bits that must all be set.
    * `:flag_exclude` — bits that must all be unset.
    * `:limits` — overrides for this stream.
    * `:max_records` — stop after this many yielded records.

  A strict stream yields `%BAM.Alignment{}`. A permissive stream yields
  `{:ok, alignment}` or `{:error, error}`. Creating the stream does not
  read the file. The first pull reads the header.
  """
  @spec stream(handle(), keyword()) :: Enumerable.t()
  def stream(%Handle{} = handle, opts \\ []) do
    Reader.stream(handle, opts)
  end

  @doc """
  Alignments that overlap a region.

  `region` is `%{reference: name, start: start, stop: stop}` with `start`
  and `stop` zero-based and `stop` exclusive. `stop: :end` runs to the end
  of the reference. A samtools region string is accepted and parsed with
  `BAM.SAM.region/1`.

  Options include every `stream/2` option plus `:index`, which is a path,
  `{:memory, binary}`, or a `%BAM.Index{}`. When `:index` is omitted, a
  file handle looks for `path.bai` and then `path.csi`.

  The result is `{:ok, stream}`. The stream closes the handle when it stops.
  """
  @spec read(handle(), map() | binary(), keyword()) :: {:ok, Enumerable.t()} | {:error, Error.t()}
  def read(handle, region, opts \\ [])

  def read(%Handle{} = handle, region, opts) when is_binary(region) do
    with {:ok, parsed} <- SAM.region(region) do
      read(handle, parsed, opts)
    end
  end

  def read(%Handle{} = handle, %{reference: reference} = region, opts)
      when is_binary(reference) do
    start = Map.get(region, :start, 0)
    stop = Map.get(region, :stop, :end)

    with :ok <- bounds(start, stop),
         {:ok, header} <- Reader.header(handle),
         {:ok, ref_id} <- Header.ref_id(header, reference),
         {:ok, index} <- load_index(handle, opts),
         :ok <- covered(index, header, ref_id),
         {:ok, stop} <- concrete_stop(stop, header, ref_id),
         {:ok, chunks} <- Index.chunks(index, ref_id, start, stop) do
      {:ok, Reader.region(handle, chunks, ref_id, start, stop, opts)}
    end
  end

  def read(%Handle{}, _region, _opts) do
    {:error,
     Error.invalid_argument(
       :region,
       "region needs a reference name, or use BAM.SAM.region/1",
       %{}
     )}
  end

  @doc """
  Region query or raises.
  """
  @spec read!(handle(), map() | binary(), keyword()) :: Enumerable.t()
  def read!(handle, region, opts \\ []), do: bang(read(handle, region, opts))

  @doc """
  Writes `records` as a BAM file.

  `dest` is a path or `{:memory, :binary}`. A path is replaced only after
  the terminator is written. `index: :bai` or `index: :csi` writes
  `path.bai` or `path.csi`. Records used for an index must be grouped by
  reference and sorted by position.

  `:compression_level` is 0..9. The default is 6.
  """
  @spec write(Path.t() | {:memory, :binary}, Header.t(), Enumerable.t(), keyword()) ::
          :ok | {:ok, binary()} | {:error, Error.t()}
  def write(dest, %Header{} = header, records, opts \\ []) do
    Writer.write(dest, header, records, opts)
  end

  @doc """
  Writes a BAM file or raises.
  """
  @spec write!(Path.t() | {:memory, :binary}, Header.t(), Enumerable.t(), keyword()) ::
          :ok | binary()
  def write!(dest, header, records, opts \\ []) do
    case write(dest, header, records, opts) do
      :ok -> :ok
      {:ok, binary} -> binary
      {:error, %Error{} = error} -> raise error
    end
  end

  defp build(module, state, origin, opts) do
    with {:ok, mode} <- take_mode(opts),
         {:ok, limits} <- take_limits(opts),
         {:ok, gate} <- Agent.start_link(fn -> false end) do
      {:ok,
       %Handle{
         source: module,
         state: state,
         origin: origin,
         mode: mode,
         limits: limits,
         gate: gate
       }}
    end
  end

  defp take_mode(opts) do
    case Keyword.get(opts, :mode, :strict) do
      mode when mode in [:strict, :permissive] ->
        {:ok, mode}

      other ->
        {:error,
         Error.invalid_argument(:mode, "mode must be :strict or :permissive", %{
           got: inspect(other)
         })}
    end
  end

  defp take_limits(opts) do
    case Keyword.get(opts, :limits) do
      nil -> {:ok, Limits.default()}
      limits -> Limits.merge(limits)
    end
  end

  defp summary(handle, header) do
    %{
      format: :bam,
      version: header.version,
      sort_order: header.sort_order,
      grouping: header.grouping,
      references:
        Enum.with_index(header.references, fn ref, index -> Map.put(ref, :index, index) end),
      read_groups: lines(header, "RG"),
      programs: lines(header, "PG"),
      comments: for(%{type: "CO", fields: [{"CO", text} | _]} <- header.lines, do: text),
      header_bytes: byte_size(header.raw_text),
      origin: handle.origin
    }
  end

  defp lines(header, type) do
    for %{type: ^type, fields: fields} <- header.lines, do: Map.new(fields)
  end

  defp bounds(start, stop)
       when is_integer(start) and start >= 0 and
              (stop == :end or (is_integer(stop) and stop >= start)) do
    :ok
  end

  defp bounds(start, stop) do
    {:error,
     Error.invalid_argument(:region, "region bounds must satisfy 0 <= start <= stop", %{
       start: inspect(start),
       stop: inspect(stop)
     })}
  end

  defp concrete_stop(:end, header, ref_id) do
    case Enum.at(header.references, ref_id) do
      %{length: length} ->
        {:ok, length}

      nil ->
        {:error, Error.invalid_argument(:region, "reference id is outside the dictionary", %{})}
    end
  end

  defp concrete_stop(stop, _header, _ref_id) when is_integer(stop), do: {:ok, stop}

  defp covered(index, header, ref_id) do
    %{length: length} = Enum.at(header.references, ref_id)

    if Index.covers?(index, length) do
      :ok
    else
      {:error,
       Error.unsupported(
         :needs_csi,
         "reference length #{length} does not fit this index; BAI stops at 512 Mbp",
         %{format: index.format, length: length}
       )}
    end
  end

  defp load_index(%Handle{origin: origin}, opts) do
    case Keyword.get(opts, :index) do
      %Index{} = index ->
        {:ok, index}

      {:memory, binary} when is_binary(binary) ->
        decode_index(binary)

      path when is_binary(path) ->
        read_index(path)

      nil when is_binary(origin) ->
        read_index(sidecar(origin))

      nil ->
        {:error,
         Error.invalid_argument(
           :index,
           "an in-memory BAM needs index: {:memory, bytes} or %BAM.Index{}",
           %{}
         )}
    end
  end

  defp sidecar(path) do
    bai = path <> ".bai"
    csi = path <> ".csi"

    cond do
      File.regular?(bai) -> bai
      File.regular?(csi) -> csi
      true -> bai
    end
  end

  defp read_index(path) do
    case File.read(path) do
      {:ok, binary} ->
        decode_index(binary)

      {:error, :enoent} ->
        {:error, Error.not_found(path)}

      {:error, reason} ->
        {:error, Error.new(:io, reason, "could not read #{path}", %{path: path, format: :bai})}
    end
  end

  defp decode_index(<<"BAI", 1, _rest::binary>> = binary), do: Index.BAI.decode(binary)
  defp decode_index(<<"CSI", 1, _rest::binary>> = binary), do: Index.CSI.decode(binary)
  defp decode_index(<<0x1F, 0x8B, _rest::binary>> = binary), do: Index.CSI.decode(binary)

  defp decode_index(_binary) do
    {:error,
     Error.new(:invalid_magic, :index_magic, "index is neither BAI nor CSI", %{format: :bai})}
  end

  defp bang(:ok), do: :ok
  defp bang({:ok, value}), do: value
  defp bang({:error, %Error{} = error}), do: raise(error)
end
