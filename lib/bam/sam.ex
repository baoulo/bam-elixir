defmodule BAM.SAM do
  @moduledoc """
  SAM text bridge.

  SAM positions are one-based. A `POS` of zero and a `RNAME` of `*` both mean
  the segment has no reference coordinate; the BAM record stores `-1`. A
  region such as `chr1:1-100` is one-based and inclusive. This module converts
  it to the zero-based half-open interval `{start: 0, stop: 100}` used by
  `BAM.read/2`.

  `chr1:1000` means "from base 1000 through the end of the reference", which
  is how `samtools view` reads a single coordinate. A name that contains a
  colon is left intact when the text after the colon is not a coordinate.
  """

  alias BAM.Alignment
  alias BAM.Cigar
  alias BAM.Error
  alias BAM.Header
  alias BAM.Quality
  alias BAM.Tag

  @type region :: %{
          reference: binary(),
          start: non_neg_integer(),
          stop: non_neg_integer() | :end
        }

  @doc """
  Parses a SAM region.

  ## Examples

      iex> BAM.SAM.region("chr1:1-100")
      {:ok, %{reference: "chr1", start: 0, stop: 100}}

      iex> BAM.SAM.region("chr1:1000")
      {:ok, %{reference: "chr1", start: 999, stop: :end}}

      iex> BAM.SAM.region("chr1")
      {:ok, %{reference: "chr1", start: 0, stop: :end}}
  """
  @spec region(binary()) :: {:ok, region()} | {:error, Error.t()}
  def region(spec) when is_binary(spec) and spec != "" do
    case String.split(spec, ":", parts: 2) do
      [name] ->
        {:ok, %{reference: name, start: 0, stop: :end}}

      [name, range] ->
        case parse_range(range) do
          {:ok, start, stop} -> {:ok, %{reference: name, start: start, stop: stop}}
          :not_range -> {:ok, %{reference: spec, start: 0, stop: :end}}
          {:error, _} = error -> error
        end
    end
  end

  def region(_spec) do
    {:error,
     Error.invalid_argument(:region, "region must be a non-empty string", %{format: :sam})}
  end

  @doc """
  Parses a complete SAM document into a header and a list of alignments.
  """
  @spec parse(binary(), keyword()) :: {:ok, Header.t(), [Alignment.t()]} | {:error, Error.t()}
  def parse(text, opts \\ []) when is_binary(text) do
    mode = Keyword.get(opts, :mode, :strict)
    {header_lines, body} = split_header(text)

    with {:ok, header} <- header_from_lines(header_lines, mode),
         {:ok, records} <-
           parse_body(body, header, mode, header_lines |> length() |> Kernel.+(1), []) do
      {:ok, header, Enum.reverse(records)}
    end
  end

  @doc """
  Parses one alignment line. `line_number` is recorded on errors.
  """
  @spec parse_alignment(binary(), Header.t(), keyword()) ::
          {:ok, Alignment.t()} | {:error, Error.t()}
  def parse_alignment(line, header, opts \\ []) do
    mode = Keyword.get(opts, :mode, :strict)
    number = Keyword.get(opts, :line, nil)
    fields = String.split(line, "\t")

    if length(fields) < 11 do
      {:error, line_error("alignment line has fewer than 11 fields", number)}
    else
      [qname, flag, rname, pos, mapq, cigar, rnext, pnext, tlen, seq, qual | tags] = fields

      with {:ok, flag} <- parse_int(flag, :flag, number),
           {:ok, pos} <- parse_int(pos, :pos, number),
           {:ok, mapq} <- parse_int(mapq, :mapq, number),
           {:ok, pnext} <- parse_int(pnext, :pnext, number),
           {:ok, tlen} <- parse_int(tlen, :tlen, number),
           {:ok, cigar} <- Cigar.parse(cigar),
           {:ok, sequence} <- sequence(seq),
           {:ok, quality} <- qualities(qual, sequence),
           {:ok, parsed_tags} <- parse_tags(tags, number),
           {:ok, ref_id, bam_pos} <- place(rname, pos, header),
           {:ok, next_ref, next_pos} <- mate(rnext, pnext, rname, header) do
        if mode == :strict and (mapq < 0 or mapq > 255 or flag < 0 or flag > 0xFFFF) do
          {:error, line_error("FLAG or MAPQ is outside its SAM range", number)}
        else
          {:ok,
           Alignment.put_end(%Alignment{
             qname: qname,
             flag: flag,
             ref_id: ref_id,
             reference: if(ref_id < 0, do: nil, else: rname),
             pos: bam_pos,
             mapq: mapq,
             cigar: cigar,
             next_ref_id: next_ref,
             next_reference: mate_name(next_ref, rnext, rname, header),
             next_pos: next_pos,
             tlen: tlen,
             sequence: sequence,
             quality_raw: quality,
             tags: parsed_tags
           })}
        end
      end
    end
  end

  @doc """
  Formats a header and alignments as SAM text.
  """
  @spec format(Header.t(), Enumerable.t()) :: {:ok, binary()} | {:error, Error.t()}
  def format(%Header{} = header, records) do
    with {:ok, lines} <- format_records(records, header, []) do
      text = Header.format_text(header)
      body = Enum.map_join(lines, "\n", & &1)
      joined = if body == "", do: text, else: text <> body <> "\n"
      {:ok, joined}
    end
  end

  @doc """
  Formats one alignment as a SAM line without a newline.
  """
  @spec format_alignment(Alignment.t(), Header.t()) :: {:ok, binary()} | {:error, Error.t()}
  def format_alignment(%Alignment{} = alignment, %Header{} = header) do
    with {:ok, qual} <- Quality.to_sam(alignment.quality_raw),
         {:ok, tags} <- format_tags(alignment.tags) do
      rname = name_or_star(alignment.reference, alignment.ref_id, header)
      rnext = next_name(alignment, rname, header)
      pos = if alignment.pos < 0, do: 0, else: alignment.pos + 1
      pnext = if alignment.next_pos < 0, do: 0, else: alignment.next_pos + 1
      seq = if alignment.sequence == "", do: "*", else: alignment.sequence

      fields = [
        alignment.qname,
        Integer.to_string(alignment.flag),
        rname,
        Integer.to_string(pos),
        Integer.to_string(alignment.mapq),
        Cigar.format(alignment.cigar),
        rnext,
        Integer.to_string(pnext),
        Integer.to_string(alignment.tlen),
        seq,
        qual
        | tags
      ]

      {:ok, Enum.join(fields, "\t")}
    end
  end

  defp parse_range(range) do
    case String.split(range, "-", parts: 2) do
      [one] ->
        case positive(one) do
          {:ok, value} -> {:ok, value - 1, :end}
          :error -> :not_range
        end

      [left, right] ->
        with {:ok, start} <- positive(left),
             {:ok, stop} <- positive(right),
             true <- stop >= start do
          {:ok, start - 1, stop}
        else
          false ->
            {:error,
             Error.invalid_argument(:region, "region end is before its start", %{format: :sam})}

          :error ->
            :not_range
        end
    end
  end

  defp positive(text) do
    case Integer.parse(text) do
      {value, ""} when value > 0 -> {:ok, value}
      _ -> :error
    end
  end

  defp split_header(text) do
    lines = String.split(text, "\n")

    {header, body} =
      Enum.split_while(lines, fn line ->
        line == "" or String.starts_with?(line, "@")
      end)

    {Enum.reject(header, &(&1 == "")), Enum.reject(body, &(&1 == ""))}
  end

  defp header_from_lines([], mode) do
    Header.parse_text("", mode)
  end

  defp header_from_lines(lines, mode) do
    text = Enum.join(lines, "\n") <> "\n"

    with {:ok, header} <- Header.parse_text(text, mode) do
      references =
        for %{type: "SQ", fields: fields} <- header.lines do
          name = field(fields, "SN")
          length = field(fields, "LN")

          with true <- is_binary(name),
               {value, ""} <- Integer.parse(length || ""),
               true <- value >= 0 do
            %{name: name, length: value}
          else
            _ -> nil
          end
        end

      if Enum.any?(references, &is_nil/1) and mode == :strict do
        {:error,
         Error.new(:corrupt, :header_line, "@SQ line is missing a usable SN or LN", %{
           format: :sam
         })}
      else
        references = Enum.reject(references, &is_nil/1)

        {:ok,
         %{
           header
           | references: references,
             name_index: Map.new(Enum.with_index(references), fn {ref, id} -> {ref.name, id} end)
         }}
      end
    end
  end

  defp field(fields, key) do
    case List.keyfind(fields, key, 0) do
      {^key, value} -> value
      nil -> nil
    end
  end

  defp parse_body([], _header, _mode, _number, acc), do: {:ok, acc}

  defp parse_body([line | rest], header, mode, number, acc) do
    case parse_alignment(line, header, mode: mode, line: number) do
      {:ok, alignment} -> parse_body(rest, header, mode, number + 1, [alignment | acc])
      {:error, _} = error -> error
    end
  end

  defp parse_int(text, field, number) do
    case Integer.parse(text) do
      {value, ""} ->
        {:ok, value}

      _ ->
        {:error, line_error("#{field} is not an integer", number)}
    end
  end

  defp sequence("*"), do: {:ok, ""}
  defp sequence(text), do: {:ok, text}

  defp qualities("*", sequence), do: {:ok, Quality.missing_bytes(byte_size(sequence))}

  defp qualities(text, sequence) do
    with {:ok, raw} <- Quality.from_sam(text) do
      if is_binary(raw) and byte_size(raw) == byte_size(sequence) do
        {:ok, raw}
      else
        {:error,
         Error.new(:corrupt, :bad_quality, "QUAL length does not match SEQ", %{format: :sam})}
      end
    end
  end

  defp parse_tags(tags, number) do
    Enum.reduce_while(tags, {:ok, []}, fn tag, {:ok, acc} ->
      case Tag.parse_sam(tag) do
        {:ok, parsed} ->
          {:cont, {:ok, [parsed | acc]}}

        {:error, error} ->
          {:halt, {:error, %{error | context: Map.put(error.context, :line, number)}}}
      end
    end)
    |> case do
      {:ok, list} -> {:ok, Enum.reverse(list)}
      other -> other
    end
  end

  defp place("*", _pos, _header), do: {:ok, -1, -1}

  defp place(rname, pos, header) do
    with {:ok, ref_id} <- Header.ref_id(header, rname) do
      bam_pos = if pos == 0, do: -1, else: pos - 1
      {:ok, ref_id, bam_pos}
    end
  end

  defp mate("*", _pnext, _rname, _header), do: {:ok, -1, -1}

  defp mate("=", pnext, rname, header) do
    mate(rname, pnext, rname, header)
  end

  defp mate(rnext, pnext, _rname, header) do
    with {:ok, ref_id} <- Header.ref_id(header, rnext) do
      next_pos = if pnext == 0, do: -1, else: pnext - 1
      {:ok, ref_id, next_pos}
    end
  end

  defp mate_name(-1, _rnext, _rname, _header), do: nil
  defp mate_name(_id, "=", rname, _header), do: rname
  defp mate_name(id, _rnext, _rname, header), do: Header.ref_name(header, id)

  defp format_records(records, header, _acc) do
    Enum.reduce_while(records, {:ok, []}, fn record, {:ok, acc} ->
      case format_alignment(record, header) do
        {:ok, line} -> {:cont, {:ok, [line | acc]}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, lines} -> {:ok, Enum.reverse(lines)}
      error -> error
    end
  end

  defp format_tags(tags) do
    Enum.reduce_while(tags, {:ok, []}, fn tag, {:ok, acc} ->
      case Tag.format_sam(tag) do
        {:ok, text} -> {:cont, {:ok, [text | acc]}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, list} -> {:ok, Enum.reverse(list)}
      error -> error
    end
  end

  defp name_or_star(_reference, id, _header) when id < 0, do: "*"
  defp name_or_star(name, _id, _header) when is_binary(name), do: name
  defp name_or_star(_name, id, header), do: Header.ref_name(header, id) || "*"

  defp next_name(%Alignment{next_ref_id: id}, _rname, _header) when id < 0, do: "*"

  defp next_name(%Alignment{next_ref_id: id, ref_id: id, next_reference: next}, rname, _header) do
    if next == rname or next == nil, do: "=", else: next
  end

  defp next_name(%Alignment{next_reference: name}, _rname, _header) when is_binary(name), do: name

  defp next_name(%Alignment{next_ref_id: id}, _rname, header) do
    Header.ref_name(header, id) || "*"
  end

  defp line_error(message, nil), do: Error.new(:corrupt, :sam_line, message, %{format: :sam})

  defp line_error(message, number) do
    Error.new(:corrupt, :sam_line, "line #{number}: #{message}", %{format: :sam, line: number})
  end
end
