defmodule BAM.Alignment do
  @moduledoc """
  One alignment record.

  `pos` is the BAM coordinate: zero-based, or `-1` when the segment has no
  position. SAM text uses a one-based `POS`, and writes `0` when the segment
  is unmapped. `end_pos` is the zero-based exclusive end used by region
  queries. It follows HTSlib `bam_endpos`: unmapped segments and CIGAR
  strings that consume no reference bases have length 1, so the exclusive
  end is `pos + 1` when `pos` is not negative.

  `cigar_raw` holds the 32-bit BAM words. `sequence_raw` and `quality_raw`
  hold the packed bases and the Phred bytes. Tag names stay binaries.
  """

  alias BAM.Cigar
  alias BAM.Flags

  defstruct qname: "*",
            flag: 0,
            ref_id: -1,
            reference: nil,
            pos: -1,
            end_pos: nil,
            mapq: 255,
            bin: 0,
            cigar: [],
            cigar_raw: [],
            next_ref_id: -1,
            next_reference: nil,
            next_pos: -1,
            tlen: 0,
            sequence: "",
            sequence_raw: <<>>,
            quality_raw: <<>>,
            tags: [],
            virtual_offset: nil,
            block_size: nil

  @type t :: %__MODULE__{
          qname: binary(),
          flag: non_neg_integer(),
          ref_id: integer(),
          reference: binary() | nil,
          pos: integer(),
          end_pos: non_neg_integer() | nil,
          mapq: non_neg_integer(),
          bin: non_neg_integer(),
          cigar: [Cigar.operation()],
          cigar_raw: [non_neg_integer()],
          next_ref_id: integer(),
          next_reference: binary() | nil,
          next_pos: integer(),
          tlen: integer(),
          sequence: binary(),
          sequence_raw: binary(),
          quality_raw: binary(),
          tags: [BAM.Tag.t()],
          virtual_offset: non_neg_integer() | nil,
          block_size: non_neg_integer() | nil
        }

  @doc """
  Zero-based exclusive reference end, or `nil` when `pos` is negative.

  ## Examples

      iex> BAM.Alignment.reference_end(%BAM.Alignment{pos: 0, flag: 0, cigar: [{"M", 4}]})
      4

      iex> BAM.Alignment.reference_end(%BAM.Alignment{pos: 10, flag: 0, cigar: [{"I", 3}]})
      11

      iex> BAM.Alignment.reference_end(%BAM.Alignment{pos: -1, flag: 4, cigar: []})
      nil
  """
  @spec reference_end(t()) :: non_neg_integer() | nil
  def reference_end(%__MODULE__{pos: pos}) when not is_integer(pos) or pos < 0, do: nil

  def reference_end(%__MODULE__{pos: pos, flag: flag, cigar: cigar}) do
    rlen = if Flags.unmapped?(flag), do: 0, else: Cigar.reference_length(cigar)
    pos + if(rlen == 0, do: 1, else: rlen)
  end

  @doc """
  Fills `end_pos` from the flag, position, and CIGAR.
  """
  @spec put_end(t()) :: t()
  def put_end(%__MODULE__{} = alignment) do
    %{alignment | end_pos: reference_end(alignment)}
  end

  @doc """
  True when the alignment is mapped to `ref_id` and overlaps the half-open
  interval `[start, stop)`. `stop` may be `:end`.
  """
  @spec overlaps?(t(), integer(), non_neg_integer(), non_neg_integer() | :end) :: boolean()
  def overlaps?(%__MODULE__{} = alignment, ref_id, start, stop) do
    case alignment do
      %{flag: flag, ref_id: ^ref_id, pos: pos, end_pos: end_pos}
      when is_integer(pos) and pos >= 0 and is_integer(end_pos) ->
        not Flags.unmapped?(flag) and pos < stop_value(stop) and end_pos > start

      _ ->
        false
    end
  end

  defp stop_value(:end), do: 0x7FFFFFFFFFFFFFFF
  defp stop_value(stop) when is_integer(stop), do: stop
end
