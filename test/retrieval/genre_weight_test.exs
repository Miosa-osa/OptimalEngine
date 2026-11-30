defmodule OptimalEngine.Retrieval.GenreWeightTest do
  @moduledoc """
  A connector's bulk activity log ranks below the meeting or document that
  answers a content question.

  In agency-miosa, "Agency MIOSA brand logo colors typography" returned the
  daily HighLevel digests ("HighLevel AgencyMIOSA: 8 messages, 0 contacts",
  score 13.93) ahead of every meeting (4.99): a digest repeats the account's
  name, its contacts and its asset links in every message it lists, so its
  term frequencies beat a meeting that discusses the brand once (OE-004,
  2026-11-30). Logs (genre `log`, which OptimalOS gives every connector
  digest) now weigh a third in full-text relevance, configurable per genre
  with `genre_weights` in config.yaml.
  """

  use ExUnit.Case, async: false

  import OptimalEngine.TestSupport.RetrievalFixtures

  alias OptimalEngine.{Context, Routing, Signal, Store}
  alias OptimalEngine.Retrieval.Search

  setup do
    token = token()
    workspace = "#{token}-w"
    on_exit(fn -> delete_workspaces([workspace]) end)
    {:ok, token: token, workspace: workspace}
  end

  defp insert(ctx, id, genre, title, content) do
    :ok =
      Store.insert_context(%Context{
        id: "#{ctx.token}-#{id}",
        uri: "optimal://inbox/#{ctx.token}/#{id}",
        type: :signal,
        signal: %Signal{genre: genre},
        path: "#{id}.md",
        title: title,
        content: content,
        l0_abstract: "abstract",
        l1_overview: "overview",
        node: "inbox",
        sn_ratio: 0.5,
        created_at: stored_at(),
        modified_at: stored_at(),
        workspace_id: ctx.workspace
      })
  end

  describe "Routing.genre_weight_for/2" do
    test "a log weighs a third and every other genre 1.0 by default" do
      topology = %{half_lives: %{"default" => 720}}
      assert Routing.genre_weight_for(topology, "log") == 1 / 3
      assert Routing.genre_weight_for(topology, "transcript") == 1.0
      assert Routing.genre_weight_for(topology, "note") == 1.0
    end

    test "config.yaml's genre_weights replace the default and add genres; bad weights are left out" do
      root =
        Path.join(System.tmp_dir!(), "optimal-genre-weights-#{System.unique_integer([:positive])}")

      File.mkdir_p!(root)
      config = Path.join(root, "config.yaml")

      File.write!(config, """
      genre_weights:
        log: 0.5
        note: 2
        email: "heavy"
        message: -1
        report: 11
      """)

      paths =
        Map.new(
          [:topology_path, :topology_full_path],
          &{&1, Application.get_env(:optimal_engine, &1)}
        )

      on_exit(fn ->
        Enum.each(paths, fn {key, value} -> Application.put_env(:optimal_engine, key, value) end)
        File.rm_rf!(root)
      end)

      Application.put_env(:optimal_engine, :topology_path, config)
      Application.put_env(:optimal_engine, :topology_full_path, Path.join(root, "topology.yaml"))

      assert {:ok, topology} = Routing.load()
      assert topology.genre_weights == %{"log" => 0.5, "note" => 2.0}
      assert Routing.genre_weight_for(topology, "email") == 1.0
      assert Routing.genre_weight_for(topology, "transcript") == 1.0
    end
  end

  describe "search" do
    # Both contexts are as long and as new as each other and hold every word of
    # the query, so only the term frequencies and the genre separate them: the
    # log repeats each word three times, the meeting says each once. With
    # BM25's saturation the log's text match is between 1.18 and 3 times the
    # meeting's whatever the store's average length, so it ranked first and,
    # weighed at a third, now ranks second.
    test "a log that repeats the query's words ranks below the meeting that answers it", ctx do
      [a, b, c] = for suffix <- ~w(a b c), do: "#{ctx.token}#{suffix}"
      words = "#{a} #{b} #{c}"

      insert(
        ctx,
        "log",
        "log",
        "HighLevel digest one",
        "#{words} #{words} #{words} messages contacts sent"
      )

      insert(
        ctx,
        "meeting",
        "transcript",
        "Brand review one",
        "#{words} the kit keeps the mark the palette and the type"
      )

      assert {:ok, results} =
               Search.search(words,
                 workspace_id: ctx.workspace,
                 mode: :lexical,
                 as_of: stored_at()
               )

      assert Enum.map(results, & &1.id) == ["#{ctx.token}-meeting", "#{ctx.token}-log"]
    end

    test "a log that is the only match still ranks, and the hit says its genre", ctx do
      insert(ctx, "log", "log", "HighLevel digest one", "#{ctx.token}only messages contacts sent")

      conn = get("/api/search?q=#{ctx.token}only&workspace=#{ctx.workspace}&mode=lexical")
      assert conn.status == 200
      assert [%{"id" => id, "genre" => "log"}] = Jason.decode!(conn.resp_body)["results"]
      assert id == "#{ctx.token}-log"
    end
  end
end
