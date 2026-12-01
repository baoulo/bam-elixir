defmodule BAM.Error do
  @moduledoc """
  Failure returned by the public BAM API.

  `message` is safe to show to a caller. It names the format, the operation,
  and a file offset or line when those are known. It does not include file
  bytes. `reason` is an atom defined by this library. Tag names, reference
  names, and other file bytes are never turned into atoms.

  `category` is the stable class a caller can match on. `context` carries
  small identifiers such as `:format`, `:path`, `:offset`, `:virtual_offset`,
  and `:line`.
  """

  defexception [:reason, :category, :message, :cause, context: %{}]

  @type category ::
          :not_implemented
          | :not_found
          | :io
          | :closed
          | :invalid_argument
          | :invalid_magic
          | :truncated
          | :checksum
          | :resource_limit
          | :corrupt
          | :unsupported

  @type t :: %__MODULE__{
          reason: atom(),
          category: category(),
          message: String.t(),
          cause: term(),
          context: map()
        }

  @categories ~w(
    not_implemented
    not_found
    io
    closed
    invalid_argument
    invalid_magic
    truncated
    checksum
    resource_limit
    corrupt
    unsupported
  )a

  @doc """
  Builds an error.

  `context` is merged with `%{format: format}` when `:format` is passed
  separately through the map the caller already built.
  """
  @spec new(category(), atom(), String.t(), map()) :: t()
  def new(category, reason, message, context \\ %{})
      when category in @categories and is_atom(reason) and is_binary(message) and is_map(context) do
    %__MODULE__{
      reason: reason,
      category: category,
      message: message,
      cause: nil,
      context: context
    }
  end

  @impl true
  def message(%__MODULE__{message: message}) when is_binary(message), do: message

  @doc """
  Error for a path that does not exist.
  """
  @spec not_found(Path.t()) :: t()
  def not_found(path) when is_binary(path) do
    new(:not_found, :enoent, "file not found: #{path}", %{path: path, format: :bam})
  end

  @doc """
  Error for an operation on a handle that was already released.
  """
  @spec closed(atom()) :: t()
  def closed(operation) when is_atom(operation) do
    new(:closed, :closed, "#{operation} called on a closed handle", %{
      operation: operation,
      format: :bam
    })
  end

  @doc """
  Error for a caller value this function does not accept.
  """
  @spec invalid_argument(atom(), String.t(), map()) :: t()
  def invalid_argument(reason, message, context \\ %{})
      when is_atom(reason) and is_binary(message) do
    new(:invalid_argument, reason, message, Map.put_new(context, :format, :bam))
  end

  @doc """
  Error for a feature this version does not implement.
  """
  @spec unsupported(atom(), String.t(), map()) :: t()
  def unsupported(reason, message, context \\ %{}) when is_atom(reason) and is_binary(message) do
    new(:unsupported, reason, message, Map.put_new(context, :format, :bam))
  end
end
