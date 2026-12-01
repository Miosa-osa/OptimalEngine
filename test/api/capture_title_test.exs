defmodule OptimalEngine.API.CaptureTitleTest do
  use ExUnit.Case, async: false

  import Plug.Test
  import Plug.Conn

  alias OptimalEngine.API.Router
  alias OptimalEngine.Pipeline.Intake
  alias OptimalEngine.Store

  @opts Router.init([])

  setup do
    suffix = System.unique_integer([:positive])
    ws = "capture-title-#{suffix}"
    {:ok, ws: ws, suffix: suffix}
  end

  defp post_ingest(payload) do
    conn =
      conn(:post, "/api/ingest", Jason.encode!(payload))
      |> put_req_header("content-type", "application/json")
      |> put_peer_data(%{address: {127, 0, 0, 1}, port: 0, ssl_cert: nil})

    Router.call(conn, @opts)
  end

  test "derives title from first meaningful sentence when caller passes literal 'capture'", %{
    ws: ws
  } do
    text =
      "2026-11-30 Northwind Studio brand project. We finalized the visual direction and messaging hierarchy."

    conn =
      post_ingest(%{
        "text" => text,
        "workspace" => ws,
        "genre" => "note",
        "title" => "capture",
        "write_files" => false
      })

    assert conn.status == 200
    body = Jason.decode!(conn.resp_body)
    assert body["ok"] == true
    assert body["title"] == "2026-11-30 Northwind Studio brand project"

    {:ok, ctx} = Store.get_context(body["signal_id"])
    assert ctx.title == "2026-11-30 Northwind Studio brand project"
    refute ctx.title == "capture"
  end

  test "derives title when title is omitted, blank, or a capture command alias", %{ws: ws} do
    for placeholder <- [nil, "", "   ", "capture", "CAPTURE", "signal", "aware"] do
      payload =
        %{
          "text" => "\n\n---\n\nPricing review with enterprise prospects. Follow up Friday.",
          "workspace" => ws,
          "write_files" => false
        }
        |> then(fn p -> if is_nil(placeholder), do: p, else: Map.put(p, "title", placeholder) end)

      conn = post_ingest(payload)
      assert conn.status == 200
      body = Jason.decode!(conn.resp_body)

      {:ok, ctx} = Store.get_context(body["signal_id"])
      assert ctx.title == "Pricing review with enterprise prospects"
    end
  end

  test "respects an explicit non-placeholder title", %{ws: ws} do
    conn =
      post_ingest(%{
        "text" => "Detailed notes from the Monday call. Lots of action items.",
        "workspace" => ws,
        "title" => "Monday Leadership Sync",
        "write_files" => false
      })

    assert conn.status == 200
    body = Jason.decode!(conn.resp_body)
    {:ok, ctx} = Store.get_context(body["signal_id"])
    assert ctx.title == "Monday Leadership Sync"
  end

  test "uses markdown H1 heading when title is literal 'capture'", %{ws: ws} do
    conn =
      post_ingest(%{
        "text" => "# Q4 Delivery Retrospective\n\nEverything shipped on schedule.",
        "workspace" => ws,
        "title" => "capture",
        "write_files" => false
      })

    assert conn.status == 200
    body = Jason.decode!(conn.resp_body)
    {:ok, ctx} = Store.get_context(body["signal_id"])
    assert ctx.title == "Q4 Delivery Retrospective"
  end

  test "bounds long first lines cleanly without mid-word truncation", %{ws: ws} do
    long_line =
      "Quarterly architecture review covering storage reliability, multi-workspace graph indexing, entity extraction quality, and deployment rollouts across all customer environments"

    conn =
      post_ingest(%{
        "text" => long_line,
        "workspace" => ws,
        "title" => "capture",
        "write_files" => false
      })

    assert conn.status == 200
    body = Jason.decode!(conn.resp_body)
    {:ok, ctx} = Store.get_context(body["signal_id"])
    assert String.length(ctx.title) <= 80
    assert String.starts_with?(ctx.title, "Quarterly architecture review")
  end

  test "Intake.process without explicit title derives title from content", %{ws: ws} do
    {:ok, result} =
      Intake.process(
        "Shipping checklist for Optimal Engine release. Verify migrations first.",
        workspace_id: ws,
        write_files: false
      )

    assert result.signal.title == "Shipping checklist for Optimal Engine release"
    assert result.context.title == "Shipping checklist for Optimal Engine release"
  end
end
