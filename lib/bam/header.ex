defmodule BAM.Header do
  @moduledoc """
  BAM header and reference dictionary.

  The BAM text section is a SAM header. This module keeps that text, including
  trailing NUL padding, and parses `@HD`, `@SQ`, `@RG`, `@PG`, `@CO`, and any
  other `@` line it does not recognise. Unknown lines stay in `:lines` so a
  writer can emit them again.

  The binary reference dictionary is authoritative for `ref_id`. When the text
  also contains `@SQ` lines, strict decoding checks that the names and lengths
  agree, in order. A missing `@SQ` list is kept as an empty parsed list and
  the binary dictionary still stands.
  """

  alias BAM.Error
  alias BAM.Limits

  defstruct raw_text: "",
            lines: [],
            references: [],
            name_index: %{},
            version: nil,
            sort_order: nil,
            grouping: nil,
            subsorting: nil

  @type line :: %{type: binary(), fields: [{binary(), binary()}], raw: binary()}
  @type ref_entry :: %{name: binary(), length: non_neg_integer()}

  @type t :: %__MODULE__{
          raw_text: binary(),
          lines: [line()],
          references: [ref_entry()],
          name_index: %{optional(binary()) => non_neg_integer()},
          version: binary() | nil,
          sort_order: binary() | nil,
          grouping: binary() | nil,
          subsorting: binary() | nil
        }

  @doc """
  Decodes a BAM header from the front of an uncompressed buffer.

  Returns `{:incomplete, _}` when the buffer does not yet contain the header
  the length fields describe. The caller reads another BGZF member and tries
  again. A length that already exceeds a cap is an error, not an incomplete
  read.
  """
  @spec decode_bam(binary(), Limits.t(), :strict | :permissive) ::
          {:ok, t(), non_neg_integer()} | {:incomplete, :header} | {:error, Error.t()}
  def decode_bam(buffer, limits, mode \\ :strict)
      when is_binary(buffer) and mode in [:strict, :permissive] do
    cond do
      byte_size(buffer) < 8 ->
        {:incomplete, :header}

      match?(<<"BAM", 1, _rest::binary>>, buffer) ->
        <<"BAM", 1, l_text::little-signed-32, rest::binary>> = buffer
        decode_text(l_text, rest, limits, mode)

      match?(<<"BAM", _version, _rest::binary>>, buffer) ->
        {:error,
         Error.new(:invalid_magic, :bam_magic, "BAM magic is not BAM\\1", %{format: :bam})}

      true ->
        {:error,
         Error.new(:invalid_magic, :bam_magic, "stream does not start with BAM\\1", %{
           format: :bam
         })}
    end
  end

  @doc """
  Encodes a header as the uncompressed BAM preface: magic, text, and the
  reference dictionary.
  """
  @spec encode_bam(t()) :: {:ok, binary()} | {:error, Error.t()}
  def encode_bam(%__MODULE__{} = header) do
    text = header.raw_text || ""

    with :ok <- check_text(text),
         {:ok, refs} <- encode_references(header.references) do
      {:ok,
       [
         <<"BAM", 1>>,
         <<byte_size(text)::little-signed-32>>,
         text,
         <<length(header.references)::little-signed-32>>,
         refs
       ]}
    end
  end

  @doc """
  Parses SAM header text. The result has no binary dictionary until
  `references_from_sq/1` copies `@SQ` lines into `:references`.
  """
  @spec parse_text(binary(), :strict | :permissive) :: {:ok, t()} | {:error, Error.t()}
  def parse_text(text, mode \\ :strict) when is_binary(text) and mode in [:strict, :permissive] do
    with :ok <- utf8(text, mode) do
      logical = String.trim_trailing(text, "\0")
      build_from_text(text, logical, mode, [])
    end
  end

  @doc """
  Builds a header from reference maps `%{name: name, length: length}` and
  optional SAM text lines.

  The generated text contains `@HD` and one `@SQ` per reference, then any
  extra lines passed in `:lines`.
  """
  @spec new([ref_entry()], keyword()) :: {:ok, t()} | {:error, Error.t()}
  def new(references, opts \\ []) when is_list(references) do
    version = Keyword.get(opts, :version, "1.6")
    sort_order = Keyword.get(opts, :sort_order, "unknown")
    grouping = Keyword.get(opts, :grouping)
    extra = Keyword.get(opts, :lines, [])

    with :ok <- validate_references(references) do
      hd = ["@HD", "VN:" <> version, "SO:" <> sort_order]
      hd = if grouping, do: hd ++ ["GO:" <> grouping], else: hd

      sq =
        Enum.map(references, fn %{name: name, length: length} ->
          ["@SQ", "SN:" <> name, "LN:" <> Integer.to_string(length)]
        end)

      extra_lines = Enum.map(extra, &format_line_parts/1)
      parts = [hd | sq] ++ extra_lines
      text = Enum.map_join(parts, "\n", &Enum.join(&1, "\t")) <> "\n"
      parse_with_refs(text, references)
    end
  end

  @doc """
  Reference id for `name`, or an error when the dictionary has no such name.
  """
  @spec ref_id(t(), binary()) :: {:ok, non_neg_integer()} | {:error, Error.t()}
  def ref_id(%__MODULE__{name_index: index}, name) when is_binary(name) do
    case Map.fetch(index, name) do
      {:ok, id} ->
        {:ok, id}

      :error ->
        {:error,
         Error.new(
           :invalid_argument,
           :unknown_reference,
           "reference #{name} is not in the dictionary",
           %{format: :bam}
         )}
    end
  end

  @doc """
  Reference name for a `ref_id`, or `nil` when the id is `-1` or out of range.
  """
  @spec ref_name(t(), integer()) :: binary() | nil
  def ref_name(_header, id) when id < 0, do: nil

  def ref_name(%__MODULE__{references: references}, id) when is_integer(id) do
    case Enum.at(references, id) do
      %{name: name} -> name
      nil -> nil
    end
  end

  @doc """
  SAM header text, without the BAM NUL padding.
  """
  @spec format_text(t()) :: binary()
  def format_text(%__MODULE__{lines: []}), do: ""

  def format_text(%__MODULE__{lines: lines}) do
    Enum.map_join(lines, "\n", & &1.raw) <> "\n"
  end

  defp decode_text(l_text, _rest, _limits, _mode) when l_text < 0 do
    {:error,
     Error.new(:corrupt, :header_length, "header text length is negative", %{format: :bam})}
  end

  defp decode_text(l_text, _rest, limits, _mode) when l_text > limits.max_header_bytes do
    {:error,
     Error.new(:resource_limit, :header_limit, "header text exceeds max_header_bytes", %{
       format: :bam,
       bytes: l_text
     })}
  end

  defp decode_text(l_text, rest, _limits, _mode) when byte_size(rest) < l_text + 4 do
    {:incomplete, :header}
  end

  defp decode_text(l_text, rest, limits, mode) do
    text = binary_part(rest, 0, l_text)

    <<n_ref::little-signed-32, after_text::binary>> =
      binary_part(rest, l_text, byte_size(rest) - l_text)

    with :ok <- check_n_ref(n_ref, limits),
         {:ok, references, ref_bytes} <- decode_refs(after_text, n_ref, limits),
         {:ok, parsed} <- parse_text(text, mode),
         :ok <- consistent(parsed, references, mode) do
      header = %{
        parsed
        | raw_text: text,
          references: references,
          name_index: name_index(references)
      }

      {:ok, header, 8 + l_text + ref_bytes}
    else
      {:incomplete, _} -> {:incomplete, :header}
      {:error, _} = error -> error
    end
  end

  defp check_n_ref(n_ref, _limits) when n_ref < 0 do
    {:error,
     Error.new(:corrupt, :reference_count, "reference count is negative", %{format: :bam})}
  end

  defp check_n_ref(n_ref, limits) when n_ref > limits.max_references do
    {:error,
     Error.new(:resource_limit, :reference_limit, "reference count exceeds max_references", %{
       format: :bam,
       count: n_ref
     })}
  end

  defp check_n_ref(_n_ref, _limits), do: :ok

  defp decode_refs(_rest, 0, _limits), do: {:ok, [], 4}

  defp decode_refs(rest, n_ref, limits) do
    decode_refs(rest, n_ref, limits, [])
  end

  defp decode_refs(_rest, 0, _limits, acc), do: {:ok, Enum.reverse(acc), consumed_refs(acc)}

  defp decode_refs(<<l_name::little-signed-32, rest::binary>>, n, limits, acc) do
    cond do
      l_name < 2 ->
        {:error,
         Error.new(:corrupt, :reference_name, "reference name length is shorter than a NUL", %{
           format: :bam
         })}

      l_name > limits.max_reference_name_bytes ->
        {:error,
         Error.new(
           :resource_limit,
           :reference_name,
           "reference name exceeds max_reference_name_bytes",
           %{
             format: :bam
           }
         )}

      byte_size(rest) < l_name + 4 ->
        {:incomplete, :header}

      true ->
        name = binary_part(rest, 0, l_name)

        <<l_ref::little-signed-32, rest::binary>> =
          binary_part(rest, l_name, byte_size(rest) - l_name)

        with {:ok, text} <- reference_name(name),
             :ok <- reference_length(l_ref) do
          decode_refs(rest, n - 1, limits, [%{name: text, length: l_ref} | acc])
        end
    end
  end

  defp decode_refs(_rest, _n, _limits, _acc), do: {:incomplete, :header}

  defp consumed_refs(refs) do
    Enum.reduce(refs, 4, fn %{name: name}, acc -> acc + 4 + byte_size(name) + 1 + 4 end)
  end

  defp reference_name(name) do
    size = byte_size(name) - 1
    text = binary_part(name, 0, size)

    if binary_part(name, size, 1) == <<0>> and :binary.match(text, <<0>>) == :nomatch and
         String.valid?(text) do
      {:ok, text}
    else
      {:error,
       Error.new(:corrupt, :reference_name, "reference name is not a NUL-terminated string", %{
         format: :bam
       })}
    end
  end

  defp reference_length(length) when length >= 0, do: :ok

  defp reference_length(_length) do
    {:error,
     Error.new(:corrupt, :reference_length, "reference length is negative", %{format: :bam})}
  end

  defp consistent(%__MODULE__{lines: lines}, references, :strict) do
    sq =
      for %{type: "SQ", fields: fields} <- lines do
        {field(fields, "SN"), field(fields, "LN")}
      end

    cond do
      sq == [] ->
        :ok

      length(sq) != length(references) ->
        {:error,
         Error.new(
           :corrupt,
           :header_mismatch,
           "@SQ count does not match the binary reference dictionary",
           %{
             format: :bam
           }
         )}

      true ->
        Enum.zip(sq, references)
        |> Enum.reduce_while(:ok, fn {{name, length}, ref}, :ok ->
          with {:ok, parsed} <- parse_ln(length),
               true <- name == ref.name and parsed == ref.length do
            {:cont, :ok}
          else
            _ ->
              {:halt,
               {:error,
                Error.new(
                  :corrupt,
                  :header_mismatch,
                  "@SQ line does not match the binary reference dictionary",
                  %{
                    format: :bam
                  }
                )}}
          end
        end)
    end
  end

  defp consistent(_parsed, _references, :permissive), do: :ok

  defp parse_ln(nil), do: :error

  defp parse_ln(text) do
    case Integer.parse(text) do
      {value, ""} when value >= 0 -> {:ok, value}
      _ -> :error
    end
  end

  defp field(fields, key) do
    case List.keyfind(fields, key, 0) do
      {^key, value} -> value
      nil -> nil
    end
  end

  defp build_from_text(raw, logical, mode, _acc) do
    rows =
      logical
      |> String.split("\n")
      |> Enum.reject(&(&1 == ""))

    with {:ok, lines} <- parse_lines(rows, mode, 1, []) do
      hd = Enum.find(lines, &(&1.type == "HD"))
      fields = if hd, do: hd.fields, else: []

      header = %__MODULE__{
        raw_text: raw,
        lines: lines,
        references: [],
        name_index: %{},
        version: field(fields, "VN"),
        sort_order: field(fields, "SO"),
        grouping: field(fields, "GO"),
        subsorting: field(fields, "SS")
      }

      {:ok, header}
    end
  end

  defp parse_lines([], _mode, _number, acc), do: {:ok, Enum.reverse(acc)}

  defp parse_lines([row | rest], mode, number, acc) do
    case parse_line(row, mode, number) do
      {:ok, line} -> parse_lines(rest, mode, number + 1, [line | acc])
      {:error, _} = error -> error
    end
  end

  defp parse_line("@CO\t" <> comment, _mode, _number) do
    {:ok, %{type: "CO", fields: [{"CO", comment}], raw: "@CO\t" <> comment}}
  end

  defp parse_line("@" <> rest, mode, number) do
    case String.split(rest, "\t") do
      [type | fields] when byte_size(type) == 2 ->
        with :ok <- line_rules(type, fields, number, mode),
             {:ok, parsed} <- parse_fields(fields, type, mode) do
          {:ok, %{type: type, fields: parsed, raw: "@" <> rest}}
        end

      _ ->
        {:error,
         Error.new(:corrupt, :header_line, "header line #{number} is not @XX", %{
           format: :sam,
           line: number
         })}
    end
  end

  defp parse_line(_row, _mode, number) do
    {:error,
     Error.new(:corrupt, :header_line, "header line #{number} does not start with @", %{
       format: :sam,
       line: number
     })}
  end

  defp line_rules("HD", fields, number, mode) do
    cond do
      number != 1 and mode == :strict ->
        {:error,
         Error.new(:corrupt, :header_line, "@HD is not the first header line", %{
           format: :sam,
           line: number
         })}

      field_value(fields, "VN") == nil and mode == :strict ->
        {:error,
         Error.new(:corrupt, :header_line, "@HD is missing VN", %{format: :sam, line: number})}

      true ->
        :ok
    end
  end

  defp line_rules("SQ", fields, number, mode) do
    if mode == :permissive or
         (field_value(fields, "SN") != nil and field_value(fields, "LN") != nil) do
      :ok
    else
      {:error,
       Error.new(:corrupt, :header_line, "@SQ is missing SN or LN", %{format: :sam, line: number})}
    end
  end

  defp line_rules(type, _fields, _number, _mode) when type in ["RG", "PG", "CO"], do: :ok

  defp line_rules(_type, _fields, _number, _mode), do: :ok

  defp field_value(fields, key) do
    Enum.find_value(fields, fn field ->
      case field do
        <<^key::binary-size(2), ?:, value::binary>> -> value
        _ -> nil
      end
    end)
  end

  defp parse_fields(fields, "CO", _mode) do
    {:ok, [{"CO", Enum.join(fields, "\t")}]}
  end

  defp parse_fields(fields, _type, mode) do
    Enum.reduce_while(fields, {:ok, []}, fn field, {:ok, acc} ->
      case field do
        <<tag::binary-size(2), ?:, value::binary>> ->
          if mode == :permissive or tag_ok?(tag) do
            {:cont, {:ok, acc ++ [{tag, value}]}}
          else
            {:halt,
             {:error,
              Error.new(:corrupt, :header_line, "header tag #{tag} is not a SAM tag", %{
                format: :sam
              })}}
          end

        _ ->
          {:halt,
           {:error,
            Error.new(:corrupt, :header_line, "header field is not TAG:VALUE", %{format: :sam})}}
      end
    end)
  end

  defp tag_ok?(<<a, b>>) when a in ?A..?Z or a in ?a..?z do
    b in ?A..?Z or b in ?a..?z or b in ?0..?9
  end

  defp tag_ok?(_), do: false

  defp utf8(text, :permissive) do
    if String.valid?(text), do: :ok, else: :ok
  end

  defp utf8(text, :strict) do
    if String.valid?(text) do
      :ok
    else
      {:error, Error.new(:corrupt, :header_text, "header text is not UTF-8", %{format: :sam})}
    end
  end

  defp validate_references(references) do
    Enum.reduce_while(references, :ok, fn ref, :ok ->
      case ref do
        %{name: name, length: length}
        when is_binary(name) and name != "" and is_integer(length) and length >= 0 ->
          if :binary.match(name, <<0>>) == :nomatch do
            {:cont, :ok}
          else
            {:halt,
             {:error,
              Error.new(:invalid_argument, :reference_name, "reference name contains NUL", %{})}}
          end

        _ ->
          {:halt,
           {:error,
            Error.new(
              :invalid_argument,
              :reference,
              "a reference needs a name and a non-negative length",
              %{}
            )}}
      end
    end)
  end

  defp parse_with_refs(text, references) do
    with {:ok, header} <- parse_text(text, :strict) do
      {:ok, %{header | references: references, name_index: name_index(references)}}
    end
  end

  defp name_index(references) do
    references
    |> Enum.with_index()
    |> Map.new(fn {%{name: name}, index} -> {name, index} end)
  end

  defp encode_references(references) do
    encoded =
      Enum.map(references, fn %{name: name, length: length} ->
        named = name <> <<0>>
        [<<byte_size(named)::little-signed-32>>, named, <<length::little-signed-32>>]
      end)

    {:ok, encoded}
  end

  defp check_text(text) when is_binary(text) do
    if byte_size(text) <= 0x7FFFFFFF do
      :ok
    else
      {:error,
       Error.new(:resource_limit, :header_limit, "header text does not fit in a BAM length", %{
         format: :bam
       })}
    end
  end

  defp format_line_parts(%{raw: raw}) do
    String.split(raw, "\t")
  end

  defp format_line_parts(parts) when is_list(parts), do: parts
end
