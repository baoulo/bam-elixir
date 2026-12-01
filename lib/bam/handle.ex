defmodule BAM.Handle do
  @moduledoc """
  Open BAM input.

  The struct is opaque. `source` and `state` implement `BAM.Source`. `gate`
  is shared by every copy of the handle so `BAM.close/1` and a stream that
  stops early release the same file.
  """

  defstruct [:source, :state, :origin, :mode, :limits, :gate]

  @type t :: %__MODULE__{
          source: module(),
          state: term(),
          origin: Path.t() | :memory,
          mode: :strict | :permissive,
          limits: BAM.Limits.t(),
          gate: pid()
        }
end
