defmodule TrackingSource do
  @moduledoc false

  @behaviour BAM.Source

  defstruct [:data, :agent]

  def open(binary) when is_binary(binary) do
    {:ok, agent} = Agent.start_link(fn -> %{reads: [], closed: false} end)
    {:ok, %__MODULE__{data: binary, agent: agent}}
  end

  @impl true
  def size(%__MODULE__{data: data}), do: {:ok, byte_size(data)}

  @impl true
  def pread(%__MODULE__{agent: agent, data: data}, offset, length)
      when is_integer(offset) and offset >= 0 and is_integer(length) and length >= 0 do
    Agent.update(agent, fn state -> %{state | reads: [{offset, length} | state.reads]} end)

    cond do
      offset >= byte_size(data) ->
        {:ok, <<>>}

      offset + length >= byte_size(data) ->
        {:ok, binary_part(data, offset, byte_size(data) - offset)}

      true ->
        {:ok, binary_part(data, offset, length)}
    end
  end

  @impl true
  def close(%__MODULE__{agent: agent} = state) do
    Agent.update(agent, fn s -> %{s | closed: true} end)
    {:ok, %{state | data: <<>>}}
  end

  def reads(%__MODULE__{agent: agent}), do: Agent.get(agent, fn s -> Enum.reverse(s.reads) end)
  def closed?(%__MODULE__{agent: agent}), do: Agent.get(agent, & &1.closed)
end
