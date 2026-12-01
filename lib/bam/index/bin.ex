defmodule BAM.Index.Bin do
  @moduledoc """
  Bin numbers for BAI and CSI.

  BAI is the special case `min_shift = 14`, `depth = 5`. That scheme covers
  reference positions whose exclusive end is at most `2^29` (512 Mbp). The
  on-disk BAM record stores this BAI bin in a 16-bit field. CSI uses the
  same recurrence with a caller-chosen shift and depth, and it stores bin
  numbers in the index as 32-bit integers.

  Intervals are zero-based and half-open. The formulas are the ones in the
  CSI specification, which reduce to the SAM specification's `reg2bin` for
  the BAI parameters. A CIGAR that consumes no reference bases is given
  length 1 before the bin is chosen, matching the January 2021 SAM note and
  `bam_endpos`.
  """

  import Bitwise

  @bai_shift 14
  @bai_depth 5
  @bai_max_pos 1 <<< 29
  @bai_limit div((1 <<< ((@bai_depth + 1) * 3)) - 1, 7)
  @bai_meta @bai_limit + 1

  @doc """
  BAI `min_shift`.
  """
  @spec bai_shift() :: 14
  def bai_shift, do: @bai_shift

  @doc """
  BAI depth. The level of 16 kbp bins is 5, and level 0 is the single bin
  that spans the whole addressable range.
  """
  @spec bai_depth() :: 5
  def bai_depth, do: @bai_depth

  @doc """
  Largest exclusive end a BAI index can store, `2^29`.
  """
  @spec bai_max_pos() :: pos_integer()
  def bai_max_pos, do: @bai_max_pos

  @doc """
  Number of addressable BAI bins. Valid bin numbers are `0` until this
  value, exclusive.
  """
  @spec bai_bin_limit() :: pos_integer()
  def bai_bin_limit, do: @bai_limit

  @doc """
  Pseudo-bin used by HTSlib to store mapped and unmapped counts. For BAI
  this is 37450. Those chunks are metadata, not file ranges.
  """
  @spec bai_meta_bin() :: pos_integer()
  def bai_meta_bin, do: @bai_meta

  @doc """
  True when a reference of this length fits in a BAI index.

  Length `2^29` fits, because the exclusive end of a base at the last
  position is `2^29`. A longer reference needs CSI.
  """
  @spec bai_reference?(non_neg_integer()) :: boolean()
  def bai_reference?(length) when is_integer(length) and length >= 0 do
    length <= @bai_max_pos
  end

  @doc """
  Largest exclusive coordinate a CSI parameter pair can name.
  """
  @spec max_pos(non_neg_integer(), non_neg_integer()) :: pos_integer()
  def max_pos(min_shift, depth) when is_integer(min_shift) and is_integer(depth) and depth >= 0 do
    1 <<< (min_shift + depth * 3)
  end

  @doc """
  First bin number that is not a real bin for these parameters. The
  metadata pseudo-bin, when present, is `bin_limit + 1`.
  """
  @spec bin_limit(non_neg_integer(), non_neg_integer()) :: non_neg_integer()
  def bin_limit(_min_shift, depth) when is_integer(depth) and depth >= 0 do
    div((1 <<< ((depth + 1) * 3)) - 1, 7)
  end

  @doc """
  Metadata pseudo-bin number.
  """
  @spec meta_bin(non_neg_integer(), non_neg_integer()) :: non_neg_integer()
  def meta_bin(min_shift, depth), do: bin_limit(min_shift, depth) + 1

  @doc """
  Bin that contains the half-open interval `[beg, end)`.

  ## Examples

      iex> BAM.Index.Bin.reg2bin(0, 1, 14, 5)
      4681

      iex> BAM.Index.Bin.reg2bin(0, 16_385, 14, 5)
      585

      iex> BAM.Index.Bin.reg2bin(0, 536_870_912, 14, 5)
      0
  """
  @spec reg2bin(non_neg_integer(), pos_integer(), non_neg_integer(), non_neg_integer()) ::
          non_neg_integer()
  def reg2bin(beg, stop, min_shift, depth)
      when is_integer(beg) and is_integer(stop) and stop > beg and beg >= 0 and depth >= 0 do
    initial = div((1 <<< (depth * 3)) - 1, 7)
    step(beg, stop - 1, depth, min_shift, initial)
  end

  @doc """
  BAI bin for `[beg, end)`, after the zero-reference-consumption rule.

  `reference_length` is the number of reference bases the CIGAR consumes.
  Zero is treated as one.
  """
  @spec bai_bin(non_neg_integer(), non_neg_integer()) :: non_neg_integer()
  def bai_bin(pos, reference_length)
      when is_integer(pos) and pos >= 0 and is_integer(reference_length) and reference_length >= 0 do
    span = if reference_length == 0, do: 1, else: reference_length
    reg2bin(pos, pos + span, @bai_shift, @bai_depth)
  end

  @doc """
  Bin numbers that can overlap `[beg, end)`.

  The list follows the CSI `reg2bins` recurrence. Callers that already hold
  an index should intersect it with the bins that index actually contains.
  """
  @spec reg2bins(non_neg_integer(), pos_integer(), non_neg_integer(), non_neg_integer()) ::
          [non_neg_integer()]
  def reg2bins(beg, stop, min_shift, depth)
      when is_integer(beg) and is_integer(stop) and stop > beg and beg >= 0 and depth >= 0 do
    collect(beg, stop - 1, 0, min_shift + depth * 3, 0, depth, [])
  end

  @doc """
  First bin number at `level`. Level 0 starts at 0.
  """
  @spec first_bin(non_neg_integer()) :: non_neg_integer()
  def first_bin(level) when is_integer(level) and level >= 0 do
    div((1 <<< (3 * level)) - 1, 7)
  end

  defp step(beg, last, level, shift, total) when level > 0 do
    if bsr(beg, shift) == bsr(last, shift) do
      total + bsr(beg, shift)
    else
      level = level - 1
      step(beg, last, level, shift + 3, total - (1 <<< (level * 3)))
    end
  end

  defp step(_beg, _last, 0, _shift, _total), do: 0

  defp collect(beg, last, level, shift, total, depth, acc) when level <= depth do
    bin_beg = total + bsr(beg, shift)
    bin_end = total + bsr(last, shift)
    acc = add_bins(bin_beg, bin_end, acc)
    collect(beg, last, level + 1, shift - 3, total + (1 <<< (level * 3)), depth, acc)
  end

  defp collect(_beg, _last, _level, _shift, _total, _depth, acc), do: Enum.reverse(acc)

  @doc """
  True when the bin's interval overlaps `[beg, end)`.
  """
  @spec overlaps?(
          non_neg_integer(),
          non_neg_integer(),
          pos_integer(),
          non_neg_integer(),
          non_neg_integer()
        ) ::
          boolean()
  def overlaps?(bin, beg, stop, min_shift, depth) do
    {start, bin_stop} = interval(bin, min_shift, depth)
    start < stop and bin_stop > beg
  end

  @doc """
  Half-open reference interval covered by `bin`.
  """
  @spec interval(non_neg_integer(), non_neg_integer(), non_neg_integer()) ::
          {non_neg_integer(), non_neg_integer()}
  def interval(bin, min_shift, depth) do
    level = level_of(bin, depth)
    index = bin - first_bin(level)
    shift = min_shift + 3 * (depth - level)
    {index <<< shift, (index + 1) <<< shift}
  end

  defp level_of(bin, depth) do
    Enum.reduce_while(depth..0//-1, 0, fn level, _acc ->
      if bin >= first_bin(level), do: {:halt, level}, else: {:cont, 0}
    end)
  end

  defp add_bins(bin, last, acc) when bin > last, do: acc
  defp add_bins(bin, last, acc), do: add_bins(bin + 1, last, [bin | acc])
end
