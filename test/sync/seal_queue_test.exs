defmodule OptimalEngine.Sync.SealQueueTest do
  use ExUnit.Case, async: false
  alias OptimalEngine.Sync.SealQueue

  test "queued seals take turns, skip dead waiters and survive a lost writer" do
    parent = self()

    enter = fn ->
      spawn(fn ->
        SealQueue.run(fn ->
          send(parent, {:entered, self()})

          receive do
            :done -> :ok
          end
        end)
      end)
    end

    owner = enter.()
    assert_receive {:entered, ^owner}, 1_000
    first = enter.()
    wait_for_busy_queue(1)
    lost = enter.()
    wait_for_busy_queue(2)
    last = enter.()
    wait_for_busy_queue(3)
    ref = Process.monitor(lost)
    Process.exit(lost, :kill)
    assert_receive {:DOWN, ^ref, _, ^lost, _}, 1_000
    refute_received {:entered, _}
    Process.exit(owner, :kill)
    assert_receive {:entered, ^first}, 1_000
    refute_received {:entered, _}
    send(first, :done)
    assert_receive {:entered, ^last}, 1_000
    send(last, :done)
    assert SealQueue.run(fn -> :next end) == :next
  end

  test "a failed seal releases the queue and propagates its error to the caller" do
    assert_raise RuntimeError, "failed", fn -> SealQueue.run(fn -> raise "failed" end) end
    assert SealQueue.run(fn -> :success end) == :success
  end

  defp wait_for_busy_queue(count, tries \\ 200)
  defp wait_for_busy_queue(_, 0), do: flunk("seal did not queue")

  defp wait_for_busy_queue(count, tries) do
    if :queue.len(:sys.get_state(SealQueue).waiting) != count do
      Process.sleep(5)
      wait_for_busy_queue(count, tries - 1)
    end
  end
end
