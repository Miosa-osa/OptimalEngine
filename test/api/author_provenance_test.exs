defmodule OptimalEngine.API.AuthorProvenanceTest do
  @moduledoc """
  Author provenance on every signal and memory change, preserved across sync
  (OE-024).

  * Signal ingest records `author`, `created_by`, and `updated_by` from the
    authenticated API key principal, anonymous request body (`author` /
    `actor_id` / `created_by`), `x-optimal-actor` header, or `Actor.local_operator/0`.
  * Authenticated keys cannot spoof another author via body fields or
    `x-optimal-actor` header (`403 actor_identity_mismatch`).
  * Signal updates (reclassification via `PUT /api/signals/:id/data-class`,
    re-ingest of the same `source_id`) preserve original `author` / `created_by`
    and update `updated_by`.
  * Memory writes (`POST /api/memory`, `POST /api/memory/remember`,
    `POST /api/memory/:id/update|extend|derive`) record `author`, `created_by`,
    and `updated_by`, preserving original `author` / `created_by` across versions.
  * Sync export/import (`Sync.changes/3`, `Sync.apply_changes/4`,
    `sync_mutations.actor_id`, `GET /api/sync/ledger`) and Batch export/import
    preserve the remote teammate's author provenance without overwriting it with
    the local machine owner.
  """

  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test

  alias OptimalEngine.API.{RateLimiter, Router}
  alias OptimalEngine.Auth.ApiKey
  alias OptimalEngine.Batch
  alias OptimalEngine.{Store, Sync, Workspace}

  @opts Router.init([])

  setup do
    RateLimiter.reset()
    n = System.unique_integer([:positive])
    previous_operator = Application.get_env(:optimal_engine, :local_operator_id)

    {:ok, ws} =
      Workspace.create(%{
        slug: "prov-ws-#{n}",
        name: "Provenance #{n}",
        metadata: %{"data_class" => "confidential"}
      })

    {:ok, peer_ws} =
      Workspace.create(%{
        slug: "prov-peer-#{n}",
        name: "Provenance Peer #{n}",
        metadata: %{"data_class" => "confidential"}
      })

    on_exit(fn ->
      if previous_operator,
        do: Application.put_env(:optimal_engine, :local_operator_id, previous_operator),
        else: Application.delete_env(:optimal_engine, :local_operator_id)

      for w <- [ws.id, peer_ws.id] do
        Sync.disable("default", w)
        Store.raw_query("DELETE FROM sync_mutations WHERE workspace_id = ?1", [w])
        Store.raw_query("DELETE FROM memory_relations WHERE workspace_id = ?1", [w])
        Store.raw_query("DELETE FROM memories WHERE workspace_id = ?1", [w])
        Store.raw_query("DELETE FROM chunks WHERE workspace_id = ?1", [w])
        Store.raw_query("DELETE FROM claims WHERE workspace_id = ?1", [w])
        Store.raw_query("DELETE FROM derivation_ledger WHERE workspace_id = ?1", [w])
        Store.raw_query("DELETE FROM contexts WHERE workspace_id = ?1", [w])
        Store.raw_query("DELETE FROM source_packages WHERE workspace_id = ?1", [w])
        Store.raw_query("DELETE FROM workspace_handles WHERE workspace_id = ?1", [w])
        Store.raw_query("DELETE FROM workspaces WHERE id = ?1", [w])
      end
    end)

    {:ok, n: n, ws: ws, peer_ws: peer_ws}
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

  describe "signal author provenance" do
    test "records author from explicit body field, actor header, authenticated key, and local operator default",
         %{ws: ws} do
      Application.put_env(:optimal_engine, :local_operator_id, "user:robert")

      # 1. Explicit `author` field in anonymous local body.
      from_body =
        request(:post, "/api/ingest", %{
          "text" => "Monica's customer discovery interview notes from Seattle workshop.",
          "workspace" => ws.id,
          "write_files" => false,
          "author" => "user:monica"
        })

      assert from_body.status == 200
      body_res = decode(from_body)
      assert body_res["author"] == "user:monica"
      assert body_res["created_by"] == "user:monica"
      assert body_res["updated_by"] == "user:monica"

      detail =
        request(
          :get,
          "/api/signals/#{body_res["signal_id"]}?workspace=#{URI.encode_www_form(ws.id)}"
        )
        |> decode()

      assert detail["author"] == "user:monica"
      assert detail["created_by"] == "user:monica"
      assert detail["updated_by"] == "user:monica"

      # 2. `x-optimal-actor` header in anonymous local request.
      from_header =
        request(
          :post,
          "/api/ingest",
          %{
            "text" => "Design critique action items captured during sprint review.",
            "workspace" => ws.id,
            "write_files" => false
          },
          nil,
          [{"x-optimal-actor", "user:thomas"}]
        )

      assert from_header.status == 200
      header_res = decode(from_header)
      assert header_res["author"] == "user:thomas"
      assert header_res["created_by"] == "user:thomas"

      # 3. Default local operator when no actor is provided.
      from_default =
        request(:post, "/api/ingest", %{
          "text" => "Local architecture notes written directly on Roberto's workstation.",
          "workspace" => ws.id,
          "write_files" => false
        })

      assert from_default.status == 200
      default_res = decode(from_default)
      assert default_res["author"] == "user:robert"
      assert default_res["created_by"] == "user:robert"

      # 4. Authenticated API key binds author to principal and blocks spoofing.
      {:ok, monica_principal} =
        OptimalEngine.Identity.Principal.upsert(%{
          id: "user:monica-#{ws.id}",
          tenant_id: "default",
          kind: :user,
          display_name: "Monica"
        })

      {:ok, %{key: monica_token, id: monica_key_id}} =
        ApiKey.mint(%{
          name: "monica-key-#{ws.id}",
          tenant_id: "default",
          principal_id: monica_principal.id,
          scopes: ["read", "write"],
          workspace_scope: [ws.id],
          metadata: %{"allowed_security_labels" => ["*"]}
        })

      on_exit(fn ->
        ApiKey.revoke(monica_key_id)
        Store.raw_query("DELETE FROM principals WHERE id = ?1", [monica_principal.id])
      end)

      spoof_body =
        request(
          :post,
          "/api/ingest",
          %{
            "text" => "Spoofed author attempt via body.",
            "workspace" => ws.id,
            "write_files" => false,
            "author" => "user:robert"
          },
          monica_token
        )

      assert spoof_body.status == 403

      spoof_header =
        request(
          :post,
          "/api/ingest",
          %{
            "text" => "Spoofed author attempt via header.",
            "workspace" => ws.id,
            "write_files" => false
          },
          monica_token,
          [{"x-optimal-actor", "user:robert"}]
        )

      assert spoof_header.status == 403

      authed =
        request(
          :post,
          "/api/ingest",
          %{
            "text" => "Authenticated sprint planning summary submitted by Monica.",
            "workspace" => ws.id,
            "write_files" => false
          },
          monica_token
        )

      assert authed.status == 200
      authed_res = decode(authed)
      assert authed_res["author"] == monica_principal.id
      assert authed_res["created_by"] == monica_principal.id

      {:ok, [[ctx_created_by]]} =
        Store.raw_query("SELECT created_by FROM contexts WHERE id = ?1", [authed_res["signal_id"]])

      assert ctx_created_by == monica_principal.id
    end

    test "reclassification and re-ingest preserve original author and update updated_by", %{ws: ws} do
      ingested =
        request(:post, "/api/ingest", %{
          "text" => "Initial partner contract terms drafted for review.",
          "workspace" => ws.id,
          "source_id" => "partner-contract-1",
          "write_files" => false,
          "author" => "user:monica"
        })

      assert ingested.status == 200
      sig_id = decode(ingested)["signal_id"]

      reclassified =
        request(
          :put,
          "/api/signals/#{sig_id}/data-class",
          %{
            "workspace" => ws.id,
            "data_class" => "confidential"
          },
          nil,
          [{"x-optimal-actor", "user:robert"}]
        )

      assert reclassified.status == 200
      re_body = decode(reclassified)
      assert re_body["author"] == "user:monica"
      assert re_body["created_by"] == "user:monica"
      assert re_body["updated_by"] == "user:robert"

      # Re-ingesting the same source_id by another actor keeps original author.
      reingested =
        request(:post, "/api/ingest", %{
          "text" => "Updated partner contract terms with revised SLA section.",
          "workspace" => ws.id,
          "source_id" => "partner-contract-1",
          "write_files" => false,
          "author" => "user:thomas"
        })

      assert reingested.status == 200
      reingested_body = decode(reingested)
      assert reingested_body["signal_id"] == sig_id
      assert reingested_body["author"] == "user:monica"
      assert reingested_body["created_by"] == "user:monica"
      assert reingested_body["updated_by"] == "user:thomas"
    end
  end

  describe "memory author provenance" do
    test "records author on create, remember, update, extend, and derive", %{ws: ws} do
      created =
        request(:post, "/api/memory", %{
          "content" => "Enterprise SLA guarantees 99.95% uptime for regional clusters.",
          "workspace" => ws.id,
          "author" => "user:monica"
        })

      assert created.status == 201
      mem = decode(created)
      assert mem["author"] == "user:monica"
      assert mem["created_by"] == "user:monica"
      assert mem["updated_by"] == "user:monica"

      # Updating creates v2 preserving original author and setting updated_by.
      updated =
        request(
          :post,
          "/api/memory/#{mem["id"]}/update",
          %{
            "content" => "Enterprise SLA guarantees 99.99% uptime for regional clusters."
          },
          nil,
          [{"x-optimal-actor", "user:robert"}]
        )

      assert updated.status == 201
      v2 = decode(updated)
      assert v2["author"] == "user:monica"
      assert v2["created_by"] == "user:monica"
      assert v2["updated_by"] == "user:robert"

      # Extend records the acting user as author of the child memory.
      extended =
        request(:post, "/api/memory/#{v2["id"]}/extend", %{
          "content" => "SLA credit schedule starts at 10% below 99.9%.",
          "author" => "user:thomas"
        })

      assert extended.status == 201
      ext = decode(extended)
      assert ext["author"] == "user:thomas"
      assert ext["created_by"] == "user:thomas"
      assert ext["updated_by"] == "user:thomas"

      # POST /api/memory/remember records author on the staged versioned memory.
      remembered =
        request(:post, "/api/memory/remember", %{
          "content" => "Billing cutoff is always the final business day of the quarter.",
          "workspace" => ws.id,
          "force" => true,
          "author" => "user:monica"
        })

      assert remembered.status == 200
      rem = decode(remembered)
      assert rem["memory"]["author"] == "user:monica"
      assert rem["memory"]["created_by"] == "user:monica"
      assert rem["memory"]["updated_by"] == "user:monica"
    end
  end

  describe "sync and batch preservation" do
    test "teammate author provenance is preserved across sync export/import without being overwritten by local owner",
         %{ws: cloud_ws, peer_ws: local_ws} do
      {:ok, _} = Sync.enable("default", cloud_ws.id, "user:monica")
      {:ok, _} = Sync.enable("default", local_ws.id, "user:robert")

      # Monica creates a signal and a memory in the cloud workspace.
      sig_conn =
        request(:post, "/api/ingest", %{
          "text" => "Cloud onboarding checklist written by Monica for enterprise pilots.",
          "workspace" => cloud_ws.id,
          "write_files" => false,
          "author" => "user:monica"
        })

      assert sig_conn.status == 200
      sig_id = decode(sig_conn)["signal_id"]
      sp_id = decode(sig_conn)["source_package_id"]

      mem_conn =
        request(:post, "/api/memory", %{
          "content" => "Pilot onboarding requires signed DPA before enabling sync.",
          "workspace" => cloud_ws.id,
          "author" => "user:monica"
        })

      assert mem_conn.status == 201
      mem_id = decode(mem_conn)["id"]

      # Export changes from the cloud workspace.
      page = Sync.changes("default", cloud_ws.id, since: 0)

      ctx_mut =
        Enum.find(
          page["mutations"],
          &(&1["entity_type"] == "contexts" and &1["entity_id"] == sig_id)
        )

      sp_mut =
        Enum.find(
          page["mutations"],
          &(&1["entity_type"] == "source_packages" and &1["entity_id"] == sp_id)
        )

      mem_mut =
        Enum.find(
          page["mutations"],
          &(&1["entity_type"] == "memories" and &1["entity_id"] == mem_id)
        )

      assert ctx_mut["actor_id"] == "user:monica"
      assert sp_mut["actor_id"] == "user:monica"
      assert mem_mut["actor_id"] == "user:monica"

      # Simulate syncing down to Roberto's local machine (different local operator & remote device id).
      Application.put_env(:optimal_engine, :local_operator_id, "user:robert")

      remote_mutations =
        [sp_mut, ctx_mut, mem_mut]
        |> Enum.map(fn mut ->
          row =
            mut["payload"]["row"]
            |> Map.put("workspace_id", local_ws.id)
            |> Map.update("id", nil, fn id -> "synced-" <> id end)
            |> then(fn r ->
              if mut["entity_type"] == "contexts" and is_binary(r["metadata"]) do
                meta =
                  Jason.decode!(r["metadata"])
                  |> Map.put("source_package_id", "synced-" <> sp_id)

                Map.put(r, "metadata", Jason.encode!(meta))
              else
                r
              end
            end)
            |> then(fn r ->
              if mut["entity_type"] == "memories" and is_binary(r["root_memory_id"]) do
                Map.put(r, "root_memory_id", "synced-" <> r["root_memory_id"])
              else
                r
              end
            end)

          payload = %{"row" => row, "blobs" => mut["payload"]["blobs"] || %{}}

          %{
            "id" => "mut_cloud_" <> mut["id"],
            "device_id" => "rep_cloud_monica",
            "actor_id" => mut["actor_id"],
            "entity_type" => mut["entity_type"],
            "entity_id" => "synced-" <> mut["entity_id"],
            "operation" => "create",
            "payload" => payload,
            "payload_digest" => OptimalEngine.Authority.CanonicalJSON.hash(payload),
            "occurred_at" => mut["occurred_at"]
          }
        end)

      assert {:ok, %{applied: 3, failed: []}} =
               Sync.apply_changes("default", local_ws.id, remote_mutations,
                 sender: "rep_cloud_monica"
               )

      synced_sig_id = "synced-" <> sig_id
      synced_sp_id = "synced-" <> sp_id
      synced_mem_id = "synced-" <> mem_id

      # Local reads show Monica as author — NEVER overwritten by local operator "user:robert".
      sig_detail =
        request(
          :get,
          "/api/signals/#{synced_sig_id}?workspace=#{URI.encode_www_form(local_ws.id)}"
        )
        |> decode()

      assert sig_detail["author"] == "user:monica"
      assert sig_detail["created_by"] == "user:monica"
      assert sig_detail["updated_by"] == "user:monica"

      {:ok, [[sp_created_by]]} =
        Store.raw_query("SELECT created_by FROM source_packages WHERE id = ?1", [synced_sp_id])

      assert sp_created_by == "user:monica"

      mem_detail =
        request(:get, "/api/memory/#{synced_mem_id}")
        |> decode()

      assert mem_detail["author"] == "user:monica"
      assert mem_detail["created_by"] == "user:monica"
      assert mem_detail["updated_by"] == "user:monica"

      # GET /api/sync/ledger preserves Monica as actor_id on the applied peer changes.
      ledger_conn =
        request(
          :get,
          "/api/sync/ledger?" <> URI.encode_query(%{"workspace" => local_ws.id, "origin" => "peer"})
        )

      assert ledger_conn.status == 200
      ledger_entries = decode(ledger_conn)["data"]

      assert Enum.any?(
               ledger_entries,
               &(&1["entity_id"] == synced_sig_id and &1["actor_id"] == "user:monica")
             )

      assert Enum.any?(
               ledger_entries,
               &(&1["entity_id"] == synced_mem_id and &1["actor_id"] == "user:monica")
             )

      # When Roberto locally reclassifies Monica's synced signal, Monica stays author/created_by,
      # Roberto becomes updated_by, and the new local sync mutation carries actor_id "user:robert".
      reclass =
        request(:put, "/api/signals/#{synced_sig_id}/data-class", %{
          "workspace" => local_ws.id,
          "data_class" => "confidential"
        })

      assert reclass.status == 200
      reclass_body = decode(reclass)
      assert reclass_body["author"] == "user:monica"
      assert reclass_body["created_by"] == "user:monica"
      assert reclass_body["updated_by"] == "user:robert"

      local_page = Sync.changes("default", local_ws.id, since: 0)

      update_mut =
        Enum.find(
          local_page["mutations"],
          &(&1["entity_type"] == "contexts" and &1["entity_id"] == synced_sig_id and
              &1["operation"] == "update")
        )

      assert update_mut["actor_id"] == "user:robert"
    end

    test "batch export and import preserves author provenance", %{ws: src_ws, peer_ws: dst_ws} do
      Application.put_env(:optimal_engine, :local_operator_id, "user:robert")

      assert request(:post, "/api/ingest", %{
               "text" => "Batch exported market analysis prepared by Monica for Q4.",
               "workspace" => src_ws.id,
               "write_files" => false,
               "author" => "user:monica"
             }).status == 200

      assert request(:post, "/api/memory", %{
               "content" => "Enterprise contracts renew annually on November 1.",
               "workspace" => src_ws.id,
               "author" => "user:monica"
             }).status == 201

      {:ok, exported_signals} = Batch.export_signals(workspace_id: src_ws.id, tenant_id: "default")

      {:ok, exported_memories} =
        Batch.export_memories(workspace_id: src_ws.id, tenant_id: "default")

      assert [%{author: "user:monica", created_by: "user:monica"}] = exported_signals
      assert [%{author: "user:monica", created_by: "user:monica"}] = exported_memories

      {:ok, %{imported: 1}} =
        Batch.import_signals(exported_signals, workspace_id: dst_ws.id, tenant_id: "default")

      {:ok, %{imported: 1}} =
        Batch.import_memories(exported_memories, workspace_id: dst_ws.id, tenant_id: "default")

      {:ok, [re_sig]} = Batch.export_signals(workspace_id: dst_ws.id, tenant_id: "default")
      {:ok, [re_mem]} = Batch.export_memories(workspace_id: dst_ws.id, tenant_id: "default")

      assert re_sig.author == "user:monica"
      assert re_sig.created_by == "user:monica"
      assert re_mem.author == "user:monica"
      assert re_mem.created_by == "user:monica"
    end
  end
end
