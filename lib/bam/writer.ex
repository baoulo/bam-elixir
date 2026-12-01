defmodule BAM.Writer do
  @moduledoc false

  alias BAM.BGZF
  alias BAM.Error
  alias BAM.Header
  alias BAM.Index.Builder
  alias BAM.Record
  alias BAM.Sink

  @chunk 60_000

  def write(dest, %Header{} = header, records, opts) do
    level = Keyword.get(opts, :compression_level, 6)
    index = Keyword.get(opts, :index)

    with :ok <- level?(level),
         :ok <- index_destination(dest, index),
         {:ok, plain} <- Header.encode_bam(header) do
      plain = IO.iodata_to_binary(plain)

      case open_dest(dest) do
        {:ok, sink, kind} ->
          env = %{buffer: <<>>, file_offset: 0, level: level}

          result =
            with {:ok, sink, env, _marker} <- push(sink, env, plain, nil),
                 {:ok, sink, env, builder} <- records(sink, env, header, records, index),
                 {:ok, sink, env} <- flush_all(sink, env),
                 {:ok, sink} <- sink_write(sink, BGZF.eof_block()),
                 {:ok, produced} <- close_sink(sink, kind) do
              final = virtual(env.file_offset, 0)
              store(produced, builder, final, header, index, level)
            end

          case result do
            {:error, _} = error ->
              cleanup(kind)
              error

            other ->
              other
          end

        {:error, _} = error ->
          error
      end
    end
  end

  defp records(sink, env, header, records, index) do
    builder =
      case index do
        nil -> nil
        :bai -> Builder.new(format: :bai)
        :csi -> Builder.new(format: :csi)
        opts when is_list(opts) -> Builder.new(opts)
      end

    Enum.reduce_while(records, {:ok, sink, env, builder}, fn alignment,
                                                             {:ok, sink, env, builder} ->
      case Record.place(alignment, header) do
        {:error, _} = error ->
          {:halt, error}

        {:ok, alignment} ->
          write_one(sink, env, builder, header, alignment)
      end
    end)
  end

  defp write_one(sink, env, builder, header, alignment) do
    case Record.encode(alignment, header) do
      {:ok, binary} ->
        marker = %{coffset: env.file_offset, uoffset: byte_size(env.buffer), pinned: nil}

        case push(sink, env, binary, marker) do
          {:ok, sink, env, marker} ->
            case note(builder, alignment, resolve(marker)) do
              {:ok, builder} -> {:cont, {:ok, sink, env, builder}}
              {:error, _} = error -> {:halt, error}
            end

          {:error, _} = error ->
            {:halt, error}
        end

      {:error, _} = error ->
        {:halt, error}
    end
  end

  defp note(nil, _alignment, _voff), do: {:ok, nil}
  defp note(builder, alignment, voff), do: Builder.push(builder, alignment, voff)

  defp push(sink, env, <<>>, marker), do: {:ok, sink, env, marker}

  defp push(sink, env, data, marker) do
    room = @chunk - byte_size(env.buffer)

    if room <= 0 do
      with {:ok, sink, env, marker} <- flush_buffer(sink, env, marker) do
        push(sink, env, data, marker)
      end
    else
      take = min(room, byte_size(data))
      piece = binary_part(data, 0, take)
      rest = binary_part(data, take, byte_size(data) - take)
      env = %{env | buffer: env.buffer <> piece}

      if byte_size(env.buffer) >= @chunk do
        with {:ok, sink, env, marker} <- flush_buffer(sink, env, marker) do
          push(sink, env, rest, marker)
        end
      else
        push(sink, env, rest, marker)
      end
    end
  end

  defp flush_all(sink, %{buffer: <<>>} = env), do: {:ok, sink, env}

  defp flush_all(sink, env) do
    with {:ok, sink, env, _marker} <- flush_buffer(sink, env, nil) do
      flush_all(sink, env)
    end
  end

  defp flush_buffer(sink, %{buffer: <<>>} = env, marker), do: {:ok, sink, env, marker}

  defp flush_buffer(sink, env, marker) do
    case BGZF.build_member(env.buffer, compression_level: env.level) do
      {:ok, member} ->
        commit(sink, env, marker, env.buffer, <<>>, member)

      {:error, :expanded} ->
        flush_smaller(sink, env, marker, max(div(byte_size(env.buffer), 2), 1))

      {:error, %Error{}} = error ->
        error
    end
  end

  defp flush_smaller(_sink, _env, _marker, 0) do
    {:error,
     Error.new(:resource_limit, :bgzf_block, "BGZF member cannot be packed", %{format: :bgzf})}
  end

  defp flush_smaller(sink, env, marker, size) do
    prefix = binary_part(env.buffer, 0, size)

    case BGZF.build_member(prefix, compression_level: env.level) do
      {:ok, member} ->
        suffix = binary_part(env.buffer, size, byte_size(env.buffer) - size)
        commit(sink, env, marker, prefix, suffix, member)

      {:error, :expanded} ->
        flush_smaller(sink, env, marker, div(size, 2))

      {:error, %Error{}} = error ->
        error
    end
  end

  defp commit(sink, env, marker, prefix, suffix, member) do
    case sink_write(sink, member) do
      {:ok, sink} ->
        marker = relocate(marker, env, byte_size(prefix), byte_size(member))
        env = %{env | buffer: suffix, file_offset: env.file_offset + byte_size(member)}
        {:ok, sink, env, marker}

      {:error, _} = error ->
        error
    end
  end

  defp relocate(nil, _env, _n, _member), do: nil
  defp relocate(%{pinned: pinned} = marker, _env, _n, _member) when pinned != nil, do: marker

  defp relocate(marker, env, n, member_size) do
    if marker.coffset == env.file_offset and marker.uoffset < n do
      {:ok, voff} = BGZF.virtual_offset(env.file_offset, marker.uoffset)
      %{marker | pinned: voff}
    else
      %{marker | uoffset: marker.uoffset - n, coffset: env.file_offset + member_size}
    end
  end

  defp resolve(nil), do: nil
  defp resolve(%{pinned: voff}) when is_integer(voff), do: voff

  defp resolve(%{coffset: coffset, uoffset: uoffset}) do
    {:ok, voff} = BGZF.virtual_offset(coffset, uoffset)
    voff
  end

  defp virtual(coffset, uoffset) do
    {:ok, voff} = BGZF.virtual_offset(coffset, uoffset)
    voff
  end

  defp store({:memory, binary}, _builder, _final, _header, nil, _level), do: {:ok, binary}

  defp store({:external, _state}, _builder, _final, _header, nil, _level), do: :ok

  defp store({:file, path}, builder, final, header, index, level) do
    case write_index(path, builder, final, header, index, level) do
      :ok ->
        :ok

      {:error, %Error{}} = error ->
        error

      {:error, reason} ->
        {:error,
         Error.new(:io, reason, "could not write the index for #{path}", %{
           path: path,
           format: :bam
         })}
    end
  end

  defp write_index(_path, nil, _final, _header, nil, _level), do: :ok

  defp write_index(path, builder, final, header, index, level) do
    format =
      if index == :csi or (is_list(index) and Keyword.get(index, :format) == :csi),
        do: :csi,
        else: :bai

    suffix = if format == :csi, do: ".csi", else: ".bai"

    with {:ok, built} <- Builder.finish(builder, final, length(header.references)),
         {:ok, bytes} <- index_bytes(%{built | format: format}, level) do
      File.write(path <> suffix, bytes)
    end
  end

  defp index_bytes(%BAM.Index{format: :bai} = index, _level), do: BAM.Index.BAI.encode(index)

  defp index_bytes(%BAM.Index{format: :csi} = index, level) do
    BAM.Index.CSI.compress(index, compression_level: level)
  end

  defp open_dest({:memory, :binary}) do
    {:ok, Sink.Memory.new(), :memory}
  end

  defp open_dest({:sink, module, state}) when is_atom(module) do
    {:ok, {module, state}, :external}
  end

  defp open_dest(path) when is_binary(path) do
    partial = path <> ".partial"

    with :ok <- rm(partial),
         {:ok, sink} <- Sink.File.open(partial) do
      {:ok, sink, {:file, path, partial}}
    end
  end

  defp open_dest(other) do
    {:error,
     Error.invalid_argument(:destination, "destination must be a path or {:memory, :binary}", %{
       got: inspect(other)
     })}
  end

  defp close_sink(%Sink.Memory{} = sink, :memory) do
    with {:ok, sink} <- Sink.Memory.close(sink) do
      {:ok, {:memory, Sink.Memory.to_binary(sink)}}
    end
  end

  defp close_sink({module, state}, :external) do
    case module.close(state) do
      {:ok, state} -> {:ok, {:external, state}}
      {:error, _} = error -> error
    end
  end

  defp close_sink(sink, {:file, path, partial}) do
    with {:ok, _} <- Sink.File.close(sink),
         :ok <- rename(partial, path) do
      {:ok, {:file, path}}
    end
  end

  defp cleanup(:memory), do: :ok
  defp cleanup(:external), do: :ok

  defp cleanup({:file, _path, partial}) do
    _ = File.rm(partial)
    :ok
  end

  defp sink_mod(%Sink.Memory{}), do: Sink.Memory
  defp sink_mod(%Sink.File{}), do: Sink.File

  defp sink_write({module, state}, data) when is_atom(module) do
    case module.write(state, data) do
      {:ok, state} -> {:ok, {module, state}}
      {:error, _} = error -> error
    end
  end

  defp sink_write(sink, data), do: sink_mod(sink).write(sink, data)

  defp level?(level) when level in 0..9, do: :ok

  defp level?(_level) do
    {:error,
     Error.invalid_argument(:compression_level, "compression level must be 0..9", %{format: :bgzf})}
  end

  defp index_destination({:memory, :binary}, index) when not is_nil(index) do
    {:error, Error.invalid_argument(:index, "an in-memory BAM cannot grow a sidecar index", %{})}
  end

  defp index_destination({:sink, _module, _state}, index) when not is_nil(index) do
    {:error, Error.invalid_argument(:index, "an injected sink cannot grow a sidecar index", %{})}
  end

  defp index_destination(_dest, _index), do: :ok

  defp rm(path) do
    case File.rm(path) do
      :ok ->
        :ok

      {:error, :enoent} ->
        :ok

      {:error, reason} ->
        {:error, Error.new(:io, reason, "could not remove #{path}", %{path: path, format: :bam})}
    end
  end

  defp rename(partial, path) do
    case File.rename(partial, path) do
      :ok ->
        :ok

      {:error, reason} ->
        {:error, Error.new(:io, reason, "could not replace #{path}", %{path: path, format: :bam})}
    end
  end
end
