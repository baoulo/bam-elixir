defmodule BAM.TutorialsTest do
  use ExUnit.Case, async: false

  test "checked tutorial snippets evaluate" do
    assert {:ok, count} = BAM.Tutorials.Check.run()
    assert count >= 9
  end
end
