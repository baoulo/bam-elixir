defmodule BAM.Sequence do
  @moduledoc """
  Packed BAM sequence codec.

  Each base is a nibble. The high nibble of a byte is the earlier base.
  The alphabet, in nibble order, is `=ACMGRSVTWYHKDBN`. A sequence whose
  length is odd stores a zero in the final low nibble.

  The decoded value is an uppercase binary. Encoding accepts the same
  alphabet in either case. Any other byte is rejected. The packed form is
  kept on the alignment so a round trip does not have to repack.
  """

  @alphabet "=ACMGRSVTWYHKDBN"
  @chars String.to_charlist(@alphabet)

  @encode Enum.into(Enum.with_index(@chars), %{}, fn {char, index} -> {char, index} end)
  @encode_lower Enum.into(@encode, %{}, fn {char, index} ->
                  if char in ?A..?Z, do: {char + 32, index}, else: {char, index}
                end)
  @table Map.merge(@encode, @encode_lower)

  @doc """
  The 16 codes in nibble order.
  """
  @spec alphabet() :: String.t()
  def alphabet, do: @alphabet

  @doc """
  Decodes `byte_size` bytes of packed sequence into `length` bases.

  ## Examples

      iex> BAM.Sequence.decode(<<0x12, 0x40>>, 3)
      {:ok, "ACG"}
  """
  @spec decode(binary(), non_neg_integer()) :: {:ok, binary()} | {:error, BAM.Error.t()}
  def decode(packed, length)
      when is_binary(packed) and is_integer(length) and length >= 0 do
    expected = div(length + 1, 2)

    if byte_size(packed) == expected do
      {:ok, unpack(packed, length, [])}
    else
      {:error,
       BAM.Error.new(:corrupt, :bad_sequence, "packed sequence length does not match l_seq", %{
         format: :bam,
         expected_bytes: expected,
         actual_bytes: byte_size(packed)
       })}
    end
  end

  @doc """
  Packs a base string. An empty string packs to an empty binary, which is
  how BAM stores a missing sequence (`*`).

  ## Examples

      iex> BAM.Sequence.encode("ACG")
      {:ok, <<0x12, 0x40>>}
  """
  @spec encode(binary()) :: {:ok, binary()} | {:error, BAM.Error.t()}
  def encode(sequence) when is_binary(sequence) do
    pack(sequence, nil, [])
  end

  defp unpack(_packed, 0, acc), do: IO.iodata_to_binary(Enum.reverse(acc))

  defp unpack(<<byte, rest::binary>>, length, acc) when length >= 2 do
    hi = bsr4(byte)
    lo = band4(byte)
    unpack(rest, length - 2, [Enum.at(@chars, lo), Enum.at(@chars, hi) | acc])
  end

  defp unpack(<<byte, _rest::binary>>, 1, acc) do
    hi = bsr4(byte)
    IO.iodata_to_binary(Enum.reverse([Enum.at(@chars, hi) | acc]))
  end

  defp pack(<<>>, nil, acc), do: {:ok, IO.iodata_to_binary(Enum.reverse(acc))}

  defp pack(<<>>, hi, acc) do
    {:ok, IO.iodata_to_binary(Enum.reverse([bsl4(hi) | acc]))}
  end

  defp pack(<<char, rest::binary>>, nil, acc) do
    case Map.fetch(@table, char) do
      {:ok, code} -> pack(rest, code, acc)
      :error -> bad_base(char)
    end
  end

  defp pack(<<char, rest::binary>>, hi, acc) do
    case Map.fetch(@table, char) do
      {:ok, code} -> pack(rest, nil, [bor4(bsl4(hi), code) | acc])
      :error -> bad_base(char)
    end
  end

  defp bad_base(char) do
    {:error,
     BAM.Error.new(:corrupt, :bad_sequence, "sequence base is outside =ACMGRSVTWYHKDBN", %{
       format: :bam,
       base: char
     })}
  end

  defp bsr4(byte), do: Bitwise.bsr(byte, 4)
  defp band4(byte), do: Bitwise.band(byte, 0xF)
  defp bsl4(value), do: Bitwise.bsl(value, 4)
  defp bor4(left, right), do: Bitwise.bor(left, right)
end
