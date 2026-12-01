defmodule BAM.Index do
  @moduledoc """
  In-memory BAI or CSI index.

  Each reference has a map of bin numbers to chunks. A chunk is a half-open
  range of virtual offsets. The pseudo-bin that stores mapped and unmapped
  counts is kept on `:meta` and is not used as a seek range. BAI references
  also carry a linear index. An entry of `nil` in that list means the
  all-ones sentinel: no alignment has been observed in that 16 kbp window.

  `min_shift` and `depth` are 14 and 5 for BAI. CSI records the pair it was
  built with. A reference whose length is greater than `2^29` does not fit
  in BAI.
  """

  alias BAM.Index.Bin

  defstruct [:format, :min_shift, :depth, :aux, references: [], n_no_coor: 0]

  @type chunk :: %{beg: non_neg_integer(), end: non_neg_integer()}
  @type meta :: %{
          beg: non_neg_integer() | nil,
          end: non_neg_integer() | nil,
          mapped: non_neg_integer(),
          unmapped: non_neg_integer()
        }
  @type ref_entry :: %{
          bins: %{
            optional(non_neg_integer()) => %{loff: non_neg_integer() | nil, chunks: [chunk()]}
          },
          linear: [non_neg_integer() | nil],
          meta: meta() | nil
        }
  @type t :: %__MODULE__{
          format: :bai | :csi,
          min_shift: non_neg_integer(),
          depth: non_neg_integer(),
          aux: binary(),
          references: [ref_entry()],
          n_no_coor: non_neg_integer()
        }

  @doc """
  Chunks of `reference` that can overlap the half-open interval `[start, stop)`.
  """
  @spec chunks(t(), non_neg_integer(), non_neg_integer(), non_neg_integer()) ::
          {:ok, [chunk()]} | {:error, BAM.Error.t()}
  def chunks(%__MODULE__{} = index, ref_id, start, stop)
      when is_integer(ref_id) and is_integer(start) and is_integer(stop) and start >= 0 and
             stop >= start do
    if start == stop do
      {:ok, []}
    else
      case Enum.at(index.references, ref_id) do
        nil ->
          {:ok, []}

        reference ->
          bins = candidate_bins(index, reference, start, stop)

          chunks =
            bins
            |> Enum.flat_map(fn bin ->
              case reference.bins do
                %{^bin => %{chunks: chunks}} -> chunks
                _ -> []
              end
            end)
            |> merge()

          {:ok, chunks}
      end
    end
  end

  def chunks(_index, _ref_id, start, stop) do
    {:error,
     BAM.Error.invalid_argument(:region, "region bounds must satisfy 0 <= start <= stop", %{
       start: inspect(start),
       stop: inspect(stop)
     })}
  end

  @doc """
  True when this index can address a reference of `length` bases.
  """
  @spec covers?(t(), non_neg_integer()) :: boolean()
  def covers?(%__MODULE__{format: :bai}, length) when is_integer(length) and length >= 0 do
    Bin.bai_reference?(length)
  end

  def covers?(%__MODULE__{} = index, length) when is_integer(length) and length >= 0 do
    length <= Bin.max_pos(index.min_shift, index.depth)
  end

  defp candidate_bins(index, reference, start, stop) do
    estimated = estimate(start, stop, index.min_shift, index.depth)
    present = map_size(reference.bins)

    bins =
      if estimated > 50_000 or (present > 0 and estimated > present * 4) do
        Enum.filter(Map.keys(reference.bins), fn bin ->
          Bin.overlaps?(bin, start, stop, index.min_shift, index.depth)
        end)
      else
        Bin.reg2bins(start, stop, index.min_shift, index.depth)
      end

    meta = Bin.meta_bin(index.min_shift, index.depth)
    Enum.reject(bins, &(&1 == meta))
  end

  defp estimate(start, stop, min_shift, depth) do
    last = stop - 1
    shift = min_shift + depth * 3

    Enum.reduce(0..depth, {0, shift}, fn _level, {count, shift} ->
      count = count + (Bitwise.bsr(last, shift) - Bitwise.bsr(start, shift) + 1)
      {count, shift - 3}
    end)
    |> elem(0)
  end

  defp merge(chunks) do
    chunks
    |> Enum.sort_by(& &1.beg)
    |> Enum.reduce([], fn
      %{beg: beg, end: ending}, [] when ending > beg ->
        [%{beg: beg, end: ending}]

      %{beg: beg, end: ending}, [%{beg: prev_beg, end: prev_end} | rest] = acc ->
        cond do
          ending <= beg -> acc
          beg <= prev_end -> [%{beg: prev_beg, end: max(prev_end, ending)} | rest]
          true -> [%{beg: beg, end: ending} | acc]
        end
    end)
    |> Enum.reverse()
  end
end
