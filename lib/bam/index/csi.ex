defmodule BAM.Index.CSI do
  @moduledoc """
  CSI index codec.

  CSI generalises the BAI binning scheme. The file may be a raw `CSI\\1`
  stream or a BGZF compression of that stream. Each bin carries `loffset`,
  the virtual offset of the leftmost record placed in the bin. The metadata
  pseudo-bin number is `bin_limit(min_shift, depth) + 1`. This module reads
  CSI and writes an uncompressed CSI payload. `compress/2` BGZF-compresses
  that payload, which is the form HTSlib writes.
  """

  alias BAM.Error
  alias BAM.Index.Bin

  @doc """
  Decodes a CSI binary or a BGZF-compressed CSI file.
  """
  @spec decode(binary(), BAM.Limits.t()) :: {:ok, BAM.Index.t()} | {:error, Error.t()}
  def decode(binary, limits \\ BAM.Limits.default()) when is_binary(binary) do
    cond do
      byte_size(binary) > limits.max_index_bytes ->
        {:error, limit("CSI exceeds max_index_bytes")}

      match?(<<"CSI", 1, _rest::binary>>, binary) ->
        decode_raw(binary, limits)

      match?(<<0x1F, 0x8B, _rest::binary>>, binary) ->
        with {:ok, raw} <- BAM.BGZF.decompress_all(binary) do
          if byte_size(raw) > limits.max_index_bytes do
            {:error, limit("decompressed CSI exceeds max_index_bytes")}
          else
            decode_raw(raw, limits)
          end
        end

      true ->
        {:error,
         Error.new(:invalid_magic, :csi_magic, "index does not start with CSI\\1", %{format: :csi})}
    end
  end

  @doc """
  Encodes the uncompressed CSI payload.
  """
  @spec encode(BAM.Index.t()) :: {:ok, binary()} | {:error, Error.t()}
  def encode(%BAM.Index{format: :csi} = index) do
    aux = index.aux || <<>>
    meta = Bin.meta_bin(index.min_shift, index.depth)

    refs =
      Enum.map(index.references, fn reference ->
        encode_bins(reference, meta)
      end)

    {:ok,
     IO.iodata_to_binary([
       <<"CSI", 1>>,
       <<index.min_shift::little-signed-32>>,
       <<index.depth::little-signed-32>>,
       <<byte_size(aux)::little-signed-32>>,
       aux,
       <<length(index.references)::little-signed-32>>,
       refs,
       <<index.n_no_coor::little-unsigned-64>>
     ])}
  end

  def encode(%BAM.Index{}) do
    {:error, Error.unsupported(:not_csi, "this index is not a CSI index", %{format: :csi})}
  end

  @doc """
  Writes a BGZF-compressed CSI binary.
  """
  @spec compress(BAM.Index.t(), keyword()) :: {:ok, binary()} | {:error, Error.t()}
  def compress(%BAM.Index{} = index, opts \\ []) do
    with {:ok, raw} <- encode(index) do
      BAM.BGZF.compress(raw, opts)
    end
  end

  defp decode_raw(<<"CSI", 1, rest::binary>>, _limits) when byte_size(rest) < 12 do
    {:error, Error.new(:truncated, :truncated, "CSI header is truncated", %{format: :csi})}
  end

  defp decode_raw(
         <<"CSI", 1, min_shift::little-signed-32, depth::little-signed-32,
           l_aux::little-signed-32, rest::binary>>,
         limits
       ) do
    with :ok <- parameters(min_shift, depth, l_aux, limits),
         {:ok, aux, rest} <- take(rest, l_aux),
         <<n_ref::little-signed-32, rest::binary>> <- rest,
         :ok <- ref_count(n_ref, limits),
         {:ok, refs, rest} <- references(rest, n_ref, min_shift, depth, limits, []),
         {:ok, n_no_coor} <- trailing(rest) do
      {:ok,
       %BAM.Index{
         format: :csi,
         min_shift: min_shift,
         depth: depth,
         aux: aux,
         references: refs,
         n_no_coor: n_no_coor
       }}
    else
      binary when is_binary(binary) ->
        {:error, Error.new(:truncated, :truncated, "CSI header is truncated", %{format: :csi})}

      {:error, _} = error ->
        error
    end
  end

  defp decode_raw(_binary, _limits) do
    {:error,
     Error.new(:invalid_magic, :csi_magic, "decompressed index does not start with CSI\\1", %{
       format: :csi
     })}
  end

  defp references(rest, 0, _shift, _depth, _limits, acc), do: {:ok, Enum.reverse(acc), rest}

  defp references(<<n_bin::little-signed-32, rest::binary>>, left, shift, depth, limits, acc) do
    meta = Bin.meta_bin(shift, depth)

    with :ok <- bin_count(n_bin, limits),
         {:ok, bins, meta_value, rest} <- bins(rest, n_bin, meta, limits, %{}, nil) do
      references(rest, left - 1, shift, depth, limits, [
        %{bins: bins, linear: [], meta: meta_value} | acc
      ])
    end
  end

  defp references(_rest, _left, _shift, _depth, _limits, _acc) do
    {:error,
     Error.new(:truncated, :truncated, "CSI reference list is truncated", %{format: :csi})}
  end

  defp bins(rest, 0, _meta, _limits, bins, meta_value), do: {:ok, bins, meta_value, rest}

  defp bins(
         <<bin::little-unsigned-32, loff::little-unsigned-64, n_chunk::little-signed-32,
           rest::binary>>,
         left,
         meta,
         limits,
         bins,
         meta_value
       ) do
    with :ok <- chunk_count(n_chunk, limits),
         {:ok, chunks, rest} <- chunks(rest, n_chunk, []) do
      if bin == meta do
        bins(rest, left - 1, meta, limits, bins, meta_from(chunks))
      else
        entry = Map.put(bins, bin, %{loff: loff, chunks: chunks})
        bins(rest, left - 1, meta, limits, entry, meta_value)
      end
    end
  end

  defp bins(_rest, _left, _meta, _limits, _bins, _meta_value) do
    {:error, Error.new(:truncated, :truncated, "CSI bin list is truncated", %{format: :csi})}
  end

  defp chunks(rest, 0, acc), do: {:ok, Enum.reverse(acc), rest}

  defp chunks(<<beg::little-unsigned-64, ending::little-unsigned-64, rest::binary>>, left, acc) do
    chunks(rest, left - 1, [%{beg: beg, end: ending} | acc])
  end

  defp chunks(_rest, _left, _acc) do
    {:error, Error.new(:truncated, :truncated, "CSI chunk list is truncated", %{format: :csi})}
  end

  defp encode_bins(reference, meta) do
    real =
      reference.bins
      |> Enum.sort_by(fn {bin, _} -> bin end)
      |> Enum.map(fn {bin, %{loff: loff, chunks: chunks}} ->
        loff = loff || 0

        [
          <<bin::little-unsigned-32, loff::little-unsigned-64, length(chunks)::little-signed-32>>,
          encode_chunks(chunks)
        ]
      end)

    listed = real ++ List.wrap(encode_meta(reference.meta, meta))
    [<<length(listed)::little-signed-32>>, listed]
  end

  defp encode_meta(nil, _meta), do: nil

  defp encode_meta(meta, meta_bin) do
    beg = meta.beg || 0
    ending = meta.end || beg

    <<
      meta_bin::little-unsigned-32,
      beg::little-unsigned-64,
      2::little-signed-32,
      beg::little-unsigned-64,
      ending::little-unsigned-64,
      meta.mapped::little-unsigned-64,
      meta.unmapped::little-unsigned-64
    >>
  end

  defp encode_chunks(chunks) do
    Enum.map(chunks, fn %{beg: beg, end: ending} ->
      <<beg::little-unsigned-64, ending::little-unsigned-64>>
    end)
  end

  defp meta_from([%{beg: beg, end: ending}, %{beg: mapped, end: unmapped} | _]) do
    %{beg: beg, end: ending, mapped: mapped, unmapped: unmapped}
  end

  defp meta_from([%{beg: beg, end: ending}]) do
    %{beg: beg, end: ending, mapped: 0, unmapped: 0}
  end

  defp meta_from(_), do: nil

  defp take(rest, n) when byte_size(rest) >= n and n >= 0 do
    {:ok, binary_part(rest, 0, n), binary_part(rest, n, byte_size(rest) - n)}
  end

  defp take(_rest, _n) do
    {:error,
     Error.new(:truncated, :truncated, "CSI auxiliary data is truncated", %{format: :csi})}
  end

  defp trailing(<<>>), do: {:ok, 0}
  defp trailing(<<n::little-unsigned-64>>), do: {:ok, n}

  defp trailing(_rest) do
    {:error, Error.new(:corrupt, :trailing_bytes, "CSI file has trailing bytes", %{format: :csi})}
  end

  defp parameters(min_shift, depth, l_aux, limits) do
    cond do
      min_shift < 0 or depth < 0 or depth > 10 or min_shift > 30 ->
        {:error,
         Error.new(
           :corrupt,
           :csi_parameters,
           "CSI min_shift or depth is outside the supported range",
           %{format: :csi}
         )}

      l_aux < 0 or l_aux > limits.max_index_bytes ->
        {:error, limit("CSI auxiliary data exceeds max_index_bytes")}

      true ->
        :ok
    end
  end

  defp ref_count(n, limits) when n >= 0 and n <= limits.max_references, do: :ok
  defp ref_count(_n, _limits), do: {:error, limit("CSI reference count exceeds max_references")}

  defp bin_count(n, limits) when n >= 0 and n <= limits.max_bins, do: :ok
  defp bin_count(_n, _limits), do: {:error, limit("CSI bin count exceeds max_bins")}

  defp chunk_count(n, limits) when n >= 0 and n <= limits.max_chunks, do: :ok
  defp chunk_count(_n, _limits), do: {:error, limit("CSI chunk count exceeds max_chunks")}

  defp limit(message), do: Error.new(:resource_limit, :index_limit, message, %{format: :csi})
end
