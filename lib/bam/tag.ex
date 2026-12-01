defmodule BAM.Tag do
  @moduledoc """
  Optional alignment fields, called auxiliary tags.

  A tag name is a two-byte binary taken from the file. This module does not
  convert that name to an atom. The type code stays a one-byte binary as
  well: `A`, `c`, `C`, `s`, `S`, `i`, `I`, `f`, `Z`, `H`, or `B`.

  Numeric and float values keep the little-endian bytes from the file in
  `:raw` so a BAM round trip does not re-encode a float and change its bits.
  Array values are `%{element_type: type, values: list}`.

  SAM text writes integers with type `i` and lets the BAM encoder pick the
  narrowest integer code that fits.
  """

  @numeric_widths %{
    ?c => 1,
    ?C => 1,
    ?s => 2,
    ?S => 2,
    ?i => 4,
    ?I => 4,
    ?f => 4
  }

  @integer_types [?c, ?C, ?s, ?S, ?i, ?I]
  @tag_pattern ~r/^[A-Za-z][A-Za-z0-9]$/

  defstruct [:name, :type, :value, :raw]

  @type array :: %{element_type: <<_::8>>, values: [number()]}

  @type t :: %__MODULE__{
          name: <<_::16>>,
          type: <<_::8>>,
          value: term(),
          raw: binary() | nil
        }

  @doc """
  Decodes the auxiliary blob that follows the qualities in one BAM record.
  """
  @spec decode(binary(), BAM.Limits.t(), :strict | :permissive) ::
          {:ok, [t()]} | {:error, BAM.Error.t()}
  def decode(blob, limits, mode \\ :strict)
      when is_binary(blob) and mode in [:strict, :permissive] do
    if byte_size(blob) > limits.max_aux_bytes do
      {:error, limit("auxiliary tags exceed max_aux_bytes", %{bytes: byte_size(blob)})}
    else
      parse_tags(blob, limits, mode, [])
    end
  end

  @doc """
  Encodes tags into a BAM auxiliary blob.
  """
  @spec encode([t()]) :: {:ok, binary()} | {:error, BAM.Error.t()}
  def encode(tags) when is_list(tags) do
    case Enum.reduce_while(tags, {:ok, []}, fn tag, {:ok, acc} ->
           case encode_one(tag) do
             {:ok, bin} -> {:cont, {:ok, [bin | acc]}}
             {:error, _} = error -> {:halt, error}
           end
         end) do
      {:ok, parts} -> {:ok, IO.iodata_to_binary(Enum.reverse(parts))}
      {:error, _} = error -> error
    end
  end

  @doc """
  Parses one SAM optional field, such as `NM:i:2` or `XA:B:i,1,2`.
  """
  @spec parse_sam(binary()) :: {:ok, t()} | {:error, BAM.Error.t()}
  def parse_sam(<<name::binary-size(2), ?:, type, ?:, value::binary>>) do
    with :ok <- validate_name(name, :strict),
         {:ok, decoded} <- parse_sam_value(<<type>>, value) do
      {:ok,
       %__MODULE__{
         name: name,
         type: decoded.type,
         value: decoded.value,
         raw: nil
       }}
    end
  end

  def parse_sam(_text) do
    {:error,
     BAM.Error.new(:corrupt, :bad_tag, "optional field is not TAG:TYPE:VALUE", %{format: :sam})}
  end

  @doc """
  Formats one tag as a SAM optional field.
  """
  @spec format_sam(t()) :: {:ok, binary()} | {:error, BAM.Error.t()}
  def format_sam(%__MODULE__{name: name, type: type, value: value}) do
    case format_sam_value(type, value) do
      {:ok, rendered} -> {:ok, name <> ":" <> type_for_sam(type) <> ":" <> rendered}
      {:error, _} = error -> error
    end
  end

  @doc """
  Chooses the narrowest BAM integer code for a SAM `i` value.
  """
  @spec smallest_integer(integer()) :: <<_::8>>
  def smallest_integer(value) when value >= -128 and value <= 127, do: "c"
  def smallest_integer(value) when value >= 0 and value <= 255, do: "C"
  def smallest_integer(value) when value >= -32_768 and value <= 32_767, do: "s"
  def smallest_integer(value) when value >= 0 and value <= 65_535, do: "S"
  def smallest_integer(value) when value >= -2_147_483_648 and value <= 2_147_483_647, do: "i"
  def smallest_integer(value) when value >= 0 and value <= 4_294_967_295, do: "I"

  def smallest_integer(value) when is_integer(value) do
    raise ArgumentError, "integer tag #{value} does not fit in a BAM integer"
  end

  defp parse_tags(<<>>, _limits, _mode, acc), do: {:ok, Enum.reverse(acc)}

  defp parse_tags(<<name::binary-size(2), type, rest::binary>>, limits, mode, acc) do
    with :ok <- validate_name(name, mode),
         {:ok, value, raw, rest} <- parse_value(type, rest, limits) do
      tag = %__MODULE__{name: name, type: <<type>>, value: value, raw: raw}
      parse_tags(rest, limits, mode, [tag | acc])
    else
      {:error, _} = error -> error
    end
  end

  defp parse_tags(_rest, _limits, _mode, _acc) do
    {:error, BAM.Error.new(:corrupt, :bad_tag, "auxiliary tag is truncated", %{format: :bam})}
  end

  defp parse_value(?A, <<char, rest::binary>>, _limits), do: {:ok, <<char>>, <<char>>, rest}

  defp parse_value(?c, <<value::little-signed-8, rest::binary>>, _limits) do
    {:ok, value, <<value::little-signed-8>>, rest}
  end

  defp parse_value(?C, <<value::little-unsigned-8, rest::binary>>, _limits) do
    {:ok, value, <<value>>, rest}
  end

  defp parse_value(?s, <<value::little-signed-16, rest::binary>>, _limits) do
    {:ok, value, <<value::little-signed-16>>, rest}
  end

  defp parse_value(?S, <<value::little-unsigned-16, rest::binary>>, _limits) do
    {:ok, value, <<value::little-unsigned-16>>, rest}
  end

  defp parse_value(?i, <<value::little-signed-32, rest::binary>>, _limits) do
    {:ok, value, <<value::little-signed-32>>, rest}
  end

  defp parse_value(?I, <<value::little-unsigned-32, rest::binary>>, _limits) do
    {:ok, value, <<value::little-unsigned-32>>, rest}
  end

  defp parse_value(?f, <<raw::binary-size(4), rest::binary>>, _limits) do
    <<value::float-little-32>> = raw
    {:ok, value, raw, rest}
  end

  defp parse_value(type, rest, limits) when type in [?Z, ?H] do
    case :binary.match(rest, <<0>>) do
      {index, 1} ->
        value = binary_part(rest, 0, index)
        rest = binary_part(rest, index + 1, byte_size(rest) - index - 1)

        cond do
          byte_size(value) > limits.max_aux_bytes ->
            {:error, limit("auxiliary string exceeds max_aux_bytes", %{})}

          type == ?H and not hex_string?(value) ->
            {:error,
             BAM.Error.new(:corrupt, :bad_tag, "hex tag is not hexadecimal", %{format: :bam})}

          true ->
            {:ok, value, value <> <<0>>, rest}
        end

      :nomatch ->
        {:error,
         BAM.Error.new(:corrupt, :bad_tag, "string tag is missing its NUL", %{format: :bam})}
    end
  end

  defp parse_value(?B, <<element, count::little-signed-32, rest::binary>>, limits) do
    case Map.fetch(@numeric_widths, element) do
      :error ->
        {:error,
         BAM.Error.new(:corrupt, :bad_tag, "array tag has an unknown element type", %{
           format: :bam
         })}

      {:ok, width} ->
        cond do
          count < 0 ->
            {:error,
             BAM.Error.new(:corrupt, :bad_tag, "array tag count is negative", %{format: :bam})}

          count > limits.max_aux_array ->
            {:error, limit("auxiliary array exceeds max_aux_array", %{count: count})}

          byte_size(rest) < count * width ->
            {:error, BAM.Error.new(:corrupt, :bad_tag, "array tag is truncated", %{format: :bam})}

          true ->
            bytes = count * width
            payload = binary_part(rest, 0, bytes)
            rest = binary_part(rest, bytes, byte_size(rest) - bytes)
            raw = <<element, count::little-signed-32, payload::binary>>

            {:ok, %{element_type: <<element>>, values: decode_array(element, payload, [])}, raw,
             rest}
        end
    end
  end

  defp parse_value(_type, _rest, _limits) do
    {:error,
     BAM.Error.new(:corrupt, :bad_tag, "auxiliary tag type is not defined by SAMv1", %{
       format: :bam
     })}
  end

  defp decode_array(_element, <<>>, acc), do: Enum.reverse(acc)

  defp decode_array(?c, <<value::little-signed-8, rest::binary>>, acc),
    do: decode_array(?c, rest, [value | acc])

  defp decode_array(?C, <<value::little-unsigned-8, rest::binary>>, acc),
    do: decode_array(?C, rest, [value | acc])

  defp decode_array(?s, <<value::little-signed-16, rest::binary>>, acc),
    do: decode_array(?s, rest, [value | acc])

  defp decode_array(?S, <<value::little-unsigned-16, rest::binary>>, acc),
    do: decode_array(?S, rest, [value | acc])

  defp decode_array(?i, <<value::little-signed-32, rest::binary>>, acc),
    do: decode_array(?i, rest, [value | acc])

  defp decode_array(?I, <<value::little-unsigned-32, rest::binary>>, acc),
    do: decode_array(?I, rest, [value | acc])

  defp decode_array(?f, <<raw::binary-size(4), rest::binary>>, acc) do
    <<value::float-little-32>> = raw
    decode_array(?f, rest, [value | acc])
  end

  defp encode_one(%__MODULE__{name: name, type: type, value: value, raw: raw}) do
    with :ok <- validate_name(name, :strict),
         {:ok, body} <- encode_body(type, value, raw) do
      {:ok, [name, type, body]}
    end
  end

  defp encode_body("A", <<char>>, _raw), do: {:ok, <<char>>}
  defp encode_body("c", value, raw), do: encode_int(value, raw, 1, :signed)
  defp encode_body("C", value, raw), do: encode_int(value, raw, 1, :unsigned)
  defp encode_body("s", value, raw), do: encode_int(value, raw, 2, :signed)
  defp encode_body("S", value, raw), do: encode_int(value, raw, 2, :unsigned)
  defp encode_body("i", value, raw), do: encode_int(value, raw, 4, :signed)
  defp encode_body("I", value, raw), do: encode_int(value, raw, 4, :unsigned)

  defp encode_body("f", _value, <<raw::binary-size(4)>>), do: {:ok, raw}

  defp encode_body("f", value, _raw) when is_float(value) do
    {:ok, <<value::float-little-32>>}
  end

  defp encode_body(type, value, _raw) when type in ["Z", "H"] and is_binary(value) do
    if :binary.match(value, <<0>>) == :nomatch do
      {:ok, value <> <<0>>}
    else
      {:error, BAM.Error.new(:corrupt, :bad_tag, "string tag contains a NUL", %{format: :bam})}
    end
  end

  defp encode_body("B", %{element_type: <<_element>>, values: values}, raw)
       when is_list(values) and is_binary(raw) do
    {:ok, raw}
  end

  defp encode_body("B", %{element_type: <<element>>, values: values}, _raw)
       when is_list(values) do
    if Map.has_key?(@numeric_widths, element) do
      payload = Enum.map(values, &encode_array_item(element, &1))
      {:ok, <<element, length(values)::little-signed-32, IO.iodata_to_binary(payload)::binary>>}
    else
      {:error,
       BAM.Error.new(:corrupt, :bad_tag, "array element type is unknown", %{format: :bam})}
    end
  end

  defp encode_body(_type, _value, _raw) do
    {:error,
     BAM.Error.new(:corrupt, :bad_tag, "tag value does not match its type", %{format: :bam})}
  end

  defp encode_int(_value, raw, size, _sign) when is_binary(raw) and byte_size(raw) == size do
    {:ok, raw}
  end

  defp encode_int(value, _raw, 1, :signed)
       when is_integer(value) and value >= -128 and value <= 127 do
    {:ok, <<value::little-signed-8>>}
  end

  defp encode_int(value, _raw, 1, :unsigned)
       when is_integer(value) and value >= 0 and value <= 255 do
    {:ok, <<value::unsigned-8>>}
  end

  defp encode_int(value, _raw, 2, :signed)
       when is_integer(value) and value >= -32_768 and value <= 32_767 do
    {:ok, <<value::little-signed-16>>}
  end

  defp encode_int(value, _raw, 2, :unsigned)
       when is_integer(value) and value >= 0 and value <= 65_535 do
    {:ok, <<value::little-unsigned-16>>}
  end

  defp encode_int(value, _raw, 4, :signed)
       when is_integer(value) and value >= -2_147_483_648 and value <= 2_147_483_647 do
    {:ok, <<value::little-signed-32>>}
  end

  defp encode_int(value, _raw, 4, :unsigned)
       when is_integer(value) and value >= 0 and value <= 4_294_967_295 do
    {:ok, <<value::little-unsigned-32>>}
  end

  defp encode_int(_value, _raw, _size, _sign) do
    {:error,
     BAM.Error.new(:corrupt, :bad_tag, "integer tag is outside its type range", %{format: :bam})}
  end

  defp encode_array_item(?c, value), do: <<value::little-signed-8>>
  defp encode_array_item(?C, value), do: <<value::unsigned-8>>
  defp encode_array_item(?s, value), do: <<value::little-signed-16>>
  defp encode_array_item(?S, value), do: <<value::little-unsigned-16>>
  defp encode_array_item(?i, value), do: <<value::little-signed-32>>
  defp encode_array_item(?I, value), do: <<value::little-unsigned-32>>
  defp encode_array_item(?f, value), do: <<value::float-little-32>>

  defp parse_sam_value("A", <<char>>), do: {:ok, %{type: "A", value: <<char>>}}

  defp parse_sam_value("A", _value) do
    {:error, BAM.Error.new(:corrupt, :bad_tag, "A tag must be one character", %{format: :sam})}
  end

  defp parse_sam_value("i", text) do
    case Integer.parse(text) do
      {value, ""} when value >= -2_147_483_648 and value <= 4_294_967_295 ->
        {:ok, %{type: smallest_integer(value), value: value}}

      {value, ""} ->
        {:error,
         BAM.Error.new(:corrupt, :bad_tag, "i tag #{value} does not fit in a BAM integer", %{
           format: :sam
         })}

      _ ->
        {:error, BAM.Error.new(:corrupt, :bad_tag, "i tag is not an integer", %{format: :sam})}
    end
  end

  defp parse_sam_value("f", text) do
    case Float.parse(text) do
      {value, ""} -> {:ok, %{type: "f", value: value}}
      _ -> {:error, BAM.Error.new(:corrupt, :bad_tag, "f tag is not a float", %{format: :sam})}
    end
  end

  defp parse_sam_value("Z", text), do: {:ok, %{type: "Z", value: text}}

  defp parse_sam_value("H", text) do
    if hex_string?(text) do
      {:ok, %{type: "H", value: text}}
    else
      {:error, BAM.Error.new(:corrupt, :bad_tag, "H tag is not hexadecimal", %{format: :sam})}
    end
  end

  defp parse_sam_value("B", <<element, ?,, rest::binary>>)
       when element in @integer_types or element == ?f do
    parts = String.split(rest, ",")

    values =
      Enum.reduce_while(parts, {:ok, []}, fn part, {:ok, acc} ->
        case parse_array_item(element, part) do
          {:ok, value} -> {:cont, {:ok, [value | acc]}}
          {:error, _} = error -> {:halt, error}
        end
      end)

    case values do
      {:ok, list} ->
        {:ok, %{type: "B", value: %{element_type: <<element>>, values: Enum.reverse(list)}}}

      {:error, _} = error ->
        error
    end
  end

  defp parse_sam_value(_type, _value) do
    {:error,
     BAM.Error.new(:corrupt, :bad_tag, "optional field type is not defined by SAMv1", %{
       format: :sam
     })}
  end

  defp parse_array_item(?f, part) do
    case Float.parse(part) do
      {value, ""} ->
        {:ok, value}

      _ ->
        {:error,
         BAM.Error.new(:corrupt, :bad_tag, "array element is not a float", %{format: :sam})}
    end
  end

  defp parse_array_item(_element, part) do
    case Integer.parse(part) do
      {value, ""} ->
        {:ok, value}

      _ ->
        {:error,
         BAM.Error.new(:corrupt, :bad_tag, "array element is not an integer", %{format: :sam})}
    end
  end

  defp format_sam_value("A", <<char>>), do: {:ok, <<char>>}

  defp format_sam_value(type, value)
       when type in ["c", "C", "s", "S", "i", "I"] and is_integer(value) do
    {:ok, Integer.to_string(value)}
  end

  defp format_sam_value("f", value) when is_float(value) do
    {:ok, :erlang.float_to_binary(value, [:short])}
  end

  defp format_sam_value(type, value) when type in ["Z", "H"] and is_binary(value),
    do: {:ok, value}

  defp format_sam_value("B", %{element_type: <<element>>, values: values}) do
    rendered = Enum.map_join(values, ",", &format_array_item(element, &1))
    {:ok, <<element>> <> "," <> rendered}
  end

  defp format_sam_value(_type, _value) do
    {:error, BAM.Error.new(:corrupt, :bad_tag, "tag cannot be formatted as SAM", %{format: :sam})}
  end

  defp format_array_item(?f, value), do: :erlang.float_to_binary(value, [:short])
  defp format_array_item(_element, value), do: Integer.to_string(value)

  defp type_for_sam(type) when type in ["c", "C", "s", "S", "i", "I"], do: "i"
  defp type_for_sam(type), do: type

  defp validate_name(name, _mode) when byte_size(name) != 2 do
    {:error, BAM.Error.new(:corrupt, :bad_tag, "tag name must be two bytes", %{format: :bam})}
  end

  defp validate_name(name, :permissive) when is_binary(name) do
    if :binary.match(name, <<0>>) == :nomatch do
      :ok
    else
      {:error, BAM.Error.new(:corrupt, :bad_tag, "tag name contains NUL", %{format: :bam})}
    end
  end

  defp validate_name(name, :strict) do
    if Regex.match?(@tag_pattern, name) do
      :ok
    else
      {:error,
       BAM.Error.new(:corrupt, :bad_tag, "tag name is not [A-Za-z][A-Za-z0-9]", %{format: :bam})}
    end
  end

  defp hex_string?(<<>>), do: true

  defp hex_string?(<<char, rest::binary>>)
       when char in ?0..?9 or char in ?a..?f or char in ?A..?F do
    hex_string?(rest)
  end

  defp hex_string?(_), do: false

  defp limit(message, context) do
    BAM.Error.new(:resource_limit, :aux_limit, message, Map.put(context, :format, :bam))
  end
end
