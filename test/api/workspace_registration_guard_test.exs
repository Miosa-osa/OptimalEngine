defmodule OptimalEngine.API.WorkspaceRegistrationGuardTest do
  @moduledoc """
  Regression tests for OE-016: HTTP writes to unregistered workspaces are
  refused at the Engine itself (`404 workspace_not_registered`), while
  registered workspaces, workspace creation/bootstrap, read-only routes, and
  steward repairs continue to work cleanly.
  """

  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test

  alias OptimalEngine.API.{Router, WorkspaceAuthPlug}
  alias OptimalEngine.Auth.ApiKey
  alias OptimalEngine.{Organization, Store, Workspace}
  alias OptimalEngine.Tenancy.Tenant
  alias OptimalEngine.Workspace.Filesystem

  @opts Router.init([])

  defp request(method, path, body \\ nil, headers \\ []) do
    conn =
      case body do
        nil ->
          conn(method, path)

        map ->
          conn(method, path, Jason.encode!(map))
          |> put_req_header("content-type", "application/json")
      end

    conn = Enum.reduce(headers, conn, fn {k, v}, acc -> put_req_header(acc, k, v) end)
    Router.call(conn, @opts)
  end

  defp json_body(conn), do: Jason.decode!(conn.resp_body)

  defp with_registration_guard(value, fun) do
    original = Application.get_env(:optimal_engine, :workspaces)

    case value do
      :unset ->
        Application.delete_env(:optimal_engine, :workspaces)

      bool when is_boolean(bool) ->
        Application.put_env(:optimal_engine, :workspaces, require_registered_on_write: bool)
    end

    try do
      fun.()
    after
      if is_nil(original) do
        Application.delete_env(:optimal_engine, :workspaces)
      else
        Application.put_env(:optimal_engine, :workspaces, original)
      end
    end
  end

  defp with_auth_required(fun) do
    original = Application.get_env(:optimal_engine, :auth, [])
    Application.put_env(:optimal_engine, :auth, Keyword.merge(original, auth_required: true))

    try do
      fun.()
    after
      Application.put_env(:optimal_engine, :auth, original)
    end
  end

  setup do
    n = System.unique_integer([:positive])
    {:ok, n: n}
  end

  describe "Workspace.registered?/2 and default config" do
    test "defaults to fail-closed (true) when unconfigured" do
      with_registration_guard(:unset, fn ->
        assert WorkspaceAuthPlug.require_registered_on_write?() == true
      end)
    end

    test "distinguishes registered, unregistered, and foreign-tenant workspaces", %{n: n} do
      assert Workspace.registered?("default", "default") == true
      refute Workspace.registered?("default:unregistered-#{n}", "default")
      refute Workspace.registered?("bare-unregistered-#{n}", "default")

      slug = "reg-unit-#{n}"
      {:ok, ws} = Workspace.create(%{tenant_id: "default", slug: slug, name: "Reg Unit #{n}"})

      assert Workspace.registered?(ws.id, "default") == true
      refute Workspace.registered?(ws.id, "other-tenant-#{n}")
    end
  end

  describe "HTTP write enforcement when require_registered_on_write is enabled" do
    test "refuses POST /api/ingest to unregistered tenant-prefixed and bare workspaces without writing rows or directories",
         %{n: n} do
      root = Application.get_env(:optimal_engine, :root_path)

      with_registration_guard(true, fn ->
        for ws_id <- ["default:partner-unreg-#{n}", "bare-unreg-#{n}"] do
          conn =
            request(:post, "/api/ingest", %{
              "text" => "Partner notes that should never land in an unregistered workspace.",
              "workspace" => ws_id
            })

          assert conn.status == 404, "#{ws_id}: #{conn.status} #{conn.resp_body}"

          assert %{"error" => "workspace_not_registered", "workspace_id" => ^ws_id} =
                   json_body(conn)

          assert {:ok, [[0]]} =
                   Store.raw_query("SELECT COUNT(*) FROM contexts WHERE workspace_id = ?1", [
                     ws_id
                   ])

          refute File.exists?(Filesystem.path(root, ws_id))
        end
      end)
    end

    test "refuses writes across memory, batch import, and app data routes for unregistered workspaces",
         %{n: n} do
      ws_id = "default:ghost-write-#{n}"

      with_registration_guard(true, fn ->
        for {path, body} <- [
              {"/api/memory", %{"content" => "Should be refused", "workspace" => ws_id}},
              {"/api/memory/remember", %{"content" => "Should be refused", "workspace" => ws_id}},
              {"/api/batch/import/signals",
               %{
                 "workspace" => ws_id,
                 "signals" => [%{"content" => "Batch signal for ghost workspace."}]
               }},
              {"/api/data/collections",
               %{
                 "workspace" => ws_id,
                 "name" => "tasks",
                 "fields" => [%{"name" => "title", "type" => "string", "required" => true}]
               }}
            ] do
          conn = request(:post, path, body)
          assert conn.status == 404, "#{path}: #{conn.status} #{conn.resp_body}"

          assert %{"error" => "workspace_not_registered", "workspace_id" => ^ws_id} =
                   json_body(conn)
        end
      end)
    end

    test "allows workspace registration via POST /api/workspaces and subsequent writes succeed", %{
      n: n
    } do
      slug = "registered-ok-#{n}"

      with_registration_guard(true, fn ->
        create_conn =
          request(:post, "/api/workspaces", %{
            "slug" => slug,
            "name" => "Registered OK #{n}"
          })

        assert create_conn.status == 201, create_conn.resp_body
        ws_id = json_body(create_conn)["id"]
        assert ws_id == "default:#{slug}"

        ingest_conn =
          request(:post, "/api/ingest", %{
            "text" => "Registered workspace ingest succeeds cleanly.",
            "workspace" => ws_id,
            "write_files" => false
          })

        assert ingest_conn.status == 200, ingest_conn.resp_body

        mem_conn =
          request(:post, "/api/memory", %{
            "content" => "Registered workspace memory succeeds cleanly.",
            "workspace" => ws_id
          })

        assert mem_conn.status == 201, mem_conn.resp_body
      end)
    end

    test "allows writes to the seeded implicit default workspace and read-only routes on unregistered workspaces",
         %{n: n} do
      unreg = "default:read-only-#{n}"

      with_registration_guard(true, fn ->
        # Implicit "default" workspace is seeded in workspaces table.
        ingest_default =
          request(:post, "/api/ingest", %{
            "text" => "Implicit default workspace write still succeeds.",
            "write_files" => false
          })

        assert ingest_default.status == 200, ingest_default.resp_body

        # Read-only GET and read-only POST remain allowed.
        assert request(:get, "/api/graph?workspace=#{unreg}").status == 200
        assert request(:get, "/api/search?q=hello&workspace=#{unreg}").status == 200

        rag_conn =
          request(:post, "/api/rag", %{
            "query" => "hello",
            "workspace" => unreg
          })

        assert rag_conn.status == 200, rag_conn.resp_body
      end)
    end

    test "preserves security precedence: foreign tenant 404, scoped key 403, invalid dir 400, renamed slug 409",
         %{n: n} do
      with_registration_guard(true, fn ->
        # 1. Foreign tenant prefix stays 404 "workspace not found".
        foreign =
          request(:post, "/api/ingest", %{
            "text" => "Foreign tenant write.",
            "workspace" => "other-tenant-#{n}:secret"
          })

        assert foreign.status == 404
        assert %{"error" => "workspace not found"} = json_body(foreign)

        # 2. Reserved engine directory stays 400 "invalid workspace".
        bad_dir =
          request(:post, "/api/ingest", %{
            "text" => "Reserved dir write.",
            "workspace" => "default:nodes"
          })

        assert bad_dir.status == 400
        assert %{"error" => "invalid workspace"} = json_body(bad_dir)

        # 3. Renamed workspace slug stays 409 "not_a_workspace_id" pointing to real id.
        {:ok, renamed_ws} =
          Workspace.create(%{
            tenant_id: "default",
            slug: "orig-slug-#{n}",
            name: "Original #{n}"
          })

        new_slug = "renamed-slug-#{n}"
        {:ok, _} = Workspace.update(renamed_ws.id, %{slug: new_slug})

        renamed_conn =
          request(:post, "/api/ingest", %{
            "text" => "Write using renamed slug.",
            "workspace" => "default:#{new_slug}"
          })

        assert renamed_conn.status == 409

        assert %{"error" => "not_a_workspace_id", "workspace_id" => renamed_ws.id} ==
                 json_body(renamed_conn)

        # 4. Scoped API key cannot probe unregistered workspace existence outside its scope.
        {:ok, allowed_ws} =
          Workspace.create(%{
            tenant_id: "default",
            slug: "scoped-ok-#{n}",
            name: "Scoped OK #{n}"
          })

        with_auth_required(fn ->
          {:ok, %{key: token}} =
            ApiKey.mint(%{
              tenant_id: "default",
              name: "narrow-writer-#{n}",
              scopes: ["read", "write"],
              workspace_scope: [allowed_ws.id]
            })

          out_of_scope =
            request(
              :post,
              "/api/ingest",
              %{"text" => "Probe unregistered.", "workspace" => "default:unreg-probe-#{n}"},
              [{"authorization", "Bearer " <> token}]
            )

          assert out_of_scope.status == 403
          assert %{"error" => "workspace_scope_denied"} = json_body(out_of_scope)
        end)
      end)
    end

    test "steward repair allows an unregistered source_workspace_id but refuses an unregistered target_workspace_id",
         %{n: n} do
      {:ok, target_ws} =
        Workspace.create(%{
          tenant_id: "default",
          slug: "repair-target-#{n}",
          name: "Repair Target #{n}"
        })

      unreg_source = "default:orphan-source-#{n}"
      unreg_target = "default:orphan-target-#{n}"

      with_registration_guard(true, fn ->
        # Unregistered target is refused by the guard.
        bad_target =
          request(:post, "/api/data-steward/workspaces/repair", %{
            "source_workspace_id" => unreg_source,
            "target_workspace_id" => unreg_target
          })

        assert bad_target.status == 404

        assert %{"error" => "workspace_not_registered", "workspace_id" => ^unreg_target} =
                 json_body(bad_target)

        # Unregistered source into registered target passes the guard (no 404 workspace_not_registered).
        good_target =
          request(:post, "/api/data-steward/workspaces/repair", %{
            "source_workspace_id" => unreg_source,
            "target_workspace_id" => target_ws.id
          })

        refute good_target.status == 404
      end)
    end

    test "respects another tenant's registered workspace cleanly", %{n: n} do
      tenant_id = "tenant-reg-#{n}"
      {:ok, _} = Tenant.create(%{id: tenant_id, name: "Tenant #{n}"})

      {:ok, tenant_ws} =
        Workspace.create(%{
          tenant_id: tenant_id,
          organization_id: Organization.default_for(tenant_id),
          slug: "team-#{n}",
          name: "Team #{n}"
        })

      with_registration_guard(true, fn ->
        with_auth_required(fn ->
          {:ok, %{key: token}} =
            ApiKey.mint(%{
              tenant_id: tenant_id,
              name: "tenant-writer-#{n}",
              scopes: ["read", "write"],
              workspace_scope: ["*"]
            })

          # Unregistered workspace in that tenant is refused.
          unreg = "#{tenant_id}:unreg-#{n}"

          refused =
            request(
              :post,
              "/api/ingest",
              %{"text" => "Should fail.", "workspace" => unreg, "write_files" => false},
              [{"authorization", "Bearer " <> token}]
            )

          assert refused.status == 404

          assert %{"error" => "workspace_not_registered", "workspace_id" => ^unreg} =
                   json_body(refused)

          # Registered workspace in that tenant succeeds.
          allowed =
            request(
              :post,
              "/api/ingest",
              %{"text" => "Should succeed.", "workspace" => tenant_ws.id, "write_files" => false},
              [{"authorization", "Bearer " <> token}]
            )

          assert allowed.status == 200, allowed.resp_body
        end)
      end)
    end
  end
end
