defmodule BAM.Limits do
  @moduledoc """
  Caps applied while decoding untrusted BAM, BGZF, and index bytes.

  Each field is a maximum this library will accept before it returns
  `{:error, %BAM.Error{category: :resource_limit}}`. BGZF uncompressed
  size is also hard-capped at 65_536 by the SAM specification. That cap
  is not configurable.

  Defaults are large enough for current reference genomes and long reads,
  and small enough that a hostile length field cannot force an unbounded
  allocation.
  """

  defstruct max_header_bytes: 67_108_864,
            max_references: 1_000_000,
            max_reference_name_bytes: 1_024,
            max_record_bytes: 67_108_864,
            max_cigar_ops: 1_000_000,
            max_read_name_bytes: 4_096,
            max_aux_bytes: 16_777_216,
            max_aux_array: 10_000_000,
            max_index_bytes: 268_435_456,
            max_bins: 1_000_000,
            max_chunks: 10_000_000,
            max_linear_index: 10_000_000,
            max_records: nil

  @type t :: %__MODULE__{
          max_header_bytes: pos_integer(),
          max_references: pos_integer(),
          max_reference_name_bytes: pos_integer(),
          max_record_bytes: pos_integer(),
          max_cigar_ops: pos_integer(),
          max_read_name_bytes: pos_integer(),
          max_aux_bytes: pos_integer(),
          max_aux_array: pos_integer(),
          max_index_bytes: pos_integer(),
          max_bins: pos_integer(),
          max_chunks: pos_integer(),
          max_linear_index: pos_integer(),
          max_records: pos_integer() | nil
        }

  @fields [
    :max_header_bytes,
    :max_references,
    :max_reference_name_bytes,
    :max_record_bytes,
    :max_cigar_ops,
    :max_read_name_bytes,
    :max_aux_bytes,
    :max_aux_array,
    :max_index_bytes,
    :max_bins,
    :max_chunks,
    :max_linear_index,
    :max_records
  ]

  @doc """
  Default caps.
  """
  @spec default() :: t()
  def default, do: %__MODULE__{}

  @doc """
  Merges a keyword or map of overrides onto the defaults.

  Unknown keys are an invalid argument. Values must be positive integers,
  except `:max_records`, which may be `nil`.
  """
  @spec merge(keyword() | map() | t()) :: {:ok, t()} | {:error, BAM.Error.t()}
  def merge(%__MODULE__{} = limits), do: {:ok, limits}

  def merge(overrides) when is_list(overrides) or is_map(overrides) do
    overrides = if is_list(overrides), do: Map.new(overrides), else: overrides

    unknown = Map.keys(overrides) -- @fields

    if unknown != [] do
      {:error,
       BAM.Error.invalid_argument(
         :unknown_limit,
         "unknown limit #{inspect(hd(unknown))}",
         %{}
       )}
    else
      base = default()

      Enum.reduce_while(overrides, {:ok, base}, fn {key, value}, {:ok, acc} ->
        case validate(key, value) do
          :ok -> {:cont, {:ok, Map.put(acc, key, value)}}
          {:error, _} = error -> {:halt, error}
        end
      end)
    end
  end

  def merge(other) do
    {:error,
     BAM.Error.invalid_argument(:limits, "limits must be a keyword, map, or BAM.Limits", %{
       got: inspect(other)
     })}
  end

  defp validate(:max_records, nil), do: :ok

  defp validate(_key, value) when is_integer(value) and value > 0, do: :ok

  defp validate(key, value) do
    {:error,
     BAM.Error.invalid_argument(
       :limit_value,
       "#{key} must be a positive integer",
       %{field: key, value: inspect(value)}
     )}
  end
end
