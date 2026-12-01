# Builds a tiny in-memory BAM file and prints a JSON object a caller can
# hand to another tool. Gnosis is not a dependency. The encoder below only
# understands maps, lists, binaries, integers, and nil.

{:ok, header} =
  BAM.Header.new([%{name: "chr1", length: 1000}], version: "1.6", sort_order: "coordinate")

alignment = %BAM.Alignment{
  qname: "read-1",
  flag: 0,
  reference: "chr1",
  pos: 0,
  mapq: 30,
  cigar: [{"M", 4}],
  sequence: "ACGT",
  quality_raw: <<40, 40, 40, 40>>,
  tags: [%BAM.Tag{name: "NM", type: "C", value: 0}]
}

{:ok, binary} = BAM.write({:memory, :binary}, header, [alignment], compression_level: 0)
{:ok, handle} = BAM.open({:memory, binary})
{:ok, info} = BAM.info(handle)
records = BAM.stream(handle) |> Enum.to_list()

payload = %{
  "format" => "bam",
  "version" => info.version,
  "references" =>
    Enum.map(info.references, fn ref -> %{"name" => ref.name, "length" => ref.length} end),
  "records" =>
    Enum.map(records, fn record ->
      %{
        "qname" => record.qname,
        "flag" => record.flag,
        "reference" => record.reference,
        "pos" => record.pos,
        "sequence" => record.sequence
      }
    end)
}

defmodule TinyJSON do
  def encode(value), do: IO.iodata_to_binary(encode_value(value))

  defp encode_value(nil), do: "null"
  defp encode_value(value) when is_integer(value), do: Integer.to_string(value)
  defp encode_value(value) when is_binary(value), do: [?", escape(value), ?"]

  defp encode_value(value) when is_list(value),
    do: ["[", Enum.map_intersperse(value, ?,, &encode_value/1), "]"]

  defp encode_value(value) when is_map(value) do
    pairs =
      value
      |> Enum.sort_by(fn {key, _} -> key end)
      |> Enum.map(fn {key, item} -> [encode_value(key), ?:, encode_value(item)] end)

    ["{", Enum.intersperse(pairs, ?,), "}"]
  end

  defp escape(binary), do: String.replace(binary, "\"", "\\\"")
end

IO.puts(TinyJSON.encode(payload))
