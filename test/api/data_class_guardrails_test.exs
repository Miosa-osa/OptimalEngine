defmodule OptimalEngine.API.DataClassGuardrailsTest do
  @moduledoc """
  Workspace data classes, per-signal ingest classification, and the restricted
  workspace sync gate (OE-021).

  * `PUT /api/workspaces/:id/data-class` (and optional `data_class` on `POST`
    and `PATCH /api/workspaces`) sets a workspace's `metadata.data_class` to
    `public`, `internal`, `confidential`, or `restricted`.
  * `POST /api/ingest` accepts optional `data_class` and `security_labels`,
    persisting them onto the Source Package and Context metadata.
  * Sync refuses to serve any `restricted` workspace regardless of individual
    row labels or the Engine's serving ceiling.
  """

  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test

  alias OptimalEngine.API.{RateLimiter, Router}
  alias OptimalEngine.Auth.ApiKey
  alias OptimalEngine.{Store, Sync, Workspace}

  @opts Router.init([])

  setup do
    RateLimiter.reset()
    n = System.unique_integer([:positive])
    slug = "dc-ws-#{n}"
    {:ok, ws} = Workspace.create(%{slug: slug, name: "Data Class #{n}"})

    on_exit(fn ->
      Application.delete_env(:optimal_engine, :sync_serve_max_class)
      Sync.disable("default", ws.id)
      Store.raw_query("DELETE FROM sync_mutations WHERE workspace_id = ?1", [ws.id])
      Store.raw_query("DELETE FROM contexts WHERE workspace_id = ?1", [ws.id])
      Store.raw_query("DELETE FROM source_packages WHERE workspace_id = ?1", [ws.id])
      Store.raw_query("DELETE FROM workspace_handles WHERE workspace_id = ?1", [ws.id])
      Store.raw_query("DELETE FROM workspaces WHERE id = ?1", [ws.id])
    end)

    {:ok, n: n, ws: ws}
  end

  defp request(method, path, body \\ nil, token \\ nil) do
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

    Router.call(conn, @opts)
  end

  defp decode(conn), do: Jason.decode!(conn.resp_body)

  defp context_labels(id) do
    {:ok, [[metadata_json]]} = Store.raw_query("SELECT metadata FROM contexts WHERE id = ?1", [id])
    metadata = Jason.decode!(metadata_json || "{}")
    Map.get(metadata, "security_labels", [])
  end

  describe "workspace data_class routes" do
    test "PUT /api/workspaces/:id/data-class sets every valid class and preserves metadata", %{
      ws: ws
    } do
      {:ok, _} = Workspace.update(ws.id, %{metadata: %{"preset" => "team", "note" => "keep"}})

      for class <- ~w(public internal confidential restricted) do
        conn = request(:put, "/api/workspaces/#{ws.id}/data-class", %{"data_class" => class})
        assert conn.status == 200
        body = decode(conn)
        assert body["data_class"] == class
        assert body["metadata"]["data_class"] == class
        assert body["metadata"]["preset"] == "team"
        assert body["metadata"]["note"] == "keep"
      end

      {:ok, reloaded} = Workspace.get(ws.id)
      assert reloaded.metadata["data_class"] == "restricted"
      assert reloaded.metadata["preset"] == "team"
    end

    test "PUT /api/workspaces/:id/data-class rejects invalid classes and missing workspaces", %{
      ws: ws
    } do
      for invalid <- ["secret", "", nil, 42] do
        conn = request(:put, "/api/workspaces/#{ws.id}/data-class", %{"data_class" => invalid})
        assert conn.status == 400
        body = decode(conn)
        assert body["error"] == "invalid_data_class"
        assert body["allowed"] == ~w(public internal confidential restricted)
      end

      missing =
        request(:put, "/api/workspaces/default:does-not-exist/data-class", %{
          "data_class" => "restricted"
        })

      assert missing.status == 404
    end

    test "PATCH /api/workspaces/:id and POST /api/workspaces accept data_class", %{n: n, ws: ws} do
      patched = request(:patch, "/api/workspaces/#{ws.id}", %{"data_class" => "restricted"})
      assert patched.status == 200
      assert decode(patched)["data_class"] == "restricted"
      assert decode(patched)["metadata"]["data_class"] == "restricted"

      bad_patch = request(:patch, "/api/workspaces/#{ws.id}", %{"data_class" => "unknown"})
      assert bad_patch.status == 400
      assert decode(bad_patch)["error"] == "invalid_data_class"

      created_slug = "dc-created-#{n}"

      on_exit(fn ->
        created_id = "default:#{created_slug}"
        Store.raw_query("DELETE FROM workspace_handles WHERE workspace_id = ?1", [created_id])
        Store.raw_query("DELETE FROM workspaces WHERE id = ?1", [created_id])
      end)

      created =
        request(:post, "/api/workspaces", %{
          "slug" => created_slug,
          "name" => "Created Restricted",
          "data_class" => "restricted"
        })

      assert created.status == 201
      assert decode(created)["data_class"] == "restricted"
      assert decode(created)["metadata"]["data_class"] == "restricted"

      bad_create =
        request(:post, "/api/workspaces", %{
          "slug" => "dc-bad-#{n}",
          "name" => "Bad Class",
          "data_class" => "top-secret"
        })

      assert bad_create.status == 400
      assert decode(bad_create)["error"] == "invalid_data_class"
    end

    test "PUT /api/workspaces/:id/data-class requires topology:write grant", %{ws: ws} do
      {:ok, %{key: writer_token, id: writer_key_id}} =
        ApiKey.mint(%{
          name: "dc-writer-#{ws.id}",
          tenant_id: "default",
          scopes: ["read", "write"],
          workspace_scope: [ws.id]
        })

      {:ok, %{key: topo_token, id: topo_key_id}} =
        ApiKey.mint(%{
          name: "dc-topo-#{ws.id}",
          tenant_id: "default",
          scopes: ["topology:write"],
          workspace_scope: [ws.id]
        })

      on_exit(fn ->
        ApiKey.revoke(writer_key_id)
        ApiKey.revoke(topo_key_id)
      end)

      denied =
        request(
          :put,
          "/api/workspaces/#{ws.id}/data-class",
          %{"data_class" => "restricted"},
          writer_token
        )

      assert denied.status == 403

      allowed =
        request(
          :put,
          "/api/workspaces/#{ws.id}/data-class",
          %{"data_class" => "restricted"},
          topo_token
        )

      assert allowed.status == 200
      assert decode(allowed)["data_class"] == "restricted"
    end
  end

  describe "POST /api/ingest data_class and security_labels" do
    test "stores data_class and security_labels on source package and context metadata", %{ws: ws} do
      conn =
        request(:post, "/api/ingest", %{
          "text" => "Quarterly legal review notes with privileged terms for counsel.",
          "workspace" => ws.id,
          "write_files" => false,
          "data_class" => "restricted",
          "security_labels" => ["legal", "restricted"]
        })

      assert conn.status == 200
      body = decode(conn)
      assert body["ok"] == true
      assert body["security_labels"] == ["restricted", "legal"]
      assert context_labels(body["signal_id"]) == ["restricted", "legal"]

      {:ok, [[sp_labels_json]]} =
        Store.raw_query("SELECT security_labels FROM source_packages WHERE id = ?1", [
          body["source_package_id"]
        ])

      assert Jason.decode!(sp_labels_json) == ["restricted", "legal"]
    end

    test "accepts security_labels without data_class and rejects invalid values", %{ws: ws} do
      ok_conn =
        request(:post, "/api/ingest", %{
          "text" => "Internal engineering roadmap notes for the platform team.",
          "workspace" => ws.id,
          "write_files" => false,
          "security_labels" => ["confidential", "engineering"]
        })

      assert ok_conn.status == 200
      body = decode(ok_conn)
      assert body["security_labels"] == ["confidential", "engineering"]
      assert context_labels(body["signal_id"]) == ["confidential", "engineering"]

      bad_class =
        request(:post, "/api/ingest", %{
          "text" => "Should not be stored with an invalid data class.",
          "workspace" => ws.id,
          "write_files" => false,
          "data_class" => "secret"
        })

      assert bad_class.status == 400
      assert decode(bad_class)["error"] == "invalid_data_class"

      for bad <- ["confidential", [""], [123]] do
        bad_labels =
          request(:post, "/api/ingest", %{
            "text" => "Should not be stored with invalid security labels.",
            "workspace" => ws.id,
            "write_files" => false,
            "security_labels" => bad
          })

        assert bad_labels.status == 400
        assert decode(bad_labels)["error"] =~ "security_labels"
      end
    end

    test "a restricted signal in a confidential workspace stays home during sync", %{ws: ws} do
      assert request(:put, "/api/workspaces/#{ws.id}/data-class", %{
               "data_class" => "confidential"
             }).status == 200

      {:ok, _} = Sync.enable("default", ws.id, "user:owner")

      restricted_resp =
        request(:post, "/api/ingest", %{
          "text" => "Wire transfer authorization code 98412 for treasury account.",
          "workspace" => ws.id,
          "write_files" => false,
          "data_class" => "restricted"
        })

      public_resp =
        request(:post, "/api/ingest", %{
          "text" => "Public product changelog entry for release 0.4.0.",
          "workspace" => ws.id,
          "write_files" => false,
          "data_class" => "public"
        })

      assert restricted_resp.status == 200
      assert public_resp.status == 200
      restricted_id = decode(restricted_resp)["signal_id"]
      public_id = decode(public_resp)["signal_id"]

      sync_conn =
        request(
          :get,
          "/api/sync/changes?" <> URI.encode_query(%{"workspace" => ws.id, "since" => 0})
        )

      assert sync_conn.status == 200
      mutations = decode(sync_conn)["mutations"]

      assert Enum.any?(
               mutations,
               &(&1["entity_type"] == "contexts" and &1["entity_id"] == public_id)
             )

      refute Enum.any?(
               mutations,
               &(&1["entity_type"] == "contexts" and &1["entity_id"] == restricted_id)
             )
    end
  end

  describe "restricted workspace sync gate" do
    test "refuses to serve a restricted workspace regardless of row labels or engine ceiling", %{
      ws: ws
    } do
      {:ok, _} = Sync.enable("default", ws.id, "user:owner")

      ingest =
        request(:post, "/api/ingest", %{
          "text" => "Publicly labelled announcement inside a workspace later marked restricted.",
          "workspace" => ws.id,
          "write_files" => false,
          "data_class" => "public"
        })

      assert ingest.status == 200
      public_id = decode(ingest)["signal_id"]

      # While internal, sync serves the public row.
      before =
        request(
          :get,
          "/api/sync/changes?" <> URI.encode_query(%{"workspace" => ws.id, "since" => 0})
        )

      assert before.status == 200

      assert Enum.any?(
               decode(before)["mutations"],
               &(&1["entity_type"] == "contexts" and &1["entity_id"] == public_id)
             )

      # Mark workspace restricted via the HTTP route.
      set_restricted =
        request(:put, "/api/workspaces/#{ws.id}/data-class", %{"data_class" => "restricted"})

      assert set_restricted.status == 200

      # GET /api/sync/changes refuses with 403 workspace_restricted even for public rows.
      refused =
        request(
          :get,
          "/api/sync/changes?" <> URI.encode_query(%{"workspace" => ws.id, "since" => 0})
        )

      assert refused.status == 403
      assert decode(refused)["error"] == "workspace_restricted"

      # Even raising the Engine ceiling or passing max_class: "restricted" never releases or applies it.
      Application.put_env(:optimal_engine, :sync_serve_max_class, "restricted")

      still_refused =
        request(
          :get,
          "/api/sync/changes?" <> URI.encode_query(%{"workspace" => ws.id, "since" => 0})
        )

      assert still_refused.status == 403
      assert decode(still_refused)["error"] == "workspace_restricted"

      assert Sync.changes("default", ws.id, max_class: "restricted")["mutations"] == []

      assert {:error, :workspace_class_above_gate} =
               Sync.apply_changes("default", ws.id, [], max_class: "restricted")

      # Lowering the workspace class back to confidential re-enables sync for the public row.
      Application.delete_env(:optimal_engine, :sync_serve_max_class)

      set_conf =
        request(:put, "/api/workspaces/#{ws.id}/data-class", %{"data_class" => "confidential"})

      assert set_conf.status == 200

      after_lower =
        request(
          :get,
          "/api/sync/changes?" <> URI.encode_query(%{"workspace" => ws.id, "since" => 0})
        )

      assert after_lower.status == 200

      assert Enum.any?(
               decode(after_lower)["mutations"],
               &(&1["entity_type"] == "contexts" and &1["entity_id"] == public_id)
             )
    end
  end
end
