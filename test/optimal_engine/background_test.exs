defmodule OptimalEngine.BackgroundTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias OptimalEngine.Background

  test "returns what the pass returns" do
    assert Background.guard("Test", :fallback, fn -> :done end) == :done
  end

  test "turns an exception into the fallback and logs it" do
    log =
      capture_log([level: :warning], fn ->
        assert Background.guard("Test", :fallback, fn -> raise "boom" end) == :fallback
      end)

    assert log =~ "[Test] pass failed: boom"
  end

  test "turns a call that timed out into the fallback instead of crashing the caller" do
    {:ok, slow} = Agent.start_link(fn -> nil end)
    pass = fn -> Agent.get(slow, fn _ -> Process.sleep(200) end, 10) end

    log =
      capture_log([level: :warning], fn ->
        assert Background.guard("Test", :fallback, pass) == :fallback
      end)

    assert log =~ "[Test] pass skipped, a call did not answer"
    assert Process.alive?(self())
  end
end
