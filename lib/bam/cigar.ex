defmodule BAM.Cigar do
  @moduledoc """
  CIGAR operations.

  On disk, each BAM operation is a 32-bit little-endian word. The low 4 bits
  are the operation code and the high 28 bits are the length. This module
  keeps both the word (`cigar_raw` on an alignment) and the pair
  `{op, length}` where `op` is one of the nine characters defined by SAMv1:

  | Code | Op | Consumes query | Consumes reference |
  | --- | --- | --- | --- |
  | 0 | M | yes | yes |
  | 1 | I | yes | no |
  | 2 | D | no | yes |
  | 3 | N | no | yes |
  | 4 | S | yes | no |
  | 5 | H | no | no |
  | 6 | P | no | no |
  | 7 | = | yes | yes |
  | 8 | X | yes | yes |

  `H` and `P` do not appear in the SEQ field. Query length is
  `M + I + S + = + X`. Reference length is `M + D + N + = + X`.
  An empty operation list is the SAM sentinel `*`.
  """

  import Bitwise

  @ops %{
    0 => "M",
    1 => "I",
    2 => "D",
    3 => "N",
    4 => "S",
    5 => "H",
    6 => "P",
    7 => "=",
    8 => "X"
  }

  @codes Map.new(@ops, fn {code, op} -> {op, code} end)
  @ref_ops MapSet.new(["M", "D", "N", "=", "X"])
  @query_ops MapSet.new(["M", "I", "S", "=", "X"])
  @max_len (1 <<< 28) - 1

  @type op :: String.t()
  @type operation :: {op(), non_neg_integer()}

  @doc """
  Operation character for a BAM code, or `nil`.
  """
  @spec op(non_neg_integer()) :: op() | nil
  def op(code) when is_integer(code), do: Map.get(@ops, code)

  @doc """
  Decodes one BAM word.

  ## Examples

      iex> BAM.Cigar.decode_word(0xA0)
      {:ok, {"M", 10}}

      iex> BAM.Cigar.decode_word(0xF)
      :error
  """
  @spec decode_word(non_neg_integer()) :: {:ok, operation()} | :error
  def decode_word(word) when is_integer(word) and word >= 0 and word <= 0xFFFFFFFF do
    code = band(word, 0xF)
    len = bsr(word, 4)

    case Map.fetch(@ops, code) do
      {:ok, op} -> {:ok, {op, len}}
      :error -> :error
    end
  end

  def decode_word(_word), do: :error

  @doc """
  Encodes one operation as a BAM word.

  ## Examples

      iex> BAM.Cigar.encode_word({"M", 10})
      {:ok, 0xA0}
  """
  @spec encode_word(operation()) :: {:ok, non_neg_integer()} | {:error, BAM.Error.t()}
  def encode_word({op, len})
      when is_binary(op) and is_integer(len) and len >= 0 and len <= @max_len do
    case Map.fetch(@codes, op) do
      {:ok, code} ->
        {:ok, bor(bsl(len, 4), code)}

      :error ->
        {:error,
         BAM.Error.new(:corrupt, :bad_cigar, "unknown CIGAR operation #{op}", %{format: :bam})}
    end
  end

  def encode_word({_op, len}) when is_integer(len) and len > @max_len do
    {:error,
     BAM.Error.new(:corrupt, :bad_cigar, "CIGAR length does not fit in 28 bits", %{format: :bam})}
  end

  def encode_word(_other) do
    {:error,
     BAM.Error.new(:corrupt, :bad_cigar, "CIGAR operation is not a length and an operator", %{
       format: :bam
     })}
  end

  @doc """
  Reference bases consumed by the operations.
  """
  @spec reference_length([operation()]) :: non_neg_integer()
  def reference_length(ops) when is_list(ops) do
    Enum.reduce(ops, 0, fn {op, len}, acc ->
      if MapSet.member?(@ref_ops, op), do: acc + len, else: acc
    end)
  end

  @doc """
  Query bases consumed by the operations. Hard clipping and padding are excluded.
  """
  @spec query_length([operation()]) :: non_neg_integer()
  def query_length(ops) when is_list(ops) do
    Enum.reduce(ops, 0, fn {op, len}, acc ->
      if MapSet.member?(@query_ops, op), do: acc + len, else: acc
    end)
  end

  @doc """
  Parses a SAM CIGAR string. `*` is an empty list.

  ## Examples

      iex> BAM.Cigar.parse("8M2I4M")
      {:ok, [{"M", 8}, {"I", 2}, {"M", 4}]}

      iex> BAM.Cigar.parse("*")
      {:ok, []}
  """
  @spec parse(String.t()) :: {:ok, [operation()]} | {:error, BAM.Error.t()}
  def parse("*"), do: {:ok, []}

  def parse(text) when is_binary(text) and text != "" do
    parse_ops(text, [])
  end

  def parse(_text) do
    {:error, BAM.Error.new(:corrupt, :bad_cigar, "CIGAR string is empty", %{format: :sam})}
  end

  @doc """
  Formats operations as a SAM CIGAR string. An empty list is `*`.

  ## Examples

      iex> BAM.Cigar.format([{"M", 8}, {"D", 2}])
      "8M2D"
  """
  @spec format([operation()]) :: String.t()
  def format([]), do: "*"

  def format(ops) when is_list(ops) do
    Enum.map_join(ops, fn {op, len} -> Integer.to_string(len) <> op end)
  end

  defp parse_ops(<<>>, acc), do: {:ok, Enum.reverse(acc)}

  defp parse_ops(text, acc) do
    case take_digits(text, 0, 0) do
      {:ok, len, rest} ->
        case rest do
          <<op, rest::binary>> when op in ~c"MIDNSHP=X" ->
            parse_ops(rest, [{<<op>>, len} | acc])

          _ ->
            {:error,
             BAM.Error.new(:corrupt, :bad_cigar, "CIGAR string has an unknown operator", %{
               format: :sam
             })}
        end

      :error ->
        {:error,
         BAM.Error.new(:corrupt, :bad_cigar, "CIGAR string is not length/operator pairs", %{
           format: :sam
         })}
    end
  end

  defp take_digits(<<digit, rest::binary>>, acc, count) when digit in ?0..?9 do
    take_digits(rest, acc * 10 + (digit - ?0), count + 1)
  end

  defp take_digits(rest, acc, count) when count > 0 and acc <= @max_len, do: {:ok, acc, rest}
  defp take_digits(_rest, acc, count) when count > 0 and acc > @max_len, do: :error
  defp take_digits(_rest, _acc, 0), do: :error
end
