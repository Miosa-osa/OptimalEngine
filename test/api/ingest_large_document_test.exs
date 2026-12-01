defmodule OptimalEngine.API.IngestLargeDocumentTest do
  use ExUnit.Case, async: false

  import Plug.Test
  import Plug.Conn

  alias OptimalEngine.API.Router
  alias OptimalEngine.Graph
  alias OptimalEngine.Pipeline.Decomposer
  alias OptimalEngine.Pipeline.Parser.ParsedDoc
  alias OptimalEngine.Store

  @opts Router.init([])

  setup do
    suffix = System.unique_integer([:positive])
    ws = "large-ingest-#{suffix}"
    {:ok, ws: ws, suffix: suffix}
  end

  defp post_ingest(payload) do
    conn =
      conn(:post, "/api/ingest", Jason.encode!(payload))
      |> put_req_header("content-type", "application/json")
      |> put_peer_data(%{address: {127, 0, 0, 1}, port: 0, ssl_cert: nil})

    Router.call(conn, @opts)
  end

  defp build_chat_export(target_bytes) do
    header = "# Chat Export Full History\n\nSource: local export\n\n---\n\n"

    # Include multi-byte UTF-8 emojis, markdown horizontal rules, timestamps,
    # and varied prose so this mirrors a real ~180k-char chat export.
    message_block = fn idx ->
      "[2026-10-#{String.pad_leading(Integer.to_string(rem(idx, 28) + 1), 2, "0")} 14:22] " <>
        "Alex Rivera: Checking in on sprint milestone #{idx} 🚀 — we confirmed " <>
        "Optimal Engine indexing and Northwind Agency deliverables look solid ✅.\n\n" <>
        "[2026-10-#{String.pad_leading(Integer.to_string(rem(idx, 28) + 1), 2, "0")} 14:25] " <>
        "Samira Chen: Sounds good! Let's review the roadmap doc and follow up tomorrow 🙌.\n\n"
    end

    Stream.iterate(1, &(&1 + 1))
    |> Enum.reduce_while([header], fn idx, acc ->
      chunk = message_block.(idx)
      next = [chunk | acc]

      if IO.iodata_length(next) >= target_bytes do
        {:halt, next}
      else
        {:cont, next}
      end
    end)
    |> Enum.reverse()
    |> IO.iodata_to_binary()
  end

  test "POST /api/ingest handles a ~180,000-character markdown chat export without HTTP 500", %{
    ws: ws
  } do
    export_text = build_chat_export(185_000)
    assert byte_size(export_text) >= 180_000

    conn =
      post_ingest(%{
        "text" => export_text,
        "workspace" => ws,
        "genre" => "transcript",
        "node" => "team",
        "source_id" => "chat-export-180k",
        "write_files" => false
      })

    assert conn.status == 200, "expected 200, got #{conn.status}: #{conn.resp_body}"
    body = Jason.decode!(conn.resp_body)
    assert body["ok"] == true
    assert is_binary(body["signal_id"])

    {:ok, ctx} = Store.get_context(body["signal_id"])
    assert byte_size(ctx.content) == byte_size(export_text)
    assert ctx.title == "Chat Export Full History"
  end

  test "Decomposer produces valid UTF-8 chunks across multi-byte emoji boundaries" do
    # Build a single long paragraph (> 6 KB) packed with 4-byte emojis so the
    # 2048-byte sliding window lands inside multi-byte UTF-8 sequences if not aligned.
    para = String.duplicate("Hello 🚀 world ✅ test 🙌 ", 400)
    doc = ParsedDoc.new(signal_id: "utf8-test", text: para, modality: :text)

    {:ok, tree} = Decomposer.decompose(doc, window_bytes: 2048, overlap_bytes: 256)
    chunk_nodes = Enum.filter(tree.chunks, &(&1.scale == :chunk))
    assert length(chunk_nodes) > 2

    for chunk <- chunk_nodes do
      assert String.valid?(chunk.text), "chunk #{chunk.id} produced invalid UTF-8"
      assert {:ok, _} = Jason.encode(%{text: chunk.text})
    end
  end

  test "Graph bounds co-occurrence edge fan-out for documents with many entities", %{ws: ws} do
    many_entities = Enum.map(1..60, &"EntityMember#{&1}")

    edges =
      Graph.context_edges(%OptimalEngine.Context{
        id: "ctx-many-entities",
        node: "team",
        entities: many_entities,
        workspace_id: ws,
        tenant_id: "default"
      })

    co_occurs_edges = Enum.filter(edges, fn [_, _, rel | _] -> rel == "co_occurs" end)
    # Unbounded 60 entities would create 60*59 = 3540 edges; bounded cap keeps this fast.
    assert length(co_occurs_edges) <= 600
  end

  test "Router.handle_errors maps nested GenServer timeout exits to 503 busy, never 500" do
    conn =
      conn(:post, "/api/ingest")
      |> Map.put(:status, 500)

    nested_timeout =
      {{:timeout, {GenServer, :call, [OptimalEngine.Store.SQLite, {:insert_context, %{}}, 10_000]}},
       {GenServer, :call, [OptimalEngine.Pipeline.Intake, {:process, "text", []}, 30_000]}}

    resp = Router.handle_errors(conn, %{kind: :exit, reason: nested_timeout, stack: []})
    assert resp.status == 503
    assert Jason.decode!(resp.resp_body)["error"] == "busy"
  end
end
