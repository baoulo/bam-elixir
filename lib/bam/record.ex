defmodule BAM.Record do
  @moduledoc """
  BAM alignment-record codec.

  The 32-bit `block_size` that precedes a record is the number of bytes that
  follow it. Those bytes are the fixed core, the read name, the CIGAR words,
  the packed sequence, the qualities, and the auxiliary tags. Each length is
  checked against `block_size` before the corresponding slice is decoded.

  `pos` and `next_pos` stay in the BAM coordinate system. Reference names are
  filled from the header when the caller passes one.
  """

  alias BAM.Alignment
  alias BAM.Cigar
  alias BAM.Error
  alias BAM.Header
  alias BAM.Index.Bin
  alias BAM.Limits
  alias BAM.Quality
  alias BAM.Sequence
  alias BAM.Tag

  @core 32

  @doc """
  Decodes one framed record. `binary` includes the leading `block_size`.
  """
  @spec decode(binary(), Header.t() | nil, Limits.t(), :strict | :permissive) ::
          {:ok, Alignment.t()} | {:error, Error.t()}
  def decode(binary, header, limits, mode \\ :strict)
      when is_binary(binary) and mode in [:strict, :permissive] do
    with {:ok, block_size, core_bin, body} <- frame(binary, limits),
         {:ok, fields} <- core(core_bin),
         :ok <- sizes(fields, body, block_size, limits) do
      fields(fields, body, block_size, header, limits, mode)
    end
  end

  @doc """
  Fills reference ids and `end_pos` from the header.

  A reference name wins over a default `ref_id` of `-1`. The index builder
  uses this placement, because the alignment a caller constructs often has
  a name and no id.
  """
  @spec place(Alignment.t(), Header.t()) :: {:ok, Alignment.t()} | {:error, Error.t()}
  def place(%Alignment{} = alignment, %Header{} = header) do
    with {:ok, ref_id} <- resolve_ref(alignment.ref_id, alignment.reference, header),
         {:ok, next_ref_id} <-
           resolve_ref(alignment.next_ref_id, alignment.next_reference, header) do
      {:ok,
       alignment
       |> Map.merge(%{
         ref_id: ref_id,
         reference: Header.ref_name(header, ref_id) || alignment.reference,
         next_ref_id: next_ref_id,
         next_reference: Header.ref_name(header, next_ref_id) || alignment.next_reference
       })
       |> Alignment.put_end()}
    end
  end

  @doc """
  Encodes one alignment, including `block_size`.

  The bin field is recomputed with the BAI `reg2bin` rule. A record whose
  exclusive end passes `2^29` cannot store that bin in the 16-bit BAM field
  and is rejected.
  """
  @spec encode(Alignment.t(), Header.t()) :: {:ok, binary()} | {:error, Error.t()}
  def encode(%Alignment{} = alignment, %Header{} = header) do
    with {:ok, alignment} <- place(alignment, header),
         {:ok, name} <- read_name(alignment.qname, %Limits{}),
         {:ok, cigar_words} <- cigar_words(alignment),
         {:ok, sequence, sequence_raw} <- sequence_bytes(alignment),
         {:ok, quality} <- quality_bytes(alignment, byte_size(sequence)),
         :ok <- query_matches(alignment.cigar, sequence, :strict),
         {:ok, aux} <- Tag.encode(alignment.tags),
         {:ok, bin} <- bin_field(alignment, sequence) do
      body = [
        <<
          alignment.ref_id::little-signed-32,
          alignment.pos::little-signed-32,
          byte_size(name)::unsigned-8,
          alignment.mapq::unsigned-8,
          bin::little-unsigned-16,
          length(cigar_words)::little-unsigned-16,
          alignment.flag::little-unsigned-16,
          byte_size(sequence)::little-signed-32,
          alignment.next_ref_id::little-signed-32,
          alignment.next_pos::little-signed-32,
          alignment.tlen::little-signed-32
        >>,
        name,
        Enum.map(cigar_words, &<<&1::little-unsigned-32>>),
        sequence_raw,
        quality,
        aux
      ]

      encoded = IO.iodata_to_binary(body)
      {:ok, <<byte_size(encoded)::little-signed-32, encoded::binary>>}
    end
  end

  defp frame(<<block_size::little-signed-32, rest::binary>>, limits) do
    cond do
      block_size < @core ->
        {:error,
         Error.new(:corrupt, :block_size, "alignment block_size is smaller than the core", %{
           format: :bam
         })}

      block_size > limits.max_record_bytes ->
        {:error,
         Error.new(:resource_limit, :record_limit, "alignment exceeds max_record_bytes", %{
           format: :bam,
           bytes: block_size
         })}

      byte_size(rest) < block_size ->
        {:error,
         Error.new(:truncated, :truncated, "alignment record is truncated", %{format: :bam})}

      true ->
        core = binary_part(rest, 0, @core)
        body = binary_part(rest, @core, block_size - @core)
        {:ok, block_size, core, body}
    end
  end

  defp frame(_binary, _limits) do
    {:error,
     Error.new(:truncated, :truncated, "alignment block_size is truncated", %{format: :bam})}
  end

  defp core(<<
         ref_id::little-signed-32,
         pos::little-signed-32,
         l_read_name::unsigned-8,
         mapq::unsigned-8,
         bin::little-unsigned-16,
         n_cigar::little-unsigned-16,
         flag::little-unsigned-16,
         l_seq::little-signed-32,
         next_ref_id::little-signed-32,
         next_pos::little-signed-32,
         tlen::little-signed-32
       >>) do
    if ref_id < -1 or pos < -1 or next_ref_id < -1 or next_pos < -1 or l_seq < 0 do
      {:error,
       Error.new(:corrupt, :alignment_core, "alignment core has a negative field", %{format: :bam})}
    else
      {:ok,
       %{
         ref_id: ref_id,
         pos: pos,
         l_read_name: l_read_name,
         mapq: mapq,
         bin: bin,
         n_cigar: n_cigar,
         flag: flag,
         l_seq: l_seq,
         next_ref_id: next_ref_id,
         next_pos: next_pos,
         tlen: tlen
       }}
    end
  end

  defp core(_binary) do
    {:error, Error.new(:corrupt, :alignment_core, "alignment core is truncated", %{format: :bam})}
  end

  defp sizes(fields, body, block_size, limits) do
    seq_bytes = div(fields.l_seq + 1, 2)
    need = fields.l_read_name + fields.n_cigar * 4 + seq_bytes + fields.l_seq

    cond do
      fields.l_read_name == 0 ->
        {:error, Error.new(:corrupt, :read_name, "read name length is zero", %{format: :bam})}

      fields.l_read_name > limits.max_read_name_bytes ->
        {:error,
         Error.new(:resource_limit, :read_name, "read name exceeds max_read_name_bytes", %{
           format: :bam
         })}

      fields.n_cigar > limits.max_cigar_ops ->
        {:error,
         Error.new(
           :resource_limit,
           :cigar_limit,
           "CIGAR operation count exceeds max_cigar_ops",
           %{format: :bam}
         )}

      need > byte_size(body) or @core + byte_size(body) != block_size ->
        {:error,
         Error.new(:corrupt, :block_size, "alignment lengths do not fit in block_size", %{
           format: :bam
         })}

      true ->
        :ok
    end
  end

  defp fields(fields, body, block_size, header, limits, mode) do
    name_bytes = fields.l_read_name
    cigar_bytes = fields.n_cigar * 4
    seq_bytes = div(fields.l_seq + 1, 2)
    qual_bytes = fields.l_seq

    <<name::binary-size(^name_bytes), cigar_bin::binary-size(^cigar_bytes),
      seq_raw::binary-size(^seq_bytes), quality::binary-size(^qual_bytes), aux::binary>> = body

    with {:ok, qname} <- split_name(name),
         {:ok, cigar, cigar_raw} <- decode_cigar(cigar_bin),
         :ok <- query_matches(cigar, fields.l_seq, mode),
         {:ok, sequence} <- Sequence.decode(seq_raw, fields.l_seq),
         {:ok, tags} <- Tag.decode(aux, limits, mode) do
      alignment =
        Alignment.put_end(%Alignment{
          qname: qname,
          flag: fields.flag,
          ref_id: fields.ref_id,
          reference: ref_name(header, fields.ref_id),
          pos: fields.pos,
          mapq: fields.mapq,
          bin: fields.bin,
          cigar: cigar,
          cigar_raw: cigar_raw,
          next_ref_id: fields.next_ref_id,
          next_reference: ref_name(header, fields.next_ref_id),
          next_pos: fields.next_pos,
          tlen: fields.tlen,
          sequence: sequence,
          sequence_raw: seq_raw,
          quality_raw: quality,
          tags: tags,
          block_size: block_size
        })

      {:ok, alignment}
    end
  end

  defp split_name(name) do
    size = byte_size(name) - 1

    case name do
      <<text::binary-size(^size), 0>> ->
        if :binary.match(text, <<0>>) == :nomatch do
          {:ok, text}
        else
          {:error,
           Error.new(:corrupt, :read_name, "read name contains an interior NUL", %{format: :bam})}
        end

      _ ->
        {:error,
         Error.new(:corrupt, :read_name, "read name is not NUL-terminated", %{format: :bam})}
    end
  end

  defp decode_cigar(binary), do: decode_cigar(binary, [], [])

  defp decode_cigar(<<>>, ops, raw), do: {:ok, Enum.reverse(ops), Enum.reverse(raw)}

  defp decode_cigar(<<word::little-unsigned-32, rest::binary>>, ops, raw) do
    case Cigar.decode_word(word) do
      {:ok, op} ->
        decode_cigar(rest, [op | ops], [word | raw])

      :error ->
        {:error,
         Error.new(:corrupt, :bad_cigar, "CIGAR operation code is not defined by SAMv1", %{
           format: :bam
         })}
    end
  end

  defp query_matches(cigar, length, _mode) when is_integer(length) do
    qlen = Cigar.query_length(cigar)

    if length == 0 or qlen == length do
      :ok
    else
      {:error,
       Error.new(
         :corrupt,
         :cigar_sequence_mismatch,
         "CIGAR query length does not match the sequence",
         %{
           format: :bam,
           cigar: qlen,
           sequence: length
         }
       )}
    end
  end

  defp query_matches(cigar, sequence, mode) when is_binary(sequence) do
    query_matches(cigar, byte_size(sequence), mode)
  end

  defp ref_name(nil, _id), do: nil
  defp ref_name(header, id), do: Header.ref_name(header, id)

  defp resolve_ref(_id, name, header) when is_binary(name) and name != "" do
    Header.ref_id(header, name)
  end

  defp resolve_ref(id, _name, _header) when is_integer(id), do: {:ok, id}

  defp resolve_ref(_id, nil, _header), do: {:ok, -1}

  defp read_name(name, _limits) when is_binary(name) and name != "" do
    if :binary.match(name, <<0>>) == :nomatch and byte_size(name) < 255 do
      {:ok, name <> <<0>>}
    else
      {:error,
       Error.new(:invalid_argument, :read_name, "read name contains NUL or exceeds 254 bytes", %{
         format: :bam
       })}
    end
  end

  defp read_name(_name, _limits) do
    {:error, Error.new(:invalid_argument, :read_name, "read name is empty", %{format: :bam})}
  end

  defp cigar_words(%Alignment{cigar_raw: raw, cigar: []}) when is_list(raw) and raw != [] do
    {:ok, raw}
  end

  defp cigar_words(%Alignment{cigar: cigar}) do
    Enum.reduce_while(cigar, {:ok, []}, fn op, {:ok, acc} ->
      case Cigar.encode_word(op) do
        {:ok, word} -> {:cont, {:ok, [word | acc]}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, words} -> {:ok, Enum.reverse(words)}
      error -> error
    end
  end

  defp sequence_bytes(%Alignment{sequence: "", sequence_raw: raw})
       when is_binary(raw) and raw != "" do
    {:ok, "", raw}
  end

  defp sequence_bytes(%Alignment{sequence: sequence, sequence_raw: raw})
       when sequence != "" and is_binary(raw) and raw != "" do
    {:ok, sequence, raw}
  end

  defp sequence_bytes(%Alignment{sequence: sequence}) do
    case Sequence.encode(sequence) do
      {:ok, raw} -> {:ok, sequence, raw}
      {:error, _} = error -> error
    end
  end

  defp quality_bytes(%Alignment{quality_raw: raw, sequence: sequence}, _length)
       when is_binary(raw) do
    cond do
      raw == "" and sequence == "" ->
        {:ok, ""}

      Quality.missing?(raw) and byte_size(raw) == byte_size(sequence) ->
        {:ok, raw}

      byte_size(raw) == byte_size(sequence) ->
        {:ok, raw}

      true ->
        {:error,
         Error.new(:corrupt, :bad_quality, "quality length does not match the sequence", %{
           format: :bam
         })}
    end
  end

  defp bin_field(%Alignment{pos: pos}, _sequence) when pos < 0, do: {:ok, 0}

  defp bin_field(%Alignment{pos: pos, flag: flag, cigar: cigar}, _sequence) do
    reference_length = if BAM.Flags.unmapped?(flag), do: 0, else: Cigar.reference_length(cigar)
    span = if reference_length == 0, do: 1, else: reference_length
    bin = Bin.bai_bin(pos, reference_length)

    if pos + span <= Bin.bai_max_pos() and bin <= 0xFFFF do
      {:ok, bin}
    else
      {:error,
       Error.new(
         :unsupported,
         :bin_range,
         "alignment ends past the 512 Mbp range of the BAM bin field",
         %{format: :bam}
       )}
    end
  end
end
