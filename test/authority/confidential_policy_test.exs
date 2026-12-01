defmodule OptimalEngine.Authority.ConfidentialPolicyTest do
  @moduledoc """
  OE-025: Confidential-class workspace member write/sync policy, distinct
  `share` enforcement (not collapsed into `write`), restricted refusal, and
  visible authority enforcement mode on `/api/health` and `/api/status`.
  """

  use ExUnit.Case, async: false
  import Plug.Test
  import Plug.Conn

  alias OptimalEngine.API.{AuthorityPlug, Router}
  alias OptimalEngine.Auth.ApiKey
  alias OptimalEngine.Authority
  alias OptimalEngine.{Organization, Store, Workspace}
  alias OptimalEngine.Identity.Principal
  alias OptimalEngine.Tenancy.Tenant

  @router_opts Router.init([])

  setup do
    n = System.unique_integer([:positive])
    tenant = "oe025-#{n}"
    {:ok, _} = Tenant.create(%{id: tenant, name: "OE025 #{n}"})
    org = Organization.default_for(tenant)

    {:ok, agency} =
      Workspace.create(%{
        tenant_id: tenant,
        organization_id: org,
        slug: "agency-miosa",
        name: "Agency MIOSA",
        metadata: %{"data_class" => "confidential"}
      })

    {:ok, other} =
      Workspace.create(%{
        tenant_id: tenant,
        organization_id: org,
        slug: "clinic-iq",
        name: "ClinicIQ",
        metadata: %{"data_class" => "confidential"}
      })

    {:ok, restricted} =
      Workspace.create(%{
        tenant_id: tenant,
        organization_id: org,
        slug: "roberto-mind",
        name: "Roberto Mind",
        metadata: %{"data_class" => "restricted"}
      })

    {:ok, internal} =
      Workspace.create(%{
        tenant_id: tenant,
        organization_id: org,
        slug: "team-open",
        name: "Team Open",
        metadata: %{"data_class" => "internal"}
      })

    owner_id = "user:roberto-#{n}"
    approver_id = "user:approver-#{n}"
    monica_id = "user:monica-#{n}"
    agent_id = "agent:helper-#{n}"

    for {id, kind} <- [
          {owner_id, :user},
          {approver_id, :user},
          {monica_id, :user},
          {agent_id, :agent}
        ] do
      {:ok, _} = Principal.upsert(%{id: id, tenant_id: tenant, kind: kind, display_name: id})
    end

    {:ok, _policy} =
      Authority.publish_policy(tenant, "tenant", tenant, Authority.default_pack(), owner_id)

    :ok = Authority.set_mode(tenant, "enforce", owner_id)

    owner = mint(tenant, "owner", owner_id, ["*"], ["*"])
    approver = mint(tenant, "approver", approver_id, ["*"], ["*"])

    member =
      mint(tenant, "monica", monica_id, ["read", "write", "sync"], [agency.id])

    member_with_topology =
      mint(tenant, "monica-topo", monica_id, ["read", "write", "topology:write"], [
        agency.id,
        internal.id,
        restricted.id
      ])

    scoped_key =
      mint(tenant, "scoped-ws-key", nil, ["read", "write", "sync"], [agency.id])

    readonly_key =
      mint(tenant, "readonly-ws-key", nil, ["read"], [agency.id])

    agent =
      mint(tenant, "agent", agent_id, ["read", "write"], [agency.id, restricted.id])

    %{
      tenant: tenant,
      agency: agency.id,
      other: other.id,
      restricted: restricted.id,
      internal: internal.id,
      owner_id: owner_id,
      monica_id: monica_id,
      owner: owner,
      approver: approver,
      member: member,
      member_with_topology: member_with_topology,
      scoped_key: scoped_key,
      readonly_key: readonly_key,
      agent: agent
    }
  end

  defp mint(tenant, name, principal_id, scopes, workspace_scope) do
    attrs =
      %{
        tenant_id: tenant,
        name: name,
        scopes: scopes,
        workspace_scope: workspace_scope
      }
      |> then(fn map ->
        if principal_id, do: Map.put(map, :principal_id, principal_id), else: map
      end)

    {:ok, %{key: token}} = ApiKey.mint(attrs)
    token
  end

  defp with_auth(fun) do
    previous = Application.get_env(:optimal_engine, :auth, [])
    Application.put_env(:optimal_engine, :auth, Keyword.put(previous, :auth_required, true))

    try do
      fun.()
    after
      Application.put_env(:optimal_engine, :auth, previous)
    end
  end

  defp call(method, path, token, body \\ nil, extra_headers \\ []) do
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
        do: put_req_header(conn, "authorization", "Bearer #{token}"),
        else: conn

    extra_headers
    |> Enum.reduce(conn, fn {k, v}, acc -> put_req_header(acc, k, v) end)
    |> Router.call(@router_opts)
  end

  defp decode(conn), do: Jason.decode!(conn.resp_body)

  describe "confidential workspace member access under enforce mode" do
    test "authenticated member can read, search, write, and sync confidential data in own workspace",
         ctx do
      with_auth(fn ->
        ingest =
          call(:post, "/api/ingest", ctx.member, %{
            "workspace" => ctx.agency,
            "title" => "Client Kickoff Notes",
            "text" => "Monica recorded the client kickoff action items for Agency MIOSA.",
            "write_files" => false
          })

        assert ingest.status == 200, ingest.resp_body
        signal_id = decode(ingest)["signal_id"]
        assert is_binary(signal_id)

        read = call(:get, "/api/signals/#{signal_id}?workspace=#{ctx.agency}", ctx.member)
        assert read.status == 200, read.resp_body

        search = call(:get, "/api/search?q=kickoff&workspace=#{ctx.agency}", ctx.member)
        assert search.status == 200, search.resp_body

        ledger = call(:get, "/api/sync/ledger?workspace=#{ctx.agency}", ctx.member)
        assert ledger.status == 200, ledger.resp_body

        changes = call(:get, "/api/sync/changes?workspace=#{ctx.agency}&limit=1", ctx.member)
        assert changes.status in [200, 409], changes.resp_body
      end)
    end

    test "scoped workspace key without principal_id can read, write, and sync confidential data in own workspace",
         ctx do
      with_auth(fn ->
        ingest =
          call(:post, "/api/ingest", ctx.scoped_key, %{
            "workspace" => ctx.agency,
            "title" => "Scoped Key Capture",
            "text" => "Client deliverables updated via scoped workspace key.",
            "write_files" => false
          })

        assert ingest.status == 200, ingest.resp_body
        signal_id = decode(ingest)["signal_id"]

        assert call(:get, "/api/signals/#{signal_id}?workspace=#{ctx.agency}", ctx.scoped_key).status ==
                 200

        assert call(:get, "/api/search?q=deliverables&workspace=#{ctx.agency}", ctx.scoped_key).status ==
                 200

        assert call(:get, "/api/sync/ledger?workspace=#{ctx.agency}", ctx.scoped_key).status == 200

        changes = call(:get, "/api/sync/changes?workspace=#{ctx.agency}&limit=1", ctx.scoped_key)
        assert changes.status in [200, 409], changes.resp_body
      end)
    end

    test "read-only scoped workspace key is still refused on confidential writes", ctx do
      with_auth(fn ->
        conn =
          call(:post, "/api/ingest", ctx.readonly_key, %{
            "workspace" => ctx.agency,
            "text" => "Unauthorized write attempt",
            "write_files" => false
          })

        assert conn.status == 403
        assert %{"error" => "permission_scope_denied"} = decode(conn)
      end)
    end

    test "cross-workspace writes and reads remain strictly refused", ctx do
      with_auth(fn ->
        write =
          call(:post, "/api/ingest", ctx.member, %{
            "workspace" => ctx.other,
            "text" => "Cross workspace write attempt",
            "write_files" => false
          })

        assert write.status == 403
        assert %{"error" => "workspace_scope_denied"} = decode(write)

        read = call(:get, "/api/search?q=test&workspace=#{ctx.other}", ctx.member)
        assert read.status == 403
        assert %{"error" => "workspace_scope_denied"} = decode(read)
      end)
    end
  end

  describe "share action checked distinctly from write" do
    test "AuthorityPlug describes PUT /api/workspaces/:id/share as action share, not write",
         ctx do
      conn =
        conn(:put, "/api/workspaces/#{ctx.agency}/share")
        |> assign(:workspace_id, ctx.agency)
        |> assign(:current_principal_id, "user:monica")

      described = AuthorityPlug.describe(conn, ctx.tenant)
      assert described.action == "share"
      assert described.data_class == "confidential"
    end

    test "plain workspace member without topology:write cannot share", ctx do
      with_auth(fn ->
        conn =
          call(:put, "/api/workspaces/#{ctx.agency}/share", ctx.member, %{"share_up" => "none"})

        assert conn.status == 403
        assert %{"error" => "permission_scope_denied"} = decode(conn)
      end)
    end

    test "confidential share requires explicit approval even with write/topology:write grants",
         ctx do
      with_auth(fn ->
        conn =
          call(:put, "/api/workspaces/#{ctx.agency}/share", ctx.member_with_topology, %{
            "share_up" => "none"
          })

        assert conn.status == 403

        assert %{
                 "error" => "approval_required",
                 "rule" => "sensitive-moves-need-approval"
               } = decode(conn)

        # Filing and approving a share request grants one-use admission.
        resource = "optimal://#{ctx.agency}/workspaces/#{ctx.agency}/share"

        req =
          call(:post, "/api/authority/requests", ctx.member_with_topology, %{
            "action" => "share",
            "resource" => resource,
            "workspace_id" => ctx.agency,
            "data_class" => "confidential",
            "justification" => "update workspace share setting"
          })
          |> decode()

        assert req["status"] == "pending"

        approved =
          call(
            :post,
            "/api/authority/requests/#{req["request"]["id"]}/approve",
            ctx.approver
          )
          |> decode()

        grant_token = approved["grant"]["token"]

        admitted =
          call(
            :put,
            "/api/workspaces/#{ctx.agency}/share",
            ctx.member_with_topology,
            %{"share_up" => "none"},
            [{"x-optimal-grant", grant_token}]
          )

        assert admitted.status == 200, admitted.resp_body
      end)
    end

    test "restricted workspace share is strictly denied even for owner", ctx do
      with_auth(fn ->
        conn =
          call(:put, "/api/workspaces/#{ctx.restricted}/share", ctx.owner, %{
            "share_up" => "none"
          })

        assert conn.status == 403
        assert %{"error" => "authority_denied", "rule" => "restricted-never-leaves"} = decode(conn)
      end)
    end
  end

  describe "agents and restricted data remain strictly refused under enforce mode" do
    test "agent cannot read or write confidential workspace without explicit grant", ctx do
      with_auth(fn ->
        read = call(:get, "/api/search?q=test&workspace=#{ctx.agency}", ctx.agent)
        assert read.status == 403
        assert %{"error" => "authority_denied"} = decode(read)

        write =
          call(:post, "/api/ingest", ctx.agent, %{
            "workspace" => ctx.agency,
            "text" => "Agent write to confidential workspace",
            "write_files" => false
          })

        assert write.status == 403
        assert %{"error" => "authority_denied"} = decode(write)
      end)
    end

    test "restricted workspace refuses member writes and agent reads", ctx do
      with_auth(fn ->
        member_write =
          call(:post, "/api/ingest", ctx.member_with_topology, %{
            "workspace" => ctx.restricted,
            "text" => "Write to restricted workspace",
            "write_files" => false
          })

        assert member_write.status == 403
        assert %{"error" => "authority_denied"} = decode(member_write)

        agent_read = call(:get, "/api/search?q=test&workspace=#{ctx.restricted}", ctx.agent)
        assert agent_read.status == 403

        assert %{"error" => "authority_denied", "rule" => "no-restricted-for-agents"} =
                 decode(agent_read)
      end)
    end

    test "per-signal restricted data_class or security_labels on a confidential workspace is refused",
         ctx do
      with_auth(fn ->
        by_class =
          call(:post, "/api/ingest", ctx.member, %{
            "workspace" => ctx.agency,
            "text" => "Private legal exposure",
            "data_class" => "restricted",
            "write_files" => false
          })

        assert by_class.status == 403
        assert %{"error" => "authority_denied"} = decode(by_class)

        by_label =
          call(:post, "/api/ingest", ctx.member, %{
            "workspace" => ctx.agency,
            "text" => "Private credential note",
            "security_labels" => ["restricted"],
            "write_files" => false
          })

        assert by_label.status == 403
        assert %{"error" => "authority_denied"} = decode(by_label)

        # Attempting to downgrade a restricted workspace via body data_class still fails closed.
        downgrade =
          call(:post, "/api/ingest", ctx.member_with_topology, %{
            "workspace" => ctx.restricted,
            "text" => "Downgrade attempt",
            "data_class" => "public",
            "write_files" => false
          })

        assert downgrade.status == 403
        assert %{"error" => "authority_denied"} = decode(downgrade)
      end)
    end
  end

  describe "authority mode visibility on health and status endpoints" do
    test "/api/health, /api/status, /v1/status, and /api/authority/settings expose authority_mode",
         ctx do
      with_auth(fn ->
        for mode <- ~w(off observe enforce) do
          :ok = Authority.set_mode(ctx.tenant, mode, "user:roberto")

          health = call(:get, "/api/health", ctx.member)
          assert health.status == 200
          assert decode(health)["authority_mode"] == mode

          full_health = call(:get, "/api/health?full=true&workspace=#{ctx.agency}", ctx.member)
          assert full_health.status == 200
          assert decode(full_health)["authority_mode"] == mode

          status = call(:get, "/api/status", ctx.member)
          assert status.status == 200
          assert decode(status)["authority_mode"] == mode

          v1_status = call(:get, "/v1/status", ctx.member)
          assert v1_status.status == 200
          assert decode(v1_status)["authority_mode"] == mode

          settings = call(:get, "/api/authority/settings", ctx.member)
          assert settings.status == 200
          assert decode(settings)["mode"] == mode
        end
      end)
    end

    test "/api/health stays reachable in enforce mode even under an empty deny-all policy pack",
         ctx do
      empty_pack = %{"name" => "empty-deny-all", "rules" => []}

      {:ok, _} =
        Store.raw_query(
          "UPDATE authority_policies SET status = 'superseded' WHERE tenant_id = ?1",
          [ctx.tenant]
        )

      {:ok, _} =
        Authority.publish_policy(ctx.tenant, "tenant", ctx.tenant, empty_pack, "user:roberto")

      :ok = Authority.set_mode(ctx.tenant, "enforce", "user:roberto")

      with_auth(fn ->
        health = call(:get, "/api/health", ctx.member)
        assert health.status == 200
        assert decode(health)["authority_mode"] == "enforce"
      end)
    end
  end
end
