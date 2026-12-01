defmodule BAM.BGZF do
  @moduledoc """
  Blocked GNU Zip (BGZF) members.

  A BAM file is a sequence of BGZF members, not an arbitrary gzip stream.
  Each member is a gzip member whose extra field contains a `BC` subfield.
  `BSIZE` in that subfield is the total member length minus one, and the
  uncompressed payload is at most 65_536 bytes. The file ends with a fixed
  28-byte empty member.

  A virtual offset is not a byte offset. The high bits are the file offset
  of the member that contains the byte. The low 16 bits are the offset of
  that byte within the member's uncompressed payload.

  Inflation and deflation use OTP `:zlib`. Members are independent and
  bounded, so a NIF is not required for the format to be correct.
  """

  import Bitwise

  alias BAM.Error

  @max_uncompressed 65_536
  @default_chunk 65_280

  @eof <<
    0x1F,
    0x8B,
    0x08,
    0x04,
    0x00,
    0x00,
    0x00,
    0x00,
    0x00,
    0xFF,
    0x06,
    0x00,
    0x42,
    0x43,
    0x02,
    0x00,
    0x1B,
    0x00,
    0x03,
    0x00,
    0x00,
    0x00,
    0x00,
    0x00,
    0x00,
    0x00,
    0x00,
    0x00
  >>

  defmodule Block do
    @moduledoc """
    One BGZF member that has already been checked.
    """

    defstruct [
      :coffset,
      :compressed_size,
      :uncompressed,
      :crc32,
      :isize,
      eof?: false
    ]

    @type t :: %__MODULE__{
            coffset: non_neg_integer() | nil,
            compressed_size: pos_integer(),
            uncompressed: binary(),
            crc32: non_neg_integer(),
            isize: non_neg_integer(),
            eof?: boolean()
          }
  end

  @doc """
  Maximum uncompressed payload, from the SAM specification.
  """
  @spec max_uncompressed() :: 65_536
  def max_uncompressed, do: @max_uncompressed

  @doc """
  The 28-byte empty member that terminates a BGZF stream.
  """
  @spec eof_block() :: binary()
  def eof_block, do: @eof

  @doc """
  Packs a file offset and an uncompressed offset into a virtual offset.

  ## Examples

      iex> BAM.BGZF.virtual_offset(100, 7)
      {:ok, 6_553_607}

      iex> BAM.BGZF.split_virtual_offset(6_553_607)
      {100, 7}
  """
  @spec virtual_offset(non_neg_integer(), non_neg_integer()) ::
          {:ok, non_neg_integer()} | {:error, Error.t()}
  def virtual_offset(coffset, uoffset)
      when is_integer(coffset) and coffset >= 0 and is_integer(uoffset) and uoffset >= 0 and
             uoffset <= 0xFFFF do
    {:ok, (coffset <<< 16) + uoffset}
  end

  def virtual_offset(_coffset, _uoffset) do
    {:error,
     Error.new(:invalid_argument, :virtual_offset, "uncompressed offset must fit in 16 bits", %{
       format: :bgzf
     })}
  end

  @doc """
  Splits a virtual offset into `{file_offset, uncompressed_offset}`.
  """
  @spec split_virtual_offset(non_neg_integer()) :: {non_neg_integer(), non_neg_integer()}
  def split_virtual_offset(voffset) when is_integer(voffset) and voffset >= 0 do
    {voffset >>> 16, voffset &&& 0xFFFF}
  end

  @doc """
  Parses one member from the front of `binary`.

  Returns the member and the unparsed tail. The tail may begin the next
  member. `opts` accepts `:offset`, recorded on the block as the file
  position of this member.
  """
  @spec parse_member(binary(), keyword()) :: {:ok, Block.t(), binary()} | {:error, Error.t()}
  def parse_member(binary, opts \\ []) when is_binary(binary) do
    offset = Keyword.get(opts, :offset, 0)
    context = %{format: :bgzf, offset: offset}

    with {:ok, header_size, _flags, bsize} <- header(binary, context),
         total = bsize + 1,
         :ok <- framed(binary, total, header_size, context),
         member = binary_part(binary, 0, total),
         rest = binary_part(binary, total, byte_size(binary) - total),
         {:ok, compressed, crc, isize} <- payload(member, header_size, context),
         {:ok, uncompressed} <- inflate(compressed, context),
         :ok <- check_sizes(uncompressed, isize, bsize, context),
         :ok <- check_crc(uncompressed, crc, context) do
      block = %Block{
        coffset: offset,
        compressed_size: total,
        uncompressed: uncompressed,
        crc32: crc,
        isize: isize,
        eof?: member == @eof
      }

      {:ok, block, rest}
    end
  end

  @doc """
  Reads the member that starts at `offset`.

  The read is sized from the `BC` subfield. It does not pull the following
  member.
  """
  @spec read_member(module(), term(), non_neg_integer(), map()) ::
          {:ok, Block.t(), non_neg_integer()} | {:error, Error.t()}
  def read_member(module, state, offset, context \\ %{})
      when is_atom(module) and is_integer(offset) and offset >= 0 and is_map(context) do
    base = Map.merge(%{format: :bgzf, offset: offset}, context)

    with {:ok, fixed} <- BAM.Source.pread_exact(module, state, offset, 12, base),
         {:ok, xlen} <- xlen(fixed, base),
         :ok <- bound_xlen(xlen, base),
         {:ok, extra} <- BAM.Source.pread_exact(module, state, offset + 12, xlen, base),
         {:ok, bsize} <- find_bsize(extra, base),
         total = bsize + 1,
         :ok <- bound_total(total, 12 + xlen, base),
         {:ok, member} <- BAM.Source.pread_exact(module, state, offset, total, base),
         {:ok, block, rest} <- parse_member(member, offset: offset) do
      if rest == <<>> do
        {:ok, block, offset + total}
      else
        {:error,
         Error.new(:corrupt, :bsize_mismatch, "BC subfield does not frame the member", base)}
      end
    end
  end

  @doc """
  Decompresses a whole BGZF stream, including a CSI index.

  The empty terminator is not included in the result.
  """
  @spec decompress_all(binary()) :: {:ok, binary()} | {:error, Error.t()}
  def decompress_all(binary) when is_binary(binary) do
    consume(binary, 0, [])
  end

  @doc """
  Builds one member. Returns `:expanded` when the gzip member would exceed
  65_536 bytes, which is the `BSIZE` limit.
  """
  @spec build_member(binary(), keyword()) :: {:ok, binary()} | {:error, Error.t() | :expanded}
  def build_member(uncompressed, opts \\ []) when is_binary(uncompressed) do
    level = Keyword.get(opts, :compression_level, 6)

    if byte_size(uncompressed) > @max_uncompressed do
      {:error,
       Error.new(:resource_limit, :bgzf_block, "uncompressed BGZF block exceeds 65536 bytes", %{
         format: :bgzf,
         bytes: byte_size(uncompressed)
       })}
    else
      case deflate(uncompressed, level) do
        {:ok, compressed} -> assemble(uncompressed, compressed)
        {:error, _} = error -> error
      end
    end
  end

  @doc """
  Compresses `data` into BGZF members followed by the empty terminator.

  `:compression_level` is the zlib level, 0 through 9. Level 0 stores the
  bytes. The member boundaries depend on the level and on the zlib version,
  so two OTP builds may not produce identical compressed bytes. The
  uncompressed payloads and the terminator do not depend on zlib.
  """
  @spec compress(binary(), keyword()) :: {:ok, binary()} | {:error, Error.t()}
  def compress(data, opts \\ []) when is_binary(data) do
    level = Keyword.get(opts, :compression_level, 6)

    if level in 0..9 do
      emit(data, @default_chunk, level, [])
    else
      {:error,
       Error.invalid_argument(:compression_level, "compression level must be 0..9", %{
         format: :bgzf
       })}
    end
  end

  defp consume(<<>>, _offset, acc) do
    {:ok, IO.iodata_to_binary(Enum.reverse(acc))}
  end

  defp consume(binary, offset, acc) do
    case parse_member(binary, offset: offset) do
      {:ok, %Block{eof?: true}, rest} ->
        if rest == <<>> do
          {:ok, IO.iodata_to_binary(Enum.reverse(acc))}
        else
          {:error,
           Error.new(:corrupt, :trailing_bytes, "bytes follow the BGZF terminator", %{
             format: :bgzf,
             offset: offset
           })}
        end

      {:ok, %Block{uncompressed: plain, compressed_size: size}, rest} ->
        consume(rest, offset + size, [plain | acc])

      {:error, _} = error ->
        error
    end
  end

  defp emit(<<>>, _take, _level, acc) do
    {:ok, IO.iodata_to_binary(Enum.reverse([@eof | acc]))}
  end

  defp emit(data, take, level, acc) do
    take = min(take, byte_size(data))
    chunk = binary_part(data, 0, take)

    case build_member(chunk, compression_level: level) do
      {:ok, member} ->
        rest = binary_part(data, take, byte_size(data) - take)
        emit(rest, @default_chunk, level, [member | acc])

      {:error, :expanded} when take > 1 ->
        emit(data, max(div(take, 2), 1), level, acc)

      {:error, :expanded} ->
        {:error,
         Error.new(:resource_limit, :bgzf_block, "a single byte does not fit in a BGZF member", %{
           format: :bgzf
         })}

      {:error, %Error{}} = error ->
        error
    end
  end

  defp assemble(uncompressed, compressed) do
    xlen = 6
    total = 18 + byte_size(compressed) + 8

    if total > @max_uncompressed do
      {:error, :expanded}
    else
      crc = :erlang.crc32(uncompressed)
      isize = byte_size(uncompressed)
      bsize = total - 1

      header = <<
        0x1F,
        0x8B,
        8,
        4,
        0::little-32,
        0,
        255,
        xlen::little-16,
        ?B,
        ?C,
        2::little-16,
        bsize::little-16
      >>

      {:ok, header <> compressed <> <<crc::little-32, isize::little-32>>}
    end
  end

  defp header(binary, context) when byte_size(binary) < 10 do
    {:error, truncated("BGZF member is shorter than a header", context)}
  end

  defp header(<<0x1F, 0x8B, 8, flags, _mtime::little-32, _xfl, _os, rest::binary>>, context) do
    cond do
      (flags &&& 0xE0) != 0 ->
        {:error, Error.new(:corrupt, :gzip_flags, "gzip reserved flags are set", context)}

      (flags &&& 0x04) == 0 ->
        {:error,
         Error.new(
           :invalid_magic,
           :not_bgzf,
           "gzip member has no extra field, so it is not BGZF",
           context
         )}

      byte_size(rest) < 8 ->
        {:error, truncated("BGZF member is shorter than a header", context)}

      true ->
        with {:ok, xlen, extra, after_extra} <- take_extra(rest, context),
             {:ok, bsize} <- find_bsize(extra, context),
             {:ok, _after_names, consumed} <- skip_names(after_extra, flags, context) do
          header_size = 12 + xlen + consumed
          {:ok, header_size, flags, bsize}
        end
    end
  end

  defp header(<<0x1F, 0x8B, _method, _rest::binary>>, context) do
    {:error, Error.new(:corrupt, :gzip_method, "gzip method is not deflate", context)}
  end

  defp header(_binary, context) do
    {:error, Error.new(:invalid_magic, :not_gzip, "byte stream is not a gzip member", context)}
  end

  defp xlen(<<0x1F, 0x8B, 8, flags, _mtime::little-32, _xfl, _os, xlen::little-16>>, context) do
    if (flags &&& 0x04) == 0 do
      {:error, Error.new(:invalid_magic, :not_bgzf, "gzip member has no BC subfield", context)}
    else
      {:ok, xlen}
    end
  end

  defp xlen(_binary, context) do
    {:error, Error.new(:invalid_magic, :not_gzip, "byte stream is not a gzip member", context)}
  end

  defp take_extra(<<xlen::little-16, rest::binary>>, context) do
    if byte_size(rest) < xlen do
      {:error, truncated("BGZF extra field is truncated", context)}
    else
      extra = binary_part(rest, 0, xlen)
      after_extra = binary_part(rest, xlen, byte_size(rest) - xlen)
      {:ok, xlen, extra, after_extra}
    end
  end

  defp take_extra(_rest, context) do
    {:error, truncated("BGZF extra length is truncated", context)}
  end

  defp find_bsize(extra, context), do: scan_subfields(extra, nil, context)

  defp scan_subfields(<<>>, nil, context) do
    {:error, Error.new(:invalid_magic, :not_bgzf, "gzip extra field has no BC subfield", context)}
  end

  defp scan_subfields(<<>>, bsize, _context), do: {:ok, bsize}

  defp scan_subfields(<<si1, si2, slen::little-16, rest::binary>>, found, context) do
    if byte_size(rest) < slen do
      {:error, Error.new(:corrupt, :extra_field, "gzip extra subfield is truncated", context)}
    else
      data = binary_part(rest, 0, slen)
      rest = binary_part(rest, slen, byte_size(rest) - slen)

      cond do
        si1 == ?B and si2 == ?C and slen == 2 and found == nil ->
          <<bsize::little-16>> = data
          scan_subfields(rest, bsize, context)

        si1 == ?B and si2 == ?C ->
          {:error,
           Error.new(
             :corrupt,
             :bsize_mismatch,
             "BGZF member has more than one BC subfield",
             context
           )}

        true ->
          scan_subfields(rest, found, context)
      end
    end
  end

  defp scan_subfields(_extra, _found, context) do
    {:error, Error.new(:corrupt, :extra_field, "gzip extra field is truncated", context)}
  end

  defp skip_names(rest, flags, context) do
    with {:ok, rest, name_bytes} <- maybe_cstring(rest, (flags &&& 0x08) != 0, context),
         {:ok, rest, comment_bytes} <- maybe_cstring(rest, (flags &&& 0x10) != 0, context),
         {:ok, rest, crc_bytes} <- maybe_header_crc(rest, (flags &&& 0x02) != 0, context) do
      {:ok, rest, name_bytes + comment_bytes + crc_bytes}
    end
  end

  defp maybe_cstring(rest, false, _context), do: {:ok, rest, 0}

  defp maybe_cstring(rest, true, context) do
    case :binary.match(rest, <<0>>) do
      {index, 1} -> {:ok, binary_part(rest, index + 1, byte_size(rest) - index - 1), index + 1}
      :nomatch -> {:error, truncated("gzip name or comment is truncated", context)}
    end
  end

  defp maybe_header_crc(rest, false, _context), do: {:ok, rest, 0}

  defp maybe_header_crc(rest, true, context) do
    if byte_size(rest) < 2 do
      {:error, truncated("gzip header CRC is truncated", context)}
    else
      {:ok, binary_part(rest, 2, byte_size(rest) - 2), 2}
    end
  end

  defp framed(binary, total, header_size, context) do
    cond do
      total > @max_uncompressed ->
        {:error,
         Error.new(
           :corrupt,
           :bsize_mismatch,
           "BC subfield points past the 65536-byte block limit",
           context
         )}

      header_size + 8 > total ->
        {:error,
         Error.new(
           :corrupt,
           :bsize_mismatch,
           "BC subfield is smaller than the gzip header",
           context
         )}

      byte_size(binary) < total ->
        {:error, truncated("BGZF member is truncated", Map.put(context, :expected, total))}

      true ->
        :ok
    end
  end

  defp payload(member, header_size, context) do
    total = byte_size(member)
    compressed_size = total - header_size - 8
    compressed = binary_part(member, header_size, compressed_size)
    <<crc::little-32, isize::little-32>> = binary_part(member, total - 8, 8)
    _ = context
    {:ok, compressed, crc, isize}
  end

  defp check_sizes(uncompressed, isize, _bsize, context) do
    size = byte_size(uncompressed)

    cond do
      size > @max_uncompressed ->
        {:error,
         Error.new(
           :resource_limit,
           :bgzf_block,
           "inflated BGZF block exceeds 65536 bytes",
           context
         )}

      size != isize ->
        {:error,
         Error.new(
           :checksum,
           :isize,
           "BGZF ISIZE does not match the inflated block",
           Map.put(context, :isize, isize)
         )}

      true ->
        :ok
    end
  end

  defp check_crc(uncompressed, crc, context) do
    actual = :erlang.crc32(uncompressed)

    if actual == crc do
      :ok
    else
      {:error,
       Error.new(:checksum, :crc32, "BGZF CRC32 does not match the inflated block", context)}
    end
  end

  defp bound_xlen(xlen, _context) when xlen <= @max_uncompressed, do: :ok

  defp bound_xlen(_xlen, context) do
    {:error,
     Error.new(
       :resource_limit,
       :bgzf_block,
       "gzip extra field is larger than a BGZF block",
       context
     )}
  end

  defp bound_total(total, header_at_least, context) do
    cond do
      total > @max_uncompressed ->
        {:error, Error.new(:corrupt, :bsize_mismatch, "BC subfield exceeds 65536 bytes", context)}

      total < header_at_least + 8 ->
        {:error,
         Error.new(
           :corrupt,
           :bsize_mismatch,
           "BC subfield is smaller than the bytes already read",
           context
         )}

      true ->
        :ok
    end
  end

  defp inflate(compressed, context) do
    z = :zlib.open()

    try do
      :ok = :zlib.inflateInit(z, -15)

      case inflate_all(z, compressed, []) do
        {:ok, parts} ->
          {:ok, IO.iodata_to_binary(Enum.reverse(parts))}

        {:error, reason} ->
          {:error,
           Error.new(
             :corrupt,
             :deflate,
             "BGZF deflate stream is not valid: #{inspect(reason)}",
             context
           )}
      end
    after
      :zlib.close(z)
    end
  end

  defp inflate_all(z, data, acc) do
    case :zlib.safeInflate(z, data) do
      {:continue, output} ->
        inflate_all(z, [], [output | acc])

      {:finished, output} ->
        :ok = :zlib.inflateEnd(z)
        {:ok, [output | acc]}

      {:error, reason} ->
        {:error, reason}
    end
  catch
    :error, reason -> {:error, reason}
  end

  defp deflate(uncompressed, level) do
    z = :zlib.open()

    try do
      :ok = :zlib.deflateInit(z, level, :deflated, -15, 8, :default)
      iodata = :zlib.deflate(z, uncompressed, :finish)
      :ok = :zlib.deflateEnd(z)
      {:ok, IO.iodata_to_binary(iodata)}
    catch
      :error, reason ->
        {:error,
         Error.new(:io, :deflate, "zlib deflate failed: #{inspect(reason)}", %{format: :bgzf})}
    after
      :zlib.close(z)
    end
  end

  defp truncated(message, context) do
    Error.new(:truncated, :truncated, message, context)
  end
end
