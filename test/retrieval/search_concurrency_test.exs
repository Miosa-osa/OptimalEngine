defmodule OptimalEngine.Retrieval.SearchConcurrencyTest do
  @moduledoc """
  Searches run side by side.

  Every search used to run inside the one search process, so a search waiting
  on the embedder or on a large workspace held up every other search, and three
  searches at once each took about three times as long (OE-001, measured on
  2026-11-30: 0.5 s alone, 8 to 17 s each with three at once). A search now
  runs in the process that asks for it.

  The embedder's health is still asked of the search process, so searches from
  many short-lived processes share one probe instead of probing on every
  request.
  """

  use ExUnit.Case, async: false

  import OptimalEngine.TestSupport.RetrievalFixtures

  alias OptimalEngine.Retrieval.Search

  @vector [1.0, 0.0, 0.0, 0.0]

  setup do
    token = token()
    workspace = "#{token}-w"
    on_exit(fn -> delete_workspaces([workspace]) end)
    insert_context(workspace, "#{token}-1", "optimal://nodes/ranking/#{token}/a", token)
    {:ok, token: token, workspace: workspace}
  end

  test "a search held by the embedder does not hold up another search", ctx do
    test_pid = self()
    held = "held#{ctx.token}"
    {:ok, gate} = Agent.start_link(fn -> :closed end)

    # The first embedding of the held query waits until the test releases it;
    # every other input is answered at once.
    use_embedder(fn text ->
      if String.contains?(text, held) and Agent.get_and_update(gate, &{&1, :open}) == :closed do
        send(test_pid, {:embedding, self()})

        receive do
          :release -> :ok
        after
          4_000 -> :ok
        end
      end

      @vector
    end)

    slow =
      Task.async(fn ->
        Search.search("#{ctx.token} #{held}", workspace_id: ctx.workspace, mode: :hybrid)
      end)

    assert_receive {:embedding, stub}, 5_000

    quick =
      Task.async(fn -> Search.search(ctx.token, workspace_id: ctx.workspace, mode: :lexical) end)

    assert {:ok, {:ok, [_ | _]}} = Task.yield(quick, 2_000),
           "a search waited for another search's embedding"

    send(stub, :release)
    assert {:ok, [_ | _]} = Task.await(slow, 10_000)
  end

  test "searches from many processes share one embedder probe", ctx do
    test_pid = self()

    use_embedder(fn text ->
      if text == "probe", do: send(test_pid, :probe)
      @vector
    end)

    results =
      1..5
      |> Enum.map(fn _ ->
        Task.async(fn -> Search.search(ctx.token, workspace_id: ctx.workspace, mode: :auto) end)
      end)
      |> Task.await_many(10_000)

    assert Enum.all?(results, &match?({:ok, [_ | _]}, &1))
    assert_receive :probe, 1_000
    refute_receive :probe, 200
  end
end
