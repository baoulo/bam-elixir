defmodule BAM.Index.BAI do
  @moduledoc """
  BAI index codec.

  A BAI file is uncompressed little-endian data. It is not BGZF. The magic
  is `BAI\\1`. Bin 37450, when present, stores the reference's offset range
  and its mapped and unmapped counts. Those values are not seek ranges.
  Linear-index slots that were never filled are the unsigned 64-bit sentinel
  `2^64 - 1`.
  """

  alias BAM.Error
  alias BAM.Index.Bin

  @sentinel 0xFFFFFFFFFFFFFFFF

  @doc """
  Decodes a BAI binary.
  """
  @spec decode(binary(), BAM.Limits.t()) :: {:ok, BAM.Index.t()} | {:error, Error.t()}
  def decode(binary, limits \\ BAM.Limits.default()) when is_binary(binary) do
    if byte_size(binary) > limits.max_index_bytes do
      {:error, limit("BAI exceeds max_index_bytes")}
    else
      case binary do
        <<"BAI", 1, n_ref::little-signed-32, rest::binary>> ->
          with :ok <- count(n_ref, limits),
               {:ok, refs, rest} <- references(rest, n_ref, limits, []),
               {:ok, n_no_coor} <- trailing(rest) do
            {:ok,
             %BAM.Index{
               format: :bai,
               min_shift: Bin.bai_shift(),
               depth: Bin.bai_depth(),
               aux: <<>>,
               references: refs,
               n_no_coor: n_no_coor
             }}
          end

        _ ->
          {:error,
           Error.new(:invalid_magic, :bai_magic, "index does not start with BAI\\1", %{
             format: :bai
           })}
      end
    end
  end

  @doc """
  Encodes an index as an uncompressed BAI file.
  """
  @spec encode(BAM.Index.t()) :: {:ok, binary()} | {:error, Error.t()}
  def encode(%BAM.Index{format: :bai} = index) do
    meta = Bin.bai_meta_bin()

    refs =
      Enum.map(index.references, fn reference ->
        [encode_bins(reference, meta), encode_linear(reference.linear)]
      end)

    {:ok,
     IO.iodata_to_binary([
       <<"BAI", 1>>,
       <<length(index.references)::little-signed-32>>,
       refs,
       <<index.n_no_coor::little-unsigned-64>>
     ])}
  end

  def encode(%BAM.Index{}) do
    {:error, Error.unsupported(:not_bai, "this index is not a BAI index", %{format: :bai})}
  end

  defp references(rest, 0, _limits, acc), do: {:ok, Enum.reverse(acc), rest}

  defp references(<<n_bin::little-signed-32, rest::binary>>, left, limits, acc) do
    with :ok <- bins_count(n_bin, limits),
         {:ok, bins, meta, rest} <- bins(rest, n_bin, limits, %{}, nil),
         {:ok, n_intv, rest} <- intv_count(rest, limits),
         {:ok, linear, rest} <- linear(rest, n_intv, []) do
      references(rest, left - 1, limits, [%{bins: bins, linear: linear, meta: meta} | acc])
    end
  end

  defp references(_rest, _left, _limits, _acc) do
    {:error,
     Error.new(:truncated, :truncated, "BAI reference list is truncated", %{format: :bai})}
  end

  defp bins(rest, 0, _limits, bins, meta), do: {:ok, bins, meta, rest}

  defp bins(
         <<bin::little-unsigned-32, n_chunk::little-signed-32, rest::binary>>,
         left,
         limits,
         bins,
         meta
       ) do
    with :ok <- chunks_count(n_chunk, limits),
         {:ok, chunks, rest} <- chunks(rest, n_chunk, []) do
      if bin == Bin.bai_meta_bin() do
        bins(rest, left - 1, limits, bins, meta_from(chunks))
      else
        loff = chunks |> Enum.map(& &1.beg) |> Enum.min(fn -> nil end)
        bin_entry = Map.put(bins, bin, %{loff: loff, chunks: chunks})
        bins(rest, left - 1, limits, bin_entry, meta)
      end
    end
  end

  defp bins(_rest, _left, _limits, _bins, _meta) do
    {:error, Error.new(:truncated, :truncated, "BAI bin list is truncated", %{format: :bai})}
  end

  defp chunks(rest, 0, acc), do: {:ok, Enum.reverse(acc), rest}

  defp chunks(<<beg::little-unsigned-64, ending::little-unsigned-64, rest::binary>>, left, acc) do
    chunks(rest, left - 1, [%{beg: beg, end: ending} | acc])
  end

  defp chunks(_rest, _left, _acc) do
    {:error, Error.new(:truncated, :truncated, "BAI chunk list is truncated", %{format: :bai})}
  end

  defp linear(rest, 0, acc), do: {:ok, Enum.reverse(acc), rest}

  defp linear(<<value::little-unsigned-64, rest::binary>>, left, acc) do
    slot = if value == @sentinel, do: nil, else: value
    linear(rest, left - 1, [slot | acc])
  end

  defp linear(_rest, _left, _acc) do
    {:error, Error.new(:truncated, :truncated, "BAI linear index is truncated", %{format: :bai})}
  end

  defp intv_count(<<n_intv::little-signed-32, rest::binary>>, limits) do
    if n_intv < 0 or n_intv > limits.max_linear_index do
      {:error, limit("BAI linear index exceeds max_linear_index")}
    else
      {:ok, n_intv, rest}
    end
  end

  defp intv_count(_rest, _limits) do
    {:error,
     Error.new(:truncated, :truncated, "BAI linear index count is truncated", %{format: :bai})}
  end

  defp trailing(<<>>), do: {:ok, 0}
  defp trailing(<<n::little-unsigned-64>>), do: {:ok, n}

  defp trailing(_rest) do
    {:error, Error.new(:corrupt, :trailing_bytes, "BAI file has trailing bytes", %{format: :bai})}
  end

  defp meta_from([%{beg: beg, end: ending}, %{beg: mapped, end: unmapped} | _]) do
    %{beg: beg, end: ending, mapped: mapped, unmapped: unmapped}
  end

  defp meta_from([%{beg: beg, end: ending}]) do
    %{beg: beg, end: ending, mapped: 0, unmapped: 0}
  end

  defp meta_from(_), do: nil

  defp encode_bins(reference, meta_bin) do
    real =
      reference.bins
      |> Enum.sort_by(fn {bin, _entry} -> bin end)
      |> Enum.map(fn {bin, %{chunks: chunks}} ->
        [<<bin::little-unsigned-32, length(chunks)::little-signed-32>>, encode_chunks(chunks)]
      end)

    meta = encode_meta(reference.meta, meta_bin)
    listed = real ++ List.wrap(meta)
    [<<length(listed)::little-signed-32>>, listed]
  end

  defp encode_meta(nil, _meta_bin), do: nil

  defp encode_meta(meta, meta_bin) do
    beg = meta.beg || 0
    ending = meta.end || beg

    <<
      meta_bin::little-unsigned-32,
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

  defp encode_linear(linear) do
    values =
      Enum.map(linear, fn
        nil -> <<@sentinel::little-unsigned-64>>
        value -> <<value::little-unsigned-64>>
      end)

    [<<length(linear)::little-signed-32>>, values]
  end

  defp count(n, limits) when n >= 0 and n <= limits.max_references, do: :ok

  defp count(n, _limits) when n < 0,
    do:
      {:error,
       Error.new(:corrupt, :reference_count, "BAI reference count is negative", %{format: :bai})}

  defp count(_n, _limits), do: {:error, limit("BAI reference count exceeds max_references")}

  defp bins_count(n, limits) when n >= 0 and n <= limits.max_bins, do: :ok

  defp bins_count(n, _limits) when n < 0,
    do: {:error, Error.new(:corrupt, :bin_count, "BAI bin count is negative", %{format: :bai})}

  defp bins_count(_n, _limits), do: {:error, limit("BAI bin count exceeds max_bins")}

  defp chunks_count(n, limits) when n >= 0 and n <= limits.max_chunks, do: :ok

  defp chunks_count(n, _limits) when n < 0,
    do:
      {:error, Error.new(:corrupt, :chunk_count, "BAI chunk count is negative", %{format: :bai})}

  defp chunks_count(_n, _limits), do: {:error, limit("BAI chunk count exceeds max_chunks")}

  defp limit(message), do: Error.new(:resource_limit, :index_limit, message, %{format: :bai})
end
