defmodule BAM.Reader do
  @moduledoc false

  alias BAM.BGZF
  alias BAM.Error
  alias BAM.Header

  def stream(%BAM.Handle{} = handle, opts) do
    Stream.resource(
      fn -> start_linear(handle, opts) end,
      &next_linear/1,
      &stop/1
    )
  end

  def region(%BAM.Handle{} = handle, chunks, ref_id, start, stop, opts) do
    Stream.resource(
      fn -> start_region(handle, chunks, ref_id, start, stop, opts) end,
      &next_region/1,
      &stop/1
    )
  end

  def header(%BAM.Handle{} = handle) do
    with :ok <- open?(handle),
         {:ok, env} <- blank(handle, []),
         {:ok, env} <- load_header(env) do
      {:ok, env.header}
    end
  end

  defp start_linear(handle, opts) do
    case prepare(handle, opts) do
      {:ok, env} -> env
      {:error, error} -> error_env(handle, opts, error)
    end
  end

  defp start_region(handle, chunks, ref_id, start, stop, opts) do
    case prepare(handle, opts) do
      {:ok, env} ->
        %{
          env
          | chunks: chunks,
            chunk: nil,
            ref_filter: ref_id,
            range_start: start,
            range_stop: stop
        }

      {:error, error} ->
        error_env(handle, opts, error)
    end
  end

  defp prepare(handle, opts) do
    with :ok <- open?(handle),
         {:ok, mode} <- mode(opts, handle.mode),
         {:ok, limits} <- limits(opts, handle.limits),
         {:ok, filter} <- filter(opts, nil),
         {:ok, env} <- blank(handle, opts) do
      load_header(%{env | mode: mode, limits: limits, filter: filter})
    end
  end

  defp blank(handle, opts) do
    {:ok,
     %{
       source: handle.source,
       source_state: handle.state,
       origin: handle.origin,
       gate: handle.gate,
       mode: handle.mode,
       limits: handle.limits,
       filter: %{reference: nil, flag_require: nil, flag_exclude: nil},
       header: nil,
       segments: [],
       file_offset: 0,
       eof: false,
       done: false,
       error: nil,
       emitted: 0,
       max_records: max_records(opts, handle.limits),
       chunks: [],
       chunk: nil,
       chunk_end: nil,
       ref_filter: nil,
       range_start: nil,
       range_stop: nil,
       positioned: false
     }}
  end

  defp error_env(handle, opts, error) do
    {:ok, env} = blank(handle, opts)
    %{env | error: error}
  end

  defp next_linear(%{done: true} = env), do: {:halt, env}

  defp next_linear(%{error: error} = env) when not is_nil(error) do
    deliver_error(env, error)
  end

  defp next_linear(env) do
    if env.max_records != nil and env.emitted >= env.max_records do
      {:halt, env}
    else
      case pull_record(env) do
        {:ok, alignment, env} ->
          if keep?(alignment, env.filter) do
            {[wrap(alignment, env.mode)], %{env | emitted: env.emitted + 1}}
          else
            next_linear(env)
          end

        {:done, env} ->
          {:halt, %{env | done: true}}

        {:error, error, env} ->
          deliver_error(env, error)
      end
    end
  end

  defp next_region(%{done: true} = env), do: {:halt, env}

  defp next_region(%{error: error} = env) when not is_nil(error) do
    deliver_error(env, error)
  end

  defp next_region(%{chunk: nil, chunks: []} = env), do: {:halt, env}

  defp next_region(%{chunk: nil, chunks: [chunk | rest]} = env) do
    case seek(env, chunk.beg) do
      {:ok, env} ->
        next_region(%{env | chunk: chunk, chunks: rest, chunk_end: chunk.end, positioned: true})

      {:error, error} ->
        deliver_error(env, error)
    end
  end

  defp next_region(env) do
    case ensure_bytes(env) do
      {:error, error, env} ->
        deliver_error(env, error)

      {:done, env} ->
        next_region(%{env | chunk: nil})

      {:ok, env} ->
        voff = first_voff(env.segments)

        if voff >= env.chunk_end do
          next_region(%{env | chunk: nil})
        else
          case take_framed(env) do
            {:ok, alignment, env} ->
              if alignment.virtual_offset < env.chunk_end and
                   BAM.Alignment.overlaps?(
                     alignment,
                     env.ref_filter,
                     env.range_start,
                     env.range_stop
                   ) do
                {[wrap(alignment, env.mode)], env}
              else
                next_region(env)
              end

            {:incomplete, env} ->
              case read_block(env) do
                {:ok, env} -> next_region(env)
                {:eof, env} -> next_region(%{env | chunk: nil})
                {:error, error} -> deliver_error(%{env | chunk: nil}, error)
              end

            {:error, error, env} ->
              deliver_error(env, error)
          end
        end
    end
  end

  defp deliver_error(env, error) do
    cond do
      env.mode == :permissive and skippable?(error) ->
        {[{:error, error}], %{env | error: nil}}

      env.mode == :permissive ->
        {[{:error, error}], %{env | error: nil, done: true}}

      true ->
        stop(env)
        raise error
    end
  end

  defp wrap(alignment, :permissive), do: {:ok, alignment}
  defp wrap(alignment, :strict), do: alignment

  defp stop(%{source: module, source_state: state, gate: gate} = env) do
    if is_pid(gate) and Process.alive?(gate), do: Agent.update(gate, fn _ -> true end)
    if module, do: module.close(state)
    %{env | done: true}
  end

  defp load_header(env) do
    case Header.decode_bam(segments_binary(env.segments), env.limits, env.mode) do
      {:ok, header, bytes} ->
        {:ok, %{env | header: header, segments: drop_segments(env.segments, bytes)}}

      {:incomplete, _} ->
        if segment_bytes(env.segments) > env.limits.max_header_bytes do
          {:error,
           Error.new(:resource_limit, :header_limit, "header exceeds max_header_bytes", %{
             format: :bam,
             path: env.origin
           })}
        else
          case read_block(env) do
            {:ok, env} -> load_header(env)
            {:eof, _env} -> {:error, truncated(env, "BAM header is truncated")}
            {:error, error} -> {:error, error}
          end
        end

      {:error, error} ->
        {:error, with_path(error, env.origin)}
    end
  end

  defp pull_record(env) do
    case take_framed(env) do
      {:incomplete, env} ->
        case read_block(env) do
          {:ok, env} -> pull_record(env)
          {:eof, env} -> finish_eof(env)
          {:error, error} -> {:error, error, env}
        end

      other ->
        other
    end
  end

  defp finish_eof(env) do
    if segment_bytes(env.segments) == 0 do
      if env.eof do
        {:done, env}
      else
        {:error, missing_eof(env), env}
      end
    else
      {:error, truncated(env, "alignment record is truncated at end of file"), env}
    end
  end

  defp take_framed(env) do
    case peek_frame(env.segments, env.limits, env.origin) do
      :incomplete ->
        {:incomplete, env}

      {:error, error} ->
        {:error, error, env}

      {:ok, binary, size} ->
        voff = first_voff(env.segments)

        case BAM.Record.decode(binary, env.header, env.limits, env.mode) do
          {:ok, alignment} ->
            {:ok, %{alignment | virtual_offset: voff},
             %{env | segments: drop_segments(env.segments, size)}}

          {:error, error} ->
            {:error, with_voff(error, voff, env.origin),
             %{env | segments: drop_segments(env.segments, size)}}
        end
    end
  end

  defp peek_frame(segments, limits, origin) do
    case take_bytes(segments, 4) do
      :incomplete ->
        :incomplete

      {:ok, <<block_size::little-signed-32>>} ->
        cond do
          block_size < 32 ->
            {:error,
             Error.new(:corrupt, :block_size, "alignment block_size is smaller than the core", %{
               format: :bam,
               path: origin
             })}

          block_size > limits.max_record_bytes ->
            {:error,
             Error.new(:resource_limit, :record_limit, "alignment exceeds max_record_bytes", %{
               format: :bam,
               path: origin,
               bytes: block_size
             })}

          true ->
            need = 4 + block_size

            case take_bytes(segments, need) do
              :incomplete -> :incomplete
              {:ok, binary} -> {:ok, binary, need}
            end
        end
    end
  end

  defp read_block(%{eof: true} = env), do: {:eof, env}

  defp read_block(env) do
    with {:ok, size} <- env.source.size(env.source_state) do
      cond do
        env.file_offset > size ->
          {:error, truncated(env, "BGZF read starts past the end of the file")}

        env.file_offset == size ->
          {:error, missing_eof(env)}

        true ->
          read_member(env)
      end
    end
  end

  defp read_member(env) do
    case BGZF.read_member(env.source, env.source_state, env.file_offset, %{path: env.origin}) do
      {:ok, %{eof?: true}, next} ->
        {:eof, %{env | file_offset: next, eof: true}}

      {:ok, %{uncompressed: <<>>}, _next} ->
        {:error,
         Error.new(:corrupt, :eof_marker, "empty BGZF member is not the standard terminator", %{
           format: :bgzf,
           path: env.origin,
           offset: env.file_offset
         })}

      {:ok, block, next} ->
        if segment_bytes(env.segments) + byte_size(block.uncompressed) >
             env.limits.max_record_bytes + BGZF.max_uncompressed() do
          {:error,
           Error.new(
             :resource_limit,
             :record_limit,
             "buffered alignment exceeds max_record_bytes",
             %{
               format: :bam,
               path: env.origin
             }
           )}
        else
          {:ok, voff} = BGZF.virtual_offset(block.coffset, 0)

          segments =
            if block.uncompressed == <<>> do
              env.segments
            else
              env.segments ++ [{voff, block.uncompressed}]
            end

          {:ok, %{env | file_offset: next, segments: segments}}
        end

      {:error, error} ->
        {:error, with_path(error, env.origin)}
    end
  end

  defp seek(env, voff) do
    {coffset, uoffset} = BGZF.split_virtual_offset(voff)

    case BGZF.read_member(env.source, env.source_state, coffset, %{path: env.origin}) do
      {:ok, block, next} ->
        size = byte_size(block.uncompressed)

        cond do
          uoffset > size ->
            {:error,
             Error.new(:corrupt, :virtual_offset, "virtual offset points past the BGZF member", %{
               format: :bgzf,
               path: env.origin,
               virtual_offset: voff
             })}

          uoffset == size ->
            {:ok, %{env | file_offset: next, segments: [], eof: false}}

          true ->
            rest = binary_part(block.uncompressed, uoffset, size - uoffset)
            {:ok, %{env | file_offset: next, segments: [{voff, rest}], eof: false}}
        end

      {:error, error} ->
        {:error, with_path(error, env.origin)}
    end
  end

  defp ensure_bytes(%{segments: []} = env) do
    case read_block(env) do
      {:ok, env} -> {:ok, env}
      {:eof, env} -> {:done, env}
      {:error, error} -> {:error, error, env}
    end
  end

  defp ensure_bytes(env), do: {:ok, env}

  defp keep?(alignment, filter) do
    reference_ok =
      case filter.reference do
        nil -> true
        id when is_integer(id) -> alignment.ref_id == id
        name when is_binary(name) -> alignment.reference == name
      end

    require_ok =
      case filter.flag_require do
        nil -> true
        bits -> Bitwise.band(alignment.flag, bits) == bits
      end

    exclude_ok =
      case filter.flag_exclude do
        nil -> true
        bits -> Bitwise.band(alignment.flag, bits) == 0
      end

    reference_ok and require_ok and exclude_ok
  end

  defp skippable?(%Error{reason: reason}) do
    reason in [
      :bad_cigar,
      :bad_sequence,
      :bad_quality,
      :bad_tag,
      :cigar_sequence_mismatch,
      :read_name,
      :alignment_core
    ]
  end

  defp skippable?(_), do: false

  defp segments_binary(segments) do
    IO.iodata_to_binary(Enum.map(segments, &elem(&1, 1)))
  end

  defp segment_bytes(segments) do
    Enum.reduce(segments, 0, fn {_voff, bin}, acc -> acc + byte_size(bin) end)
  end

  defp first_voff([{voff, _bin} | _rest]), do: voff

  defp drop_segments(segments, 0), do: segments

  defp drop_segments([{voff, bin} | rest], n) do
    size = byte_size(bin)

    cond do
      n < size -> [{voff + n, binary_part(bin, n, size - n)} | rest]
      n == size -> rest
      true -> drop_segments(rest, n - size)
    end
  end

  defp take_bytes(segments, n), do: take_bytes(segments, n, [])
  defp take_bytes(_segments, 0, acc), do: {:ok, IO.iodata_to_binary(Enum.reverse(acc))}
  defp take_bytes([], _n, _acc), do: :incomplete

  defp take_bytes([{_voff, bin} | rest], n, acc) do
    size = byte_size(bin)

    if size >= n do
      {:ok, IO.iodata_to_binary(Enum.reverse([binary_part(bin, 0, n) | acc]))}
    else
      take_bytes(rest, n - size, [bin | acc])
    end
  end

  defp open?(%BAM.Handle{gate: gate}) do
    if Agent.get(gate, & &1) do
      {:error, Error.closed(:read)}
    else
      :ok
    end
  end

  defp mode(opts, default) do
    case Keyword.get(opts, :mode, default) do
      mode when mode in [:strict, :permissive] ->
        {:ok, mode}

      other ->
        {:error,
         Error.invalid_argument(:mode, "mode must be :strict or :permissive", %{
           got: inspect(other)
         })}
    end
  end

  defp limits(opts, default) do
    case Keyword.get(opts, :limits) do
      nil -> {:ok, default}
      limits -> BAM.Limits.merge(limits)
    end
  end

  defp filter(opts, _header) do
    require_bits = Keyword.get(opts, :flag_require)
    exclude_bits = Keyword.get(opts, :flag_exclude)

    with {:ok, require_bits} <- flag_mask(require_bits, :flag_require),
         {:ok, exclude_bits} <- flag_mask(exclude_bits, :flag_exclude) do
      {:ok,
       %{
         reference: Keyword.get(opts, :reference),
         flag_require: require_bits,
         flag_exclude: exclude_bits
       }}
    end
  end

  defp flag_mask(nil, _name), do: {:ok, nil}

  defp flag_mask(bits, _name) when is_integer(bits) and bits >= 0 and bits <= 0xFFFF,
    do: {:ok, bits}

  defp flag_mask(bits, name) do
    {:error,
     Error.invalid_argument(name, "#{name} must be an unsigned 16-bit integer", %{
       got: inspect(bits)
     })}
  end

  defp max_records(opts, limits) do
    Keyword.get(opts, :max_records, limits.max_records)
  end

  defp truncated(env, message) do
    Error.new(:truncated, :truncated, message, %{
      format: :bam,
      path: env.origin,
      offset: env.file_offset
    })
  end

  defp missing_eof(env) do
    Error.new(:truncated, :missing_eof, "BGZF stream has no empty terminator", %{
      format: :bgzf,
      path: env.origin,
      offset: env.file_offset
    })
  end

  defp with_path(%Error{context: context} = error, path) do
    %{error | context: Map.put_new(context, :path, path)}
  end

  defp with_voff(%Error{context: context} = error, voff, path) do
    %{error | context: Map.merge(context, %{virtual_offset: voff, path: path})}
  end
end
