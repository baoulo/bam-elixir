defmodule BAM.Quality do
  @moduledoc """
  Base qualities.

  BAM stores one byte per base. The byte is a Phred score, not the
  printable SAM character. A score of 0xFF in every byte means the
  qualities are missing, which SAM writes as `*`.

  SAM text can represent scores 0 through 93, because the stored character
  is `score + 33` and must fall in the printable range `!` through `~`.
  A BAM file may contain a higher score. Formatting such a record as SAM
  returns an error so the score is not silently clamped. The raw bytes stay
  on the alignment either way.
  """

  @doc """
  True when every byte is 0xFF, including the empty binary.
  """
  @spec missing?(binary()) :: boolean()
  def missing?(<<>>), do: true
  def missing?(<<0xFF, rest::binary>>), do: missing?(rest)
  def missing?(<<_byte, _rest::binary>>), do: false

  @doc """
  Formats raw BAM qualities as a SAM QUAL field.
  """
  @spec to_sam(binary()) :: {:ok, binary()} | {:error, BAM.Error.t()}
  def to_sam(raw) when is_binary(raw) do
    if missing?(raw) do
      {:ok, "*"}
    else
      encode_printable(raw, [])
    end
  end

  @doc """
  Parses a SAM QUAL field into raw BAM bytes.

  `*` becomes an empty marker. Callers that know `l_seq` expand `*` to
  `l_seq` bytes of 0xFF. A parsed string here is the scores themselves.
  """
  @spec from_sam(binary()) :: {:ok, :missing | binary()} | {:error, BAM.Error.t()}
  def from_sam("*"), do: {:ok, :missing}

  def from_sam(text) when is_binary(text) and text != "" do
    decode_printable(text, [])
  end

  def from_sam(_text) do
    {:error, BAM.Error.new(:corrupt, :bad_quality, "QUAL field is empty", %{format: :sam})}
  end

  @doc """
  Expands a missing QUAL into `length` bytes of 0xFF.
  """
  @spec missing_bytes(non_neg_integer()) :: binary()
  def missing_bytes(length) when is_integer(length) and length >= 0 do
    :binary.copy(<<0xFF>>, length)
  end

  defp encode_printable(<<>>, acc), do: {:ok, IO.iodata_to_binary(Enum.reverse(acc))}

  defp encode_printable(<<score, rest::binary>>, acc) when score <= 93 do
    encode_printable(rest, [score + 33 | acc])
  end

  defp encode_printable(<<score, _rest::binary>>, _acc) do
    {:error,
     BAM.Error.new(
       :unsupported,
       :quality_out_of_sam_range,
       "Phred score #{score} is outside the SAM printable range 0..93",
       %{format: :sam, score: score}
     )}
  end

  defp decode_printable(<<>>, acc), do: {:ok, IO.iodata_to_binary(Enum.reverse(acc))}

  defp decode_printable(<<char, rest::binary>>, acc) when char >= 33 and char <= 126 do
    decode_printable(rest, [char - 33 | acc])
  end

  defp decode_printable(<<char, _rest::binary>>, _acc) do
    {:error,
     BAM.Error.new(:corrupt, :bad_quality, "QUAL character #{char} is outside !..~", %{
       format: :sam
     })}
  end
end
