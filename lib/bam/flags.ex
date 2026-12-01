defmodule BAM.Flags do
  @moduledoc """
  SAM flag bits.

  The integer stored on a record is the value from the file. Decoding names
  the twelve bits defined by SAMv1 and reports any other bits in
  `:unknown_bits` so a round trip can write them back. Names here are atoms
  owned by this module. They are not derived by interning file text.

  | Bit | Name | Meaning |
  | --- | --- | --- |
  | 0x1 | `:paired` | template has more than one segment |
  | 0x2 | `:proper_pair` | each segment is properly aligned |
  | 0x4 | `:unmapped` | segment is unmapped |
  | 0x8 | `:mate_unmapped` | next segment is unmapped |
  | 0x10 | `:reverse` | sequence is reverse complemented |
  | 0x20 | `:mate_reverse` | next segment is reverse complemented |
  | 0x40 | `:read1` | first segment |
  | 0x80 | `:read2` | last segment |
  | 0x100 | `:secondary` | secondary alignment |
  | 0x200 | `:qc_fail` | not passing filters |
  | 0x400 | `:duplicate` | PCR or optical duplicate |
  | 0x800 | `:supplementary` | supplementary alignment |
  """

  import Bitwise

  @bits [
    paired: 0x1,
    proper_pair: 0x2,
    unmapped: 0x4,
    mate_unmapped: 0x8,
    reverse: 0x10,
    mate_reverse: 0x20,
    read1: 0x40,
    read2: 0x80,
    secondary: 0x100,
    qc_fail: 0x200,
    duplicate: 0x400,
    supplementary: 0x800
  ]

  @known Enum.reduce(@bits, 0, fn {_name, bit}, acc -> bor(acc, bit) end)

  @type name ::
          :paired
          | :proper_pair
          | :unmapped
          | :mate_unmapped
          | :reverse
          | :mate_reverse
          | :read1
          | :read2
          | :secondary
          | :qc_fail
          | :duplicate
          | :supplementary

  @type decoded :: %{flag: non_neg_integer(), set: [name()], unknown_bits: non_neg_integer()}

  @doc """
  The twelve defined bits, from low to high.
  """
  @spec bits() :: [{name(), non_neg_integer()}]
  def bits, do: @bits

  @doc """
  Splits a flag integer into known names and leftover bits.

  ## Examples

      iex> BAM.Flags.decode(0x63).set
      [:paired, :proper_pair, :mate_reverse, :read1]

      iex> decoded = BAM.Flags.decode(0x1000)
      iex> {decoded.set, decoded.unknown_bits}
      {[], 0x1000}
  """
  @spec decode(non_neg_integer()) :: decoded()
  def decode(flag) when is_integer(flag) and flag >= 0 and flag <= 0xFFFF do
    set = for {name, bit} <- @bits, band(flag, bit) != 0, do: name
    %{flag: flag, set: set, unknown_bits: band(flag, bnot(@known))}
  end

  @doc """
  True when `name` is set on `flag`.
  """
  @spec set?(non_neg_integer(), name()) :: boolean()
  def set?(flag, name) when is_integer(flag) and flag >= 0 do
    case bit(name) do
      nil -> false
      value -> band(flag, value) != 0
    end
  end

  @doc """
  True when the segment-unmapped bit is set.
  """
  @spec unmapped?(non_neg_integer()) :: boolean()
  def unmapped?(flag), do: set?(flag, :unmapped)

  @doc """
  Builds a flag from names, an integer, or a mix of both.

  An integer contributes its bits directly, including bits this module does
  not name.

  ## Examples

      iex> BAM.Flags.encode([:paired, :read1])
      {:ok, 0x41}

      iex> BAM.Flags.encode([:paired, 0x1000])
      {:ok, 0x1001}
  """
  @spec encode([name() | non_neg_integer()] | non_neg_integer()) ::
          {:ok, non_neg_integer()} | {:error, BAM.Error.t()}
  def encode(flag) when is_integer(flag) and flag >= 0 and flag <= 0xFFFF, do: {:ok, flag}

  def encode(flag) when is_integer(flag) do
    {:error,
     BAM.Error.invalid_argument(:flag, "flag must fit in an unsigned 16-bit integer", %{
       value: flag
     })}
  end

  def encode(names) when is_list(names) do
    Enum.reduce_while(names, {:ok, 0}, fn item, {:ok, acc} ->
      case item_bit(item) do
        {:ok, bit} -> {:cont, {:ok, bor(acc, bit)}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  @doc """
  Integer for one defined name, or `nil` when the name is not a SAM flag.
  """
  @spec bit(name()) :: non_neg_integer() | nil
  def bit(name) do
    case List.keyfind(@bits, name, 0) do
      {_name, value} -> value
      nil -> nil
    end
  end

  defp item_bit(name) when is_atom(name) do
    case bit(name) do
      nil ->
        {:error, BAM.Error.invalid_argument(:flag, "unknown flag #{inspect(name)}", %{})}

      value ->
        {:ok, value}
    end
  end

  defp item_bit(value) when is_integer(value) and value >= 0 and value <= 0xFFFF, do: {:ok, value}

  defp item_bit(value) do
    {:error,
     BAM.Error.invalid_argument(:flag, "flag component #{inspect(value)} is not usable", %{})}
  end
end
