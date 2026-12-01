defmodule BAM.Index.Builder do
  @moduledoc """
  Builds a BAI or CSI binning index while a BAM file is written.

  Records must arrive grouped by reference id and, within a reference, sorted
  by `pos`. Mapped records become chunks. A run of records that share a bin
  is one chunk, from the virtual offset of the first record to the virtual
  offset of the following record. Placed unmapped reads increment the
  reference's unmapped count and do not open a chunk. Reads with no reference
  increment `n_no_coor`.

  The BAM bin field itself always uses the 14/5 scheme. A CSI builder may
  use another `min_shift` and `depth` for the index only.
  """

  alias BAM.Alignment
  alias BAM.Error
  alias BAM.Flags
  alias BAM.Index.Bin

  defstruct min_shift: 14,
            depth: 5,
            format: :bai,
            refs: %{},
            n_no_coor: 0,
            open: nil,
            last_ref: nil,
            last_pos: nil

  @type t :: %__MODULE__{}

  @doc """
  New builder. `:format` is `:bai` or `:csi`. CSI defaults match BAI
  (`min_shift` 14, `depth` 5) unless overridden.
  """
  @spec new(keyword()) :: t()
  def new(opts \\ []) do
    format = Keyword.get(opts, :format, :bai)

    %__MODULE__{
      format: format,
      min_shift: Keyword.get(opts, :min_shift, 14),
      depth: Keyword.get(opts, :depth, 5)
    }
  end

  @doc """
  Accounts for one alignment whose first byte is at `voff`.
  """
  @spec push(t(), Alignment.t(), non_neg_integer()) :: {:ok, t()} | {:error, Error.t()}
  def push(%__MODULE__{} = builder, %Alignment{} = alignment, voff)
      when is_integer(voff) and voff >= 0 do
    alignment = Alignment.put_end(alignment)

    with :ok <- ordered(builder, alignment),
         :ok <- in_range(builder, alignment) do
      builder = close_previous_reference(builder, alignment.ref_id, voff)

      builder =
        cond do
          alignment.ref_id < 0 or alignment.pos < 0 ->
            %{builder | n_no_coor: builder.n_no_coor + 1}

          Flags.unmapped?(alignment.flag) ->
            builder
            |> close_open(voff)
            |> bump(alignment.ref_id, :unmapped, voff)

          true ->
            bin = Bin.reg2bin(alignment.pos, alignment.end_pos, builder.min_shift, builder.depth)

            builder
            |> open_or_extend(alignment.ref_id, bin, voff)
            |> note_linear(alignment, voff)
            |> bump(alignment.ref_id, :mapped, voff)
        end

      {:ok, %{builder | last_ref: alignment.ref_id, last_pos: alignment.pos}}
    end
  end

  @doc """
  Closes the last chunk at `final_voff` and returns an index with one slot
  per reference in the header.
  """
  @spec finish(t(), non_neg_integer(), non_neg_integer()) :: {:ok, BAM.Index.t()}
  def finish(%__MODULE__{} = builder, final_voff, reference_count)
      when is_integer(final_voff) and final_voff >= 0 and is_integer(reference_count) and
             reference_count >= 0 do
    builder =
      builder
      |> close_open(final_voff)
      |> close_last_meta(final_voff)

    references =
      Enum.map(0..(reference_count - 1)//1, fn id ->
        case builder.refs do
          %{^id => ref} -> materialize_ref(ref)
          _ -> %{bins: %{}, linear: [], meta: nil}
        end
      end)

    # A header with zero references makes `0..-1//1` an empty range.
    references = if reference_count == 0, do: [], else: references

    {:ok,
     %BAM.Index{
       format: builder.format,
       min_shift: builder.min_shift,
       depth: builder.depth,
       aux: <<>>,
       references: references,
       n_no_coor: builder.n_no_coor
     }}
  end

  defp ordered(%{last_ref: nil}, _alignment), do: :ok

  defp ordered(%{last_ref: last}, %{ref_id: ref}) when last < 0 and ref >= 0 do
    {:error,
     Error.new(:invalid_argument, :unsorted, "unplaced reads must come after mapped reads", %{
       format: :bam
     })}
  end

  defp ordered(%{last_ref: last_ref}, %{ref_id: ref_id}) when ref_id >= 0 and ref_id < last_ref do
    {:error,
     Error.new(:invalid_argument, :unsorted, "index records must be grouped by reference", %{
       format: :bam
     })}
  end

  defp ordered(%{last_ref: ref, last_pos: last_pos}, %{ref_id: ref, pos: pos})
       when ref >= 0 and pos < last_pos do
    {:error,
     Error.new(:invalid_argument, :unsorted, "index records must be sorted by position", %{
       format: :bam
     })}
  end

  defp ordered(_builder, _alignment), do: :ok

  defp in_range(builder, %{pos: pos, end_pos: end_pos})
       when is_integer(pos) and pos >= 0 and is_integer(end_pos) do
    limit = Bin.max_pos(builder.min_shift, builder.depth)

    if end_pos <= limit do
      :ok
    else
      {:error,
       Error.new(:unsupported, :index_range, "alignment ends past the range of this index", %{
         format: builder.format,
         end_pos: end_pos
       })}
    end
  end

  defp in_range(_builder, _alignment), do: :ok

  defp close_previous_reference(%{last_ref: last} = builder, ref_id, voff)
       when is_integer(last) and last >= 0 and last != ref_id do
    builder
    |> close_open(voff)
    |> put_meta(last, fn meta -> %{meta | end: voff} end)
  end

  defp close_previous_reference(builder, _ref_id, _voff), do: builder

  defp close_last_meta(%{last_ref: ref} = builder, voff) when is_integer(ref) and ref >= 0 do
    put_meta(builder, ref, fn meta -> %{meta | end: meta.end || voff} end)
  end

  defp close_last_meta(builder, _voff), do: builder

  defp open_or_extend(%{open: %{ref_id: ref, bin: bin}} = builder, ref, bin, _voff), do: builder

  defp open_or_extend(builder, ref_id, bin, voff) do
    builder = close_open(builder, voff)
    %{builder | open: %{ref_id: ref_id, bin: bin, beg: voff}}
  end

  defp close_open(%{open: nil} = builder, _voff), do: builder

  defp close_open(%{open: %{ref_id: ref, bin: bin, beg: beg}} = builder, voff) do
    builder
    |> update_ref(ref, fn ref_state ->
      chunks = Map.get(ref_state.chunks, bin, [])
      %{ref_state | chunks: Map.put(ref_state.chunks, bin, chunks ++ [%{beg: beg, end: voff}])}
    end)
    |> Map.put(:open, nil)
  end

  defp note_linear(builder, alignment, voff) do
    shift = builder.min_shift
    first = Bitwise.bsr(alignment.pos, shift)
    last = Bitwise.bsr(alignment.end_pos - 1, shift)

    update_ref(builder, alignment.ref_id, fn ref_state ->
      linear =
        Enum.reduce(first..last, ref_state.linear, fn window, linear ->
          Map.put_new(linear, window, voff)
        end)

      %{ref_state | linear: linear}
    end)
  end

  defp bump(builder, ref_id, which, voff) do
    update_ref(builder, ref_id, fn ref_state ->
      meta = ref_state.meta || %{beg: voff, end: nil, mapped: 0, unmapped: 0}
      meta = %{meta | beg: meta.beg || voff}
      meta = Map.update!(meta, which, &(&1 + 1))
      %{ref_state | meta: meta}
    end)
  end

  defp put_meta(builder, ref_id, fun) do
    update_ref(builder, ref_id, fn ref_state ->
      meta = ref_state.meta || %{beg: nil, end: nil, mapped: 0, unmapped: 0}
      %{ref_state | meta: fun.(meta)}
    end)
  end

  defp update_ref(builder, ref_id, fun) do
    ref_state = Map.get(builder.refs, ref_id, %{chunks: %{}, linear: %{}, meta: nil})
    %{builder | refs: Map.put(builder.refs, ref_id, fun.(ref_state))}
  end

  defp materialize_ref(ref_state) do
    bins =
      Map.new(ref_state.chunks, fn {bin, chunks} ->
        loff =
          chunks
          |> Enum.map(& &1.beg)
          |> Enum.min(fn -> nil end)

        {bin, %{loff: loff, chunks: chunks}}
      end)

    linear =
      if ref_state.linear == %{} do
        []
      else
        last = ref_state.linear |> Map.keys() |> Enum.max()
        Enum.map(0..last, fn window -> Map.get(ref_state.linear, window) end)
      end

    %{bins: bins, linear: linear, meta: ref_state.meta}
  end
end
