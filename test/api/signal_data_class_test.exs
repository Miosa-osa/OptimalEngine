defmodule OptimalEngine.API.SignalDataClassTest do
  @moduledoc """
  Per-signal data classification and restricted sync exclusion (OE-021 / OE-022 Blocker 2).

  * `PUT /api/signals/:id/data-class` validates and updates a single signal's
    `data_class` (`public`, `internal`, `confidential`, `restricted`),
    preserving non-class security labels and metadata, synchronizing its linked
    `source_packages` and `chunks`, and clearing `Sync.GateCache`.
  * `GET /api/signals/:id`, `GET /api/read`, and `GET /api/batch/export/signals`
    expose `data_class` and `security_labels`.
  * Local reads remain available to authorized owners (local operator, `*`, or
    `restricted` label grant), while unprivileged keys cannot read or downgrade
    a `restricted` signal.
  * Any signal with `data_class == "restricted"` (or exceeding the peer's
    maximum data class ceiling) is never exported or synced out across
    `GET /api/sync/changes`, `Sync.changes/3`, `Sync.push/3`,
    `PolicyStore.releasable_mutations_after/4`, or non-`*` batch exports, even
    when its workspace is `confidential` or `sync_serve_max_class` is raised.
  """

  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test

  alias OptimalEngine.API.{RateLimiter, Router}
  alias OptimalEngine.Auth.ApiKey
  alias OptimalEngine.Storage.PolicyStore
  alias OptimalEngine.{Store, Sync, Workspace}

  @opts Router.init([])

  setup do
    RateLimiter.reset()
    n = System.unique_integer([:positive])
    slug = "sig-dc-ws-#{n}"

    {:ok, ws} =
      Workspace.create(%{
        slug: slug,
        name: "Signal Data Class #{n}",
        metadata: %{"data_class" => "confidential"}
      })

    on_exit(fn ->
      Application.delete_env(:optimal_engine, :sync_serve_max_class)
      Sync.disable("default", ws.id)
      Store.raw_query("DELETE FROM sync_mutations WHERE workspace_id = ?1", [ws.id])
      Store.raw_query("DELETE FROM sync_peers WHERE workspace_id = ?1", [ws.id])
      Store.raw_query("DELETE FROM chunks WHERE workspace_id = ?1", [ws.id])
      Store.raw_query("DELETE FROM claims WHERE workspace_id = ?1", [ws.id])
      Store.raw_query("DELETE FROM derivation_ledger WHERE workspace_id = ?1", [ws.id])
      Store.raw_query("DELETE FROM entities WHERE workspace_id = ?1", [ws.id])
      Store.raw_query("DELETE FROM graph_edges WHERE workspace_id = ?1", [ws.id])
      Store.raw_query("DELETE FROM contexts WHERE workspace_id = ?1", [ws.id])
      Store.raw_query("DELETE FROM source_packages WHERE workspace_id = ?1", [ws.id])
      Store.raw_query("DELETE FROM workspace_handles WHERE workspace_id = ?1", [ws.id])
      Store.raw_query("DELETE FROM workspaces WHERE id = ?1", [ws.id])
    end)

    {:ok, n: n, ws: ws}
  end

  defp request(method, path, body \\ nil, token \\ nil, headers \\ []) do
    conn =
      case body do
        nil ->
          conn(method, path)

        map ->
          conn(method, path, Jason.encode!(map))
          |> put_req_header("content-type", "application/json")
      end

    conn =
      if token,
        do: put_req_header(conn, "authorization", "Bearer " <> token),
        else: conn

    conn =
      Enum.reduce(headers, conn, fn {k, v}, acc -> put_req_header(acc, k, v) end)

    Router.call(conn, @opts)
  end

  defp decode(conn), do: Jason.decode!(conn.resp_body)

  defp ingest_signal(ws_id, text, extra \\ %{}) do
    body =
      Map.merge(
        %{"text" => text, "workspace" => ws_id, "write_files" => false},
        extra
      )

    conn = request(:post, "/api/ingest", body)
    assert conn.status == 200
    decode(conn)
  end

  describe "PUT /api/signals/:id/data-class" do
    test "sets every valid class, preserves non-class labels and metadata, and exposes data_class on reads",
         %{ws: ws} do
      ingested =
        ingest_signal(
          ws.id,
          "Quarterly treasury review covering liquidity covenants and audit schedule."
        )

      sig_id = ingested["signal_id"]
      sp_id = ingested["source_package_id"]

      # Attach a non-class access label and custom metadata key to verify preservation.
      {:ok, [[meta_json]]} =
        Store.raw_query("SELECT metadata FROM contexts WHERE id = ?1", [sig_id])

      patched_meta =
        Jason.decode!(meta_json)
        |> Map.put("security_labels", ["legal"])
        |> Map.put("custom_note", "keep-me")

      :ok =
        Store.raw_execute("UPDATE contexts SET metadata = ?1 WHERE id = ?2", [
          Jason.encode!(patched_meta),
          sig_id
        ])

      for {class, expected_prev} <- [
            {"public", nil},
            {"internal", "public"},
            {"confidential", "internal"},
            {"restricted", "confidential"}
          ] do
        conn =
          request(:put, "/api/signals/#{sig_id}/data-class", %{
            "workspace" => ws.id,
            "data_class" => class
          })

        assert conn.status == 200
        body = decode(conn)
        assert body["id"] == sig_id
        assert body["workspace_id"] == ws.id
        assert body["data_class"] == class
        assert body["previous_data_class"] == expected_prev
        assert body["security_labels"] == [class, "legal"]
      end

      # Custom metadata preserved and linked source_package synchronized.
      {:ok, [[final_meta_json]]} =
        Store.raw_query("SELECT metadata FROM contexts WHERE id = ?1", [sig_id])

      final_meta = Jason.decode!(final_meta_json)
      assert final_meta["custom_note"] == "keep-me"
      assert final_meta["data_class"] == "restricted"
      assert final_meta["security_labels"] == ["restricted", "legal"]

      {:ok, [[sp_labels_json, sp_meta_json]]} =
        Store.raw_query("SELECT security_labels, metadata FROM source_packages WHERE id = ?1", [
          sp_id
        ])

      assert "restricted" in Jason.decode!(sp_labels_json)
      assert Jason.decode!(sp_meta_json)["data_class"] == "restricted"

      # GET /api/signals/:id exposes data_class and security_labels.
      detail_conn = request(:get, "/api/signals/#{sig_id}?workspace=#{URI.encode_www_form(ws.id)}")
      assert detail_conn.status == 200
      detail = decode(detail_conn)
      assert detail["data_class"] == "restricted"
      assert detail["security_labels"] == ["restricted", "legal"]

      # GET /api/read exposes data_class and security_labels.
      read_conn =
        request(
          :get,
          "/api/read?" <>
            URI.encode_query(%{"id" => sig_id, "workspace" => ws.id, "tier" => "full"})
        )

      assert read_conn.status == 200
      read_body = decode(read_conn)
      assert read_body["data_class"] == "restricted"
      assert read_body["security_labels"] == ["restricted", "legal"]

      # GET /api/batch/export/signals exposes data_class for local operator.
      export_conn =
        request(:get, "/api/batch/export/signals?" <> URI.encode_query(%{"workspace" => ws.id}))

      assert export_conn.status == 200
      exported = Enum.find(decode(export_conn)["signals"], &(&1["id"] == sig_id))
      assert exported["data_class"] == "restricted"
      assert exported["security_labels"] == ["restricted", "legal"]
    end

    test "rejects invalid classes and returns 404 for missing or cross-workspace signals", %{
      n: n,
      ws: ws
    } do
      ingested =
        ingest_signal(ws.id, "Architecture memo for internal services and deployment topology.")

      sig_id = ingested["signal_id"]

      for invalid <- ["secret", "top-secret", "", nil, 42] do
        conn =
          request(:put, "/api/signals/#{sig_id}/data-class", %{
            "workspace" => ws.id,
            "data_class" => invalid
          })

        assert conn.status == 400
        body = decode(conn)
        assert body["error"] == "invalid_data_class"
        assert body["allowed"] == ~w(public internal confidential restricted)
      end

      missing =
        request(:put, "/api/signals/does-not-exist/data-class", %{
          "workspace" => ws.id,
          "data_class" => "restricted"
        })

      assert missing.status == 404

      {:ok, other_ws} = Workspace.create(%{slug: "sig-dc-other-#{n}", name: "Other #{n}"})

      on_exit(fn ->
        Store.raw_query("DELETE FROM workspace_handles WHERE workspace_id = ?1", [other_ws.id])
        Store.raw_query("DELETE FROM workspaces WHERE id = ?1", [other_ws.id])
      end)

      wrong_ws =
        request(:put, "/api/signals/#{sig_id}/data-class", %{
          "workspace" => other_ws.id,
          "data_class" => "restricted"
        })

      assert wrong_ws.status == 404
    end

    test "authorized owner can read and reclassify restricted signals while unprivileged keys cannot",
         %{ws: ws} do
      ingested =
        ingest_signal(ws.id, "Private executive compensation review and board equity schedule.")

      sig_id = ingested["signal_id"]

      assert request(:put, "/api/signals/#{sig_id}/data-class", %{
               "workspace" => ws.id,
               "data_class" => "restricted"
             }).status == 200

      {:ok, %{key: bare_token, id: bare_id}} =
        ApiKey.mint(%{
          name: "bare-writer-#{ws.id}",
          tenant_id: "default",
          scopes: ["read", "write"],
          workspace_scope: [ws.id],
          metadata: %{"allowed_security_labels" => ["public", "internal", "confidential"]}
        })

      {:ok, %{key: owner_token, id: owner_id}} =
        ApiKey.mint(%{
          name: "owner-reader-#{ws.id}",
          tenant_id: "default",
          scopes: ["read", "write"],
          workspace_scope: [ws.id],
          metadata: %{"allowed_security_labels" => ["*"]}
        })

      on_exit(fn ->
        ApiKey.revoke(bare_id)
        ApiKey.revoke(owner_id)
      end)

      # Unprivileged key cannot read via /api/signals/:id or /api/read, nor downgrade it.
      assert request(
               :get,
               "/api/signals/#{sig_id}?workspace=#{URI.encode_www_form(ws.id)}",
               nil,
               bare_token
             ).status == 404

      assert request(
               :get,
               "/api/read?" <> URI.encode_query(%{"id" => sig_id, "workspace" => ws.id}),
               nil,
               bare_token
             ).status == 404

      assert request(
               :put,
               "/api/signals/#{sig_id}/data-class",
               %{"workspace" => ws.id, "data_class" => "public"},
               bare_token
             ).status == 404

      # Export with non-* key withholds the restricted signal.
      export_bare =
        request(
          :get,
          "/api/batch/export/signals?" <> URI.encode_query(%{"workspace" => ws.id}),
          nil,
          bare_token
        )

      assert export_bare.status == 200
      refute Enum.any?(decode(export_bare)["signals"], &(&1["id"] == sig_id))
      assert decode(export_bare)["withheld"] >= 1

      # Authorized owner key with "*" label grant can still read locally.
      owner_detail =
        request(
          :get,
          "/api/signals/#{sig_id}?workspace=#{URI.encode_www_form(ws.id)}",
          nil,
          owner_token
        )

      assert owner_detail.status == 200
      assert decode(owner_detail)["data_class"] == "restricted"

      owner_read =
        request(
          :get,
          "/api/read?" <> URI.encode_query(%{"id" => sig_id, "workspace" => ws.id}),
          nil,
          owner_token
        )

      assert owner_read.status == 200
      assert decode(owner_read)["data_class"] == "restricted"
    end
  end

  describe "restricted signal sync exclusion" do
    test "a signal marked restricted in a confidential workspace is never exported or synced out",
         %{ws: ws} do
      {:ok, _} = Sync.enable("default", ws.id, "user:owner")

      secret =
        ingest_signal(
          ws.id,
          "Secret bank routing number 44910283 for acquisition escrow account."
        )

      normal =
        ingest_signal(
          ws.id,
          "Quarterly product roadmap summary for customer advisory council."
        )

      secret_id = secret["signal_id"]
      secret_sp_id = secret["source_package_id"]
      normal_id = normal["signal_id"]

      # Reclassify the secret signal to restricted AFTER ingest (so an unlabelled create already exists in the ledger).
      assert request(:put, "/api/signals/#{secret_id}/data-class", %{
               "workspace" => ws.id,
               "data_class" => "restricted"
             }).status == 200

      assert request(:put, "/api/signals/#{normal_id}/data-class", %{
               "workspace" => ws.id,
               "data_class" => "confidential"
             }).status == 200

      # 1. GET /api/sync/changes (default confidential ceiling) excludes the restricted signal and its source package.
      sync_conn =
        request(
          :get,
          "/api/sync/changes?" <> URI.encode_query(%{"workspace" => ws.id, "since" => 0})
        )

      assert sync_conn.status == 200
      mutations = decode(sync_conn)["mutations"]

      assert Enum.any?(
               mutations,
               &(&1["entity_type"] == "contexts" and &1["entity_id"] == normal_id)
             )

      refute Enum.any?(
               mutations,
               &(&1["entity_type"] == "contexts" and &1["entity_id"] == secret_id)
             )

      refute Enum.any?(
               mutations,
               &(&1["entity_type"] == "source_packages" and &1["entity_id"] == secret_sp_id)
             )

      refute Enum.any?(mutations, fn m ->
               Jason.encode!(m) =~ "44910283"
             end)

      # 2. Even if sync_serve_max_class or max_class is raised to "restricted", the restricted signal stays home.
      Application.put_env(:optimal_engine, :sync_serve_max_class, "restricted")

      raised_mutations = Sync.changes("default", ws.id, max_class: "restricted")["mutations"]

      assert Enum.any?(
               raised_mutations,
               &(&1["entity_type"] == "contexts" and &1["entity_id"] == normal_id)
             )

      refute Enum.any?(
               raised_mutations,
               &(&1["entity_type"] == "contexts" and &1["entity_id"] == secret_id)
             )

      refute Enum.any?(
               raised_mutations,
               &(&1["entity_type"] == "source_packages" and &1["entity_id"] == secret_sp_id)
             )

      refute Enum.any?(raised_mutations, fn m ->
               Jason.encode!(m) =~ "44910283"
             end)

      # 3. PolicyStore.releasable_mutations_after also excludes it.
      {:ok, released, _cursor} =
        PolicyStore.releasable_mutations_after(ws.id, 0, 500, "confidential")

      refute Enum.any?(released, &(&1.entity_id in [secret_id, secret_sp_id]))
      assert Enum.any?(released, &(&1.entity_id == normal_id))

      # 4. A peer with max_class "internal" also excludes the confidential sibling signal.
      internal_page = Sync.changes("default", ws.id, max_class: "internal")["mutations"]
      refute Enum.any?(internal_page, &(&1["entity_id"] == normal_id))
      refute Enum.any?(internal_page, &(&1["entity_id"] == secret_id))
    end
  end
end
