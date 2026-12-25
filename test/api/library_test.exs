defmodule OptimalEngine.API.LibraryTest do
  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test
  alias OptimalEngine.API.Router
  alias OptimalEngine.Auth.ApiKey
  alias OptimalEngine.Workspace

  defp key(workspace, scopes \\ ["*"], opts \\ []) do
    {:ok, %{key: token}} =
      ApiKey.mint(%{
        name: "Library test",
        principal_id: opts[:principal],
        tenant_id: workspace.tenant_id,
        workspace_scope: [workspace.id],
        scopes: scopes,
        metadata: %{"allowed_security_labels" => Keyword.get(opts, :labels, ["*"])}
      })

    token
  end

  defp call(ctx, method, path, data \\ %{}, status \\ 200) do
    workspace = %{"workspace" => ctx.ws.id}

    defaults =
      if path == "projects", do: workspace, else: Map.put(workspace, "project", "operations")

    fields = Map.merge(defaults, data)
    url = "/api/library/" <> path

    conn =
      if method == :get do
        conn(:get, url <> "?" <> URI.encode_query(fields))
      else
        conn(method, url, Jason.encode!(fields))
        |> put_req_header("content-type", "application/json")
      end

    conn =
      if ctx.token, do: put_req_header(conn, "authorization", "Bearer " <> ctx.token), else: conn

    response = Router.call(conn, Router.init([]))

    assert response.status == status,
           "#{method} #{path} expected #{status}, got #{response.status}: #{response.resp_body}"

    Jason.decode!(response.resp_body)
  end

  defp grant(ws, principal, project) do
    assert :ok =
             OptimalEngine.Identity.ACL.grant(%{
               tenant_id: ws.tenant_id,
               resource_uri: "optimal://#{ws.id}/library/#{project}",
               principal_id: principal,
               permission: :write
             })
  end

  setup tags do
    slug = "library-#{System.unique_integer([:positive])}"
    {:ok, ws} = Workspace.create(%{name: "Operations", slug: slug})
    principal = "user:" <> slug

    {:ok, _} =
      OptimalEngine.Identity.Principal.upsert(%{
        id: principal,
        kind: :user,
        display_name: "Test owner"
      })

    unless tags[:ungranted], do: grant(ws, principal, "operations")
    %{ws: ws, token: key(ws, ["*"], principal: principal), principal: principal}
  end

  test "project discovery enforces explicit grants, including group denials, before first use",
       ctx do
    alias OptimalEngine.Identity.{Group, ACL, Principal}
    group = "group:" <> ctx.ws.slug
    other = "other:" <> ctx.ws.slug
    {:ok, _} = Group.upsert(%{id: group, name: group})
    :ok = Group.add_member(ctx.principal, group)
    {:ok, _} = Principal.upsert(%{id: other, kind: :user, display_name: "Another reader"})
    grant(ctx.ws, other, "other-only")
    grant(ctx.ws, ctx.principal, "not/a-project")
    prefix = "optimal://#{ctx.ws.id}/library/"
    :ok = ACL.grant(%{resource_uri: prefix <> "team-tools", group_id: group, permission: :read})
    :ok = ACL.deny(%{resource_uri: prefix <> "operations", group_id: group})
    :ok = ACL.grant(%{resource_uri: prefix <> "blocked", group_id: group, permission: :admin})
    :ok = ACL.deny(%{resource_uri: prefix <> "blocked", principal_id: ctx.principal})
    assert call(ctx, :get, "projects") == %{"projects" => ["team-tools"], "next" => nil}
    assert call(ctx, :get, "projects", %{"visibility" => "team"})["projects"] == ["team-tools"]
    assert call(%{ctx | token: key(ctx.ws)}, :get, "projects")["projects"] == []
    call(ctx, :get, "projects", %{"project" => "operations"}, 422)
    call(ctx, :get, "projects", %{"after" => "../"}, 422)
    call(ctx, :get, "projects", %{"classification" => "public"}, 422)
    call(%{ctx | token: nil}, :get, "projects", %{}, 401)

    call(
      %{ctx | token: key(ctx.ws, ["read"], principal: ctx.principal, labels: ["public"])},
      :get,
      "projects",
      %{},
      403
    )

    assert {:ok, [[0]]} =
             OptimalEngine.Store.raw_query(
               "SELECT count(*) FROM library_spaces WHERE workspace_id=?1",
               [ctx.ws.id]
             )
  end

  @tag :ungranted
  test "project discovery pages by readable slug without skipping a grant", ctx do
    slugs = Enum.map(101..153, &"project-#{&1}")
    for slug <- slugs, do: grant(ctx.ws, ctx.principal, slug)
    grant(ctx.ws, ctx.principal, "project-123/stale")
    assert %{"projects" => first, "next" => "project-150"} = call(ctx, :get, "projects")

    assert %{"projects" => last, "next" => nil} =
             call(ctx, :get, "projects", %{"after" => "project-150"})

    assert first ++ last == slugs
  end

  defp master(extra \\ %{}) do
    Map.merge(
      %{
        "title" => "Operating guide",
        "type" => "playbook",
        "origin" => "file",
        "source" => "notes/guide.md",
        "content" => "# Start\nCheck inventory.\n# Finish\nCall dispatch.",
        "request_id" => "capture-1"
      },
      extra
    )
  end

  test "a private master is immutable, deduplicated and addressable by revision and section", ctx do
    doc = call(ctx, :post, "capture", master())
    assert doc["visibility"] == "private"
    assert doc["master_id"] == doc["revision_id"]
    assert doc["workspace_id"] == ctx.ws.id
    assert doc["organization_id"] == ctx.ws.organization_id
    assert call(ctx, :post, "capture", master()) == doc

    assert call(ctx, :post, "capture", master(%{"request_id" => "retry"}))["revision_id"] ==
             doc["revision_id"]

    call(ctx, :post, "capture", master(%{"content" => "edited"}), 409)
    assert %{"documents" => [single]} = call(ctx, :get, "documents")
    assert single["id"] == doc["id"]

    assert %{"section" => %{"text" => "# Finish\nCall dispatch."}} =
             call(ctx, :get, "revisions/" <> doc["revision_id"], %{"section" => "2"})

    call(%{ctx | token: key(ctx.ws)}, :get, "documents", %{}, 403)
    colleague = "user:colleague-#{ctx.ws.slug}"

    {:ok, _} =
      OptimalEngine.Identity.Principal.upsert(%{
        id: colleague,
        kind: :user,
        display_name: "Colleague"
      })

    grant(ctx.ws, colleague, "operations")
    peer = %{ctx | token: key(ctx.ws, ["read"], principal: colleague)}
    assert %{"documents" => []} = call(peer, :get, "documents")
    call(peer, :get, "revisions/" <> doc["revision_id"], %{}, 404)
  end

  defp proposal(doc, source, fields \\ %{}) do
    Map.merge(
      %{
        "request_id" => "proposal-1",
        "parent_id" => doc["revision_id"],
        "expected_reference" => doc["revision_id"],
        "branch" => "Revised routing",
        "reason" => "Dispatch moved",
        "trigger" => "source_updated",
        "evidence" => [%{"revision_id" => source["revision_id"], "section" => 1}],
        "content" => "# Start\nCheck inventory.\n# Finish\nContact routing."
      },
      fields
    )
  end

  defp capture_pair(ctx) do
    doc = call(ctx, :post, "capture", master())

    source =
      call(
        ctx,
        :post,
        "capture",
        master(%{
          "type" => "note",
          "origin" => "voice",
          "source" => "voice/1",
          "content" => "Dispatch moved to routing.",
          "request_id" => "input"
        })
      )

    {doc, source}
  end

  defp approve(ctx, proposal, request \\ "review-1") do
    call(ctx, :post, "review", %{
      "request_id" => request,
      "proposal_id" => proposal["proposal_id"],
      "digest" => proposal["digest"],
      "decision" => "approve"
    })
  end

  test "unindexable text never consumes a request, queue entry or revision", ctx do
    content = String.duplicate("# Heading\n", 1_025)
    rejected = master(%{"content" => content})
    assert %{"error" => "too_many_sections"} = call(ctx, :post, "capture", rejected, 422)
    assert %{"sequence" => 0, "documents" => 0} = call(ctx, :get, "status")

    {doc, source} = capture_pair(ctx)
    invalid = proposal(doc, source, %{"content" => content})
    assert %{"error" => "too_many_sections"} = call(ctx, :post, "proposals", invalid, 422)
    assert %{"proposals" => 0, "sequence" => 2, "revisions" => 2} = call(ctx, :get, "status")

    valid = proposal(doc, source, %{"content" => String.duplicate("# Heading\n", 1_024)})
    pending = call(ctx, :post, "proposals", valid)
    assert %{"status" => "pending"} = pending
    assert pending == call(ctx, :post, "proposals", valid)
  end

  test "Change Agent reviews a pinned source, keeps a fixed master, rejects stale branches and restores by compensation",
       ctx do
    {doc, source} = capture_pair(ctx)
    p = proposal(doc, source)
    pending = call(ctx, :post, "proposals", p)

    other =
      call(ctx, :post, "proposals", %{p | "request_id" => "proposal-2", "content" => "Second draft"})

    preview = call(ctx, :get, "proposals/" <> pending["proposal_id"])
    assert preview["evidence"] |> hd() |> Map.fetch!("text") == "Dispatch moved to routing."
    assert preview["diff"] != []
    assert preview["run"]["agent"] == "Change Agent"
    assert preview["run"]["delegated_by"] == ctx.principal

    call(
      ctx,
      :post,
      "review",
      %{
        "proposal_id" => pending["proposal_id"],
        "request_id" => "wrong",
        "digest" => "wrong",
        "decision" => "approve"
      },
      409
    )

    new = approve(ctx, pending)
    assert new == approve(ctx, pending)

    call(
      ctx,
      :post,
      "review",
      %{
        "proposal_id" => other["proposal_id"],
        "request_id" => "stale",
        "digest" => other["digest"],
        "decision" => "approve"
      },
      409
    )

    history = call(ctx, :get, "history/" <> doc["id"])
    assert history["reference_id"] == doc["master_id"]
    assert length(history["revisions"]) == 2

    assert Enum.any?(
             history["events"],
             &(&1["operation"] == "review" and &1["details"]["result"] == "approved")
           )

    promoted =
      call(ctx, :post, "reference", %{
        "request_id" => "promote-1",
        "revision_id" => new["revision_id"],
        "expected_reference" => doc["master_id"],
        "reason" => "Signed off"
      })

    assert promoted["reference_id"] == new["revision_id"]

    assert call(ctx, :get, "history/" <> doc["id"], %{"as_of_sequence" => new["sequence"]})[
             "reference_id"
           ] == doc["master_id"]

    undo =
      call(
        ctx,
        :post,
        "proposals",
        %{
          p
          | "request_id" => "revert",
            "parent_id" => new["revision_id"],
            "expected_reference" => new["revision_id"]
        }
        |> Map.delete("content")
        |> Map.put("restore_id", doc["master_id"])
      )

    restored = approve(ctx, undo, "undo-approve")
    assert restored["revision_id"] != doc["master_id"]

    assert call(ctx, :get, "revisions/" <> restored["revision_id"])["content"] ==
             master()["content"]

    assert call(ctx, :get, "revisions/" <> new["revision_id"])["content"] == p["content"]
  end

  test "two reviewers racing on one suggestion can commit once and only once", ctx do
    {doc, source} = capture_pair(ctx)
    prop = call(ctx, :post, "proposals", proposal(doc, source))

    fields = %{
      "proposal_id" => prop["proposal_id"],
      "digest" => prop["digest"],
      "decision" => "approve"
    }

    denied = %{ctx | token: key(ctx.ws, ["read", "write"], principal: ctx.principal)}
    call(denied, :post, "review", Map.put(fields, "request_id", "forbidden"), 403)

    results =
      1..4
      |> Task.async_stream(
        fn n ->
          conn(
            :post,
            "/api/library/review",
            Jason.encode!(
              Map.merge(fields, %{
                "workspace" => ctx.ws.id,
                "project" => "operations",
                "request_id" => "race-#{n}"
              })
            )
          )
          |> put_req_header("authorization", "Bearer " <> ctx.token)
          |> put_req_header("content-type", "application/json")
          |> Router.call(Router.init([]))
          |> Map.fetch!(:status)
        end,
        timeout: 30_000
      )
      |> Enum.sort()

    assert results == [{:ok, 200}, {:ok, 409}, {:ok, 409}, {:ok, 409}]
    assert length(call(ctx, :get, "history/" <> doc["id"])["revisions"]) == 2
  end

  test "the controlled vocabulary pins aliases, enforces relationship types and retains corrections",
       ctx do
    {doc, source} = capture_pair(ctx)

    process = %{
      "key" => "dispatch",
      "label" => "Dispatch",
      "aliases" => ["Routing desk"],
      "type" => "process",
      "definition" => "Route outgoing requests.",
      "request_id" => "dispatch-term",
      "expected_version" => 0
    }

    term = call(ctx, :post, "terms", process)
    assert term["version"] == 1

    call(
      ctx,
      :post,
      "terms",
      Map.merge(process, %{"key" => "second", "request_id" => "dupe", "label" => " ROUTING   DESK "}),
      409
    )

    call(
      ctx,
      :post,
      "terms",
      Map.merge(process, %{
        "request_id" => "update",
        "expected_version" => 1,
        "label" => "Order dispatch",
        "aliases" => ["Dispatch", "Routing desk"]
      })
    )

    assert call(ctx, :get, "terms", %{"label" => "ROUTING  DESK"})["version"] == 2
    assert call(ctx, :get, "terms", %{"key" => "dispatch", "version" => 1})["label"] == "Dispatch"

    team =
      call(
        ctx,
        :post,
        "terms",
        Map.merge(process, %{
          "request_id" => "owner",
          "key" => "fulfillment",
          "type" => "team",
          "label" => "Fulfillment",
          "aliases" => []
        })
      )

    fact = %{
      "subject" => team["id"],
      "predicate" => "owns",
      "object" => term["id"],
      "request_id" => "owned",
      "evidence" => %{"revision_id" => source["revision_id"], "section" => 1}
    }

    call(ctx, :post, "facts", %{fact | "subject" => term["id"], "object" => team["id"]}, 422)
    owned = call(ctx, :post, "facts", fact)
    graph = call(ctx, :get, "graph", %{"id" => team["id"]})
    assert Enum.any?(graph["edges"], &(&1["predicate"] == "owns" and &1["object"] == term["id"]))
    assert Enum.any?(graph["nodes"], &(&1["label"] == "Dispatch" and &1["version"] == 1))

    call(ctx, :post, "retract", %{
      "id" => owned["id"],
      "reason" => "Corrected by coordinator",
      "request_id" => "retract"
    })

    refute Enum.any?(
             call(ctx, :get, "graph", %{"id" => team["id"]})["edges"],
             &(&1["predicate"] == "owns")
           )

    assert Enum.any?(
             call(ctx, :get, "graph", %{"id" => team["id"], "as_of_sequence" => owned["sequence"]})[
               "edges"
             ],
             &(&1["predicate"] == "owns")
           )

    assert Enum.any?(
             call(ctx, :get, "graph", %{"id" => doc["id"]})["edges"],
             &(&1["predicate"] == "master")
           )
  end

  test "a question finds the exact original section with an alias and respects project and revision scope",
       ctx do
    {doc, source} = capture_pair(ctx)

    call(ctx, :post, "terms", %{
      "key" => "dispatch",
      "label" => "Dispatch",
      "aliases" => ["Freight coordinator"],
      "type" => "process",
      "definition" => "Route outgoing requests.",
      "request_id" => "dispatch-term",
      "expected_version" => 0
    })

    question = %{"q" => "Who is the freight coordinator?"}
    result = call(ctx, :get, "search", question)
    assert hit = Enum.find(result["hits"], &(&1["document_id"] == doc["id"]))
    assert hit["section"] == 2
    assert hit["revision_id"] == doc["revision_id"]
    assert hit["quote"] == "# Finish\nCall dispatch."
    assert hit["url"] =~ "/api/library/revisions/"
    refute hit["url"] =~ "token"
    grant(ctx.ws, ctx.principal, "unrelated")
    assert call(ctx, :get, "search", Map.put(question, "project", "unrelated"))["hits"] == []
    draft = call(ctx, :post, "proposals", proposal(doc, source)) |> then(&approve(ctx, &1))

    assert call(ctx, :get, "search", %{"q" => "routing"})["hits"]
           |> Enum.all?(&(&1["revision_id"] != draft["revision_id"]))

    call(ctx, :post, "reference", %{
      "request_id" => "promote-1",
      "revision_id" => draft["revision_id"],
      "expected_reference" => doc["master_id"],
      "reason" => "Signed off"
    })

    refute Enum.any?(call(ctx, :get, "search", question)["hits"], &(&1["document_id"] == doc["id"]))

    assert Enum.any?(
             call(ctx, :get, "search", Map.put(question, "history", "true"))["hits"],
             &(&1["document_id"] == doc["id"])
           )

    assert call(ctx, :get, "revisions/" <> hit["revision_id"], %{"section" => 2})["section"][
             "digest"
           ] == hit["section_digest"]

    assert call(ctx, :get, "status")["pending"] == 0
  end

  test "manual publication restricts destination, byte selection and release authority", ctx do
    {doc, source} = capture_pair(ctx)
    rev = approve(ctx, call(ctx, :post, "proposals", proposal(doc, source)))

    attachment =
      call(
        ctx,
        :post,
        "capture",
        master(%{
          "title" => "Attachment",
          "source" => "forms/approval.md",
          "type" => "reference",
          "content" => "Public appendix",
          "request_id" => "attachment"
        })
      )

    grant(ctx.ws, ctx.principal, "recipient")
    grant(ctx.ws, ctx.principal, "other")
    recipient = %{"project" => "recipient", "visibility" => "team"}
    destination = call(ctx, :post, "identity", recipient)

    input = %{
      "destination" => destination,
      "revision_id" => rev["revision_id"],
      "attachments" => [attachment["revision_id"]]
    }

    draft = call(ctx, :post, "release-plan", input)
    call(ctx, :post, "release-plan", %{input | "revision_id" => source["revision_id"]}, 422)
    call(ctx, :post, "release-plan", %{input | "attachments" => [source["revision_id"]]}, 422)
    assert draft["selection"]["document"]["content"] == proposal(doc, source)["content"]

    request =
      Map.merge(input, %{
        "request_id" => "manual-send",
        "approved_digest" => draft["digest"],
        "reason" => "Issued to operations"
      })

    call(ctx, :post, "release", %{request | "approved_digest" => "outdated"}, 409)

    call(
      %{ctx | token: key(ctx.ws, ["read", "write"], principal: ctx.principal)},
      :post,
      "release",
      request,
      403
    )

    sent = call(ctx, :post, "release", request)
    assert sent == call(ctx, :post, "release", request)
    envelope = call(ctx, :get, "releases/" <> sent["release_id"])

    {:ok, parsed} =
      OptimalEngine.Authority.JWS.parse(envelope["token"], "optimal-library-release+jws")

    for private <- [
          doc["id"],
          source["revision_id"],
          doc["revision_id"],
          "notes/guide.md",
          "Dispatch moved to routing.",
          ctx.principal,
          "Revised routing"
        ] do
      refute Jason.encode!(parsed.claims) =~ private
    end

    assert call(ctx, :get, "documents", recipient)["documents"] == []

    transfer =
      Map.merge(recipient, %{
        "request_id" => "receive",
        "envelope" => envelope,
        "trusted_issuer" => sent["issuer"],
        "approved_digest" => sent["digest"]
      })

    call(ctx, :post, "receive", %{transfer | "project" => "other"}, 403)
    call(ctx, :post, "receive", %{transfer | "trusted_issuer" => "other"}, 403)

    call(
      ctx,
      :post,
      "receive",
      %{transfer | "envelope" => %{envelope | "token" => envelope["token"] <> "x"}},
      403
    )

    copy = call(ctx, :post, "receive", transfer)
    assert copy == call(ctx, :post, "receive", transfer)
    [attached] = copy["attachments"]

    assert %{"events" => [%{"operation" => "receive"}]} =
             call(ctx, :get, "history/" <> attached["id"], recipient)

    assert copy["revision_id"] != rev["revision_id"]
    assert length(call(ctx, :get, "documents", recipient)["documents"]) == 2
    assert call(ctx, :get, "search", Map.put(recipient, "q", "appendix"))["hits"] != []
    call(ctx, :get, "revisions/" <> doc["revision_id"], recipient, 404)

    variation =
      call(
        ctx,
        :post,
        "proposals",
        Map.merge(recipient, proposal(copy, copy, %{"content" => "Team edit"}))
      )

    team =
      call(
        ctx,
        :post,
        "review",
        Map.merge(recipient, %{
          "request_id" => "team-review",
          "proposal_id" => variation["proposal_id"],
          "digest" => variation["digest"],
          "decision" => "approve"
        })
      )

    assert call(ctx, :get, "revisions/" <> team["revision_id"], recipient)["content"] == "Team edit"
    assert call(ctx, :get, "revisions/" <> doc["revision_id"])["content"] == master()["content"]
  end

  test "tenant, workspace, actor, project, grants and inherited labels are separate checks", ctx do
    {doc, src} = capture_pair(ctx)
    slug = ctx.ws.slug
    other = "foreign-#{System.unique_integer([:positive])}"
    {:ok, _} = OptimalEngine.Tenancy.Tenant.create(%{id: other, name: "Operations"})

    {:ok, org} =
      OptimalEngine.Organization.create(%{
        tenant_id: other,
        name: "Another business",
        slug: "another"
      })

    {:ok, workspace} =
      Workspace.create(%{slug: slug, name: "Operations", tenant_id: other, organization_id: org.id})

    remote_user = "user:#{other}"

    {:ok, _} =
      OptimalEngine.Identity.Principal.upsert(%{
        id: remote_user,
        kind: :user,
        tenant_id: other,
        display_name: "Remote operator"
      })

    grant(workspace, remote_user, "operations")
    foreign = %{ws: workspace, token: key(workspace, ["*"], principal: remote_user)}
    local = call(foreign, :post, "capture", master(%{"content" => "Private local inventory."}))
    assert local["id"] != doc["id"]
    assert call(foreign, :get, "search", %{"q" => "routing"})["hits"] == []
    assert call(ctx, :get, "search", %{"q" => "Private"})["hits"] == []

    for path <- ["history/" <> doc["id"], "revisions/" <> src["revision_id"], "graph"] do
      call(foreign, :get, path, %{"id" => doc["id"]}, 404)
    end

    call(foreign, :post, "proposals", proposal(local, src), 404)
    call(ctx, :post, "capture", master(%{"tenant_id" => other}), 403)
    call(ctx, :post, "capture", master(%{"actor_id" => "user:other"}), 403)
    call(ctx, :post, "capture", master(%{"project" => "../org"}), 422)
    call(ctx, :post, "capture", master(%{"labels" => ["restricted"]}), 422)
    call(ctx, :get, "documents", %{"organization_id" => org.id}, 403)
    call(%{ctx | token: nil}, :get, "documents", %{}, 401)

    call(
      %{ctx | token: key(ctx.ws, ["*"], principal: ctx.principal, labels: [])},
      :get,
      "documents",
      %{},
      403
    )

    {:ok, sibling} = Workspace.create(%{slug: "sibling-#{slug}", name: "Sibling"})
    call(ctx, :get, "documents", %{"workspace" => sibling.id}, 403)
    grant(sibling, ctx.principal, "operations")
    same_actor = %{ws: sibling, token: key(sibling, ["*"], principal: ctx.principal)}
    call(same_actor, :get, "revisions/" <> doc["revision_id"], %{}, 404)
    agent = "agent:#{slug}"

    {:ok, _} =
      OptimalEngine.Identity.Principal.upsert(%{
        id: agent,
        kind: :agent,
        display_name: "Change Agent"
      })

    grant(ctx.ws, agent, "operations")
    acting = %{ctx | token: key(ctx.ws, ["*"], principal: agent)}
    call(acting, :post, "review", %{"request_id" => "agent-review"}, 403)
    call(acting, :post, "reference", %{"request_id" => "agent-edit"}, 403)
    call(acting, :post, "identity", %{}, 403)

    for table <-
          ~w(library_spaces library_documents library_revisions library_proposals library_releases library_terms library_facts library_labels library_events library_sections) do
      assert table in OptimalEngine.Sync.Capture.local_tables()
    end

    assert :ok =
             OptimalEngine.Identity.ACL.deny(%{
               resource_uri: "optimal://#{ctx.ws.id}/library/operations",
               principal_id: ctx.principal
             })

    call(ctx, :get, "documents", %{}, 403)
  end

  test "source revisions append, are retryable, and cannot be secretly made current", ctx do
    {_doc, source} = capture_pair(ctx)

    data = %{
      "parent_id" => source["revision_id"],
      "content" => "Corrected spoken note",
      "request_id" => "correction",
      "reason" => "Transcription correction",
      "observed_at" => "2026-11-01T12:33:21Z"
    }

    changed = call(ctx, :post, "source-revisions", data)
    assert changed == call(ctx, :post, "source-revisions", data)

    call(
      ctx,
      :post,
      "source-revisions",
      %{data | "request_id" => "stale", "content" => "Second"},
      409
    )

    rev = call(ctx, :get, "revisions/" <> changed["revision_id"])
    assert rev["parent_id"] == source["revision_id"]
    assert rev["effective_at"] == data["observed_at"]
    assert rev["recorded_at"] != rev["effective_at"]
    assert call(ctx, :get, "history/" <> source["id"])["reference_id"] == source["master_id"]
    assert call(ctx, :get, "search", %{"q" => "corrected"})["hits"] == []
    assert [hit] = call(ctx, :get, "search", %{"q" => "corrected", "history" => "true"})["hits"]
    assert hit["revision_id"] == changed["revision_id"]
  end

  test "project deletion is human-only, bounded to one revision of project state and clears the local index",
       ctx do
    {doc, source} = capture_pair(ctx)
    call(ctx, :post, "proposals", proposal(doc, source))
    grant(ctx.ws, ctx.principal, "untouched")
    other = call(ctx, :post, "capture", master(%{"project" => "untouched"}))
    plan = call(ctx, :get, "status")

    erase = %{
      "request_id" => "erase-one",
      "expected_sequence" => plan["sequence"],
      "confirm_project" => "operations"
    }

    call(ctx, :post, "capture", master(%{"source" => "extra", "request_id" => "extra"}))
    call(ctx, :post, "erase", erase, 409)
    latest = call(ctx, :get, "status")
    confirmed = %{erase | "expected_sequence" => latest["sequence"]}
    call(ctx, :post, "erase", %{confirmed | "confirm_project" => "other"}, 422)
    assert %{"erased" => 3} = call(ctx, :post, "erase", confirmed)
    assert %{"erased" => 3} = call(ctx, :post, "erase", confirmed)
    assert call(ctx, :get, "documents")["documents"] == []
    assert call(ctx, :get, "search", %{"q" => "dispatch", "history" => "true"})["hits"] == []
    call(ctx, :get, "history/" <> doc["id"], %{}, 404)

    assert call(ctx, :get, "revisions/" <> other["revision_id"], %{"project" => "untouched"})[
             "content"
           ] == master()["content"]

    assert {:ok, [[0]]} =
             OptimalEngine.Store.raw_query(
               "SELECT count(*) FROM library_sections WHERE revision_id=?1",
               [doc["revision_id"]]
             )
  end

  test "a release cannot lower the workspace classification", ctx do
    doc = call(ctx, :post, "capture", master())
    destination = call(ctx, :post, "identity", %{"visibility" => "team"})
    assert destination["classification"] == "internal"

    request = %{
      "destination" => Map.put(destination, "classification", "public"),
      "revision_id" => doc["revision_id"]
    }

    call(ctx, :post, "release-plan", request, 403)
  end

  test "a verified erase of a principal removes only their private libraries", ctx do
    {doc, _} = capture_pair(ctx)
    {:ok, plan} = OptimalEngine.Compliance.Erasure.preview(ctx.principal)
    assert plan.counts.library_spaces == 1
    {:ok, result} = OptimalEngine.Compliance.Erasure.erase(ctx.principal)
    assert result.deleted.library_spaces == 1

    assert {:ok, [[0]]} =
             OptimalEngine.Store.raw_query("SELECT count(*) FROM library_documents WHERE id=?1", [
               doc["id"]
             ])

    assert {:ok, [[0]]} =
             OptimalEngine.Store.raw_query(
               "SELECT count(*) FROM library_sections WHERE revision_id=?1",
               [doc["master_id"]]
             )
  end

  test "the review queue stays scoped and marks completed decisions", ctx do
    {doc, source} = capture_pair(ctx)
    pending = call(ctx, :post, "proposals", proposal(doc, source))
    assert %{"proposals" => [item]} = call(ctx, :get, "proposals")
    assert item["proposal_id"] == pending["proposal_id"]
    assert item["document_id"] == doc["id"]
    assert item["status"] == "pending"
    refute Map.has_key?(item, "content")
    grant(ctx.ws, ctx.principal, "sibling")
    assert call(ctx, :get, "proposals", %{"project" => "sibling"})["proposals"] == []
    approve(ctx, pending)
    assert call(ctx, :get, "proposals")["proposals"] == []

    assert [%{"status" => "approved"}] =
             call(ctx, :get, "proposals", %{"status" => "approved"})["proposals"]
  end

  test "a project can bind only to a matching active node in this tenant and workspace", ctx do
    alias OptimalEngine.Topology.Node
    n = System.unique_integer([:positive])
    tenant = "binding-#{n}"
    {:ok, _} = OptimalEngine.Tenancy.Tenant.create(%{id: tenant, name: "Another tenant"})
    {:ok, org} = OptimalEngine.Organization.create(%{tenant_id: tenant, name: "Org", slug: "org"})

    {:ok, ws} =
      Workspace.create(%{
        tenant_id: tenant,
        organization_id: org.id,
        name: "Operations",
        slug: ctx.ws.slug
      })

    actor = "user:#{tenant}"

    {:ok, _} =
      OptimalEngine.Identity.Principal.upsert(%{
        tenant_id: tenant,
        id: actor,
        kind: :user,
        display_name: "Test"
      })

    grant(ws, actor, "operations")
    grant(ctx.ws, ctx.principal, "other")
    foreign = %{ws: ws, token: key(ws, ["*"], principal: actor)}

    register = fn team ->
      req =
        conn(
          :post,
          "/api/nodes",
          Jason.encode!(%{
            workspace: team.ws.id,
            kind: "project",
            name: "Operations",
            slug: "operations"
          })
        )
        |> put_req_header("content-type", "application/json")
        |> put_req_header("authorization", "Bearer " <> team.token)

      resp = Router.call(req, Router.init([]))
      assert resp.status == 200
      Jason.decode!(resp.resp_body)["id"]
    end

    local = register.(ctx)
    remote = register.(foreign)

    assert {:ok, [[^tenant]]} =
             OptimalEngine.Store.raw_query("SELECT tenant_id FROM nodes WHERE id=?1", [remote])

    bind = %{"node_id" => local, "request_id" => "bind-project"}
    call(foreign, :post, "bind", bind, 404)
    call(ctx, :post, "bind", %{bind | "node_id" => remote}, 404)
    call(ctx, :post, "bind", Map.put(bind, "project", "other"), 404)
    assert call(ctx, :post, "bind", bind)["node_id"] == local
    assert call(ctx, :get, "status")["node_id"] == local
    assert call(ctx, :get, "projects")["projects"] == ["operations", "other"]
    assert %{"scope" => %{"node_id" => ^local}} = call(ctx, :get, "graph")
    assert call(foreign, :post, "bind", %{bind | "node_id" => remote})["node_id"] == remote
    call(ctx, :post, "capture", master())

    {:ok, _} =
      Node.upsert(%{
        tenant_id: ctx.ws.tenant_id,
        workspace_id: ctx.ws.id,
        slug: "operations",
        name: "Operations",
        kind: :project,
        status: :archived
      })

    call(ctx, :get, "documents", %{}, 403)
    call(ctx, :post, "capture", master(), 403)
    assert call(ctx, :get, "projects")["projects"] == ["other"]
    assert call(foreign, :get, "projects")["projects"] == ["operations"]
    assert call(foreign, :get, "status")["documents"] == 0
  end

  @tag :ungranted
  test "local mode also requires an explicit project grant for every key and visibility", ctx do
    prior = Application.get_env(:optimal_engine, :acl_absent)
    Application.put_env(:optimal_engine, :acl_absent, :allow)
    on_exit(fn -> Application.put_env(:optimal_engine, :acl_absent, prior) end)

    for visibility <- ["private", "team"],
        path <- ["status", "documents", "terms", "graph", "proposals"] do
      call(ctx, :get, path, %{"visibility" => visibility}, 403)
    end

    call(ctx, :post, "capture", master(), 403)
    call(ctx, :get, "search", %{"q" => "dispatch"}, 403)
    # A deny for an unrelated person must not make this an open project.
    assert :ok =
             OptimalEngine.Identity.ACL.deny(%{
               resource_uri: "optimal://#{ctx.ws.id}/library/operations",
               principal_id: "user:elsewhere"
             })

    call(ctx, :get, "status", %{}, 403)

    assert {:ok, [[0]]} =
             OptimalEngine.Store.raw_query(
               "SELECT count(*) FROM library_spaces WHERE workspace_id=?1",
               [ctx.ws.id]
             )
  end

  @tag :ungranted
  test "an authenticated deployment starts closed until an administrator explicitly grants a project",
       ctx do
    prior = Application.get_env(:optimal_engine, :acl_absent)
    Application.put_env(:optimal_engine, :acl_absent, :deny)
    on_exit(fn -> Application.put_env(:optimal_engine, :acl_absent, prior) end)

    regular = %{
      ctx
      | token: key(ctx.ws, ["read", "write", "library:manage"], principal: ctx.principal)
    }

    op = %{ctx | token: key(ctx.ws)}

    grant = %{
      "principal_id" => ctx.principal,
      "request_id" => "grant",
      "reason" => "Review project",
      "permission" => "read",
      "expected_permission" => "absent"
    }

    call(regular, :get, "status", %{}, 403)
    call(regular, :post, "access", grant, 403)
    call(op, :post, "access", %{grant | "principal_id" => "user:missing"}, 404)
    assert call(op, :post, "access", grant)["permission"] == "read"
    assert call(op, :post, "access", grant)["permission"] == "read"
    assert call(regular, :get, "status")["documents"] == 0
    call(regular, :post, "capture", master(), 403)
    call(regular, :get, "status", %{"project" => "other"}, 403)
    call(op, :post, "access", %{grant | "request_id" => "race", "permission" => "write"}, 409)

    call(op, :post, "access", %{
      grant
      | "expected_permission" => "read",
        "request_id" => "grant-write",
        "permission" => "write"
    })

    call(regular, :post, "capture", master())

    call(op, :post, "access", %{
      grant
      | "expected_permission" => "write",
        "request_id" => "block",
        "permission" => "deny"
    })

    call(regular, :get, "status", %{}, 403)
  end

  test "enrollment can distinguish an empty private inventory from a replicating workspace", ctx do
    assert %{"documents" => 0, "workspace_sync_enabled" => false, "sync" => false} =
             call(ctx, :get, "status")

    assert {:ok, _} = OptimalEngine.Sync.enable(ctx.ws.tenant_id, ctx.ws.id, ctx.principal)
    assert %{"workspace_sync_enabled" => true, "sync" => false} = call(ctx, :get, "status")
    call(ctx, :post, "capture", master(%{"require_local_workspace" => true}), 409)
    call(ctx, :post, "capture", master())
    assert {:ok, _} = OptimalEngine.Sync.Capture.seal()
    batch = OptimalEngine.Sync.changes(ctx.ws.tenant_id, ctx.ws.id, since: 0)
    refute Jason.encode!(batch) =~ "Check inventory"

    refute Enum.any?(
             OptimalEngine.Portability.WorkspaceBundle.exportable_tables(),
             &String.starts_with?(&1, "library_")
           )
  end

  defmodule LocalEmbed do
    @behaviour Plug
    def init(opts), do: opts

    def call(conn, opts) do
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      %{"input" => input} = Jason.decode!(body)
      send(opts[:owner], {:embedded, input, Plug.Conn.get_req_header(conn, "authorization")})
      if Enum.any?(input, &String.contains?(&1, "timeout")), do: Process.sleep(1500)

      data =
        for {text, n} <- Enum.with_index(input) do
          positive = String.contains?(text, "inventory") or String.contains?(text, "stockroom")
          vector = if positive, do: [1, 0], else: [0, 1]
          %{index: n, embedding: vector ++ List.duplicate(0, 766)}
        end

      Plug.Conn.send_resp(conn, 200, Jason.encode!(%{data: data}))
    end
  end

  defp local_model(port) do
    original = System.get_env("OPTIMAL_LIBRARY_EMBED_PORT")

    if port,
      do: System.put_env("OPTIMAL_LIBRARY_EMBED_PORT", to_string(port)),
      else: System.delete_env("OPTIMAL_LIBRARY_EMBED_PORT")

    on_exit(fn ->
      if original,
        do: System.put_env("OPTIMAL_LIBRARY_EMBED_PORT", original),
        else: System.delete_env("OPTIMAL_LIBRARY_EMBED_PORT")
    end)
  end

  test "lexical is independent of local models and fallback is explicit", ctx do
    local_model(nil)
    doc = call(ctx, :post, "capture", master())
    assert %{"semantic" => %{"enabled" => false}} = call(ctx, :get, "status")

    assert %{"hits" => [_], "mode" => "lexical", "fallback" => "disabled"} =
             call(ctx, :get, "search", %{"q" => "dispatch", "mode" => "hybrid"})

    call(ctx, :post, "embed", %{"revision_id" => doc["revision_id"], "request_id" => "e0"}, 422)
    call(ctx, :get, "search", %{"q" => "dispatch", "mode" => "unknown"}, 422)
  end

  test "local semantic lookup is opt-in, separately measured and cannot cross project boundaries",
       ctx do
    ref = LocalEmbed
    {:ok, _} = Plug.Cowboy.http(LocalEmbed, [owner: self()], port: 0, ip: {127, 0, 0, 1}, ref: ref)
    on_exit(fn -> Plug.Cowboy.shutdown(ref) end)
    local_model(:ranch.get_port(ref))
    old = System.get_env("OPTIMAL_EMBED_API_KEY")
    System.put_env("OPTIMAL_EMBED_API_KEY", "unrelated-test-key")

    on_exit(fn ->
      if old,
        do: System.put_env("OPTIMAL_EMBED_API_KEY", old),
        else: System.delete_env("OPTIMAL_EMBED_API_KEY")
    end)

    doc = call(ctx, :post, "capture", master())
    args = %{"revision_id" => doc["revision_id"], "request_id" => "e1"}
    grant(ctx.ws, ctx.principal, "other")
    grant(ctx.ws, ctx.principal, "another")
    call(ctx, :post, "embed", Map.put(args, "project", "other"), 404)
    assert %{"hits" => []} = call(ctx, :get, "search", %{"q" => "stockroom"})
    refute_received {:embedded, _, _}
    assert %{"sections" => 2, "next" => nil} = receipt = call(ctx, :post, "embed", args)
    assert_receive {:embedded, [_, _], []}
    assert ^receipt = call(ctx, :post, "embed", args)
    refute_received {:embedded, _, _}
    assert %{"semantic" => %{"indexed" => 2, "sections" => 2}} = call(ctx, :get, "status")
    q = %{"q" => "stockroom", "mode" => "semantic"}
    assert %{"hits" => [hit], "mode" => "semantic"} = call(ctx, :get, "search", q)
    assert_receive {:embedded, ["search_query: stockroom"], []}
    assert hit["revision_id"] == doc["revision_id"] and hit["section"] == 1
    assert %{"hits" => []} = call(ctx, :get, "search", Map.put(q, "project", "another"))

    assert %{"hits" => [_ | _], "mode" => "hybrid"} =
             call(ctx, :get, "search", %{"q" => "inventory", "mode" => "hybrid"})

    # A single incidental word in a different section must not outrank a
    # relevant semantic result for a multiword question.
    assert %{"hits" => [best, _]} =
             call(ctx, :get, "search", %{"q" => "check calling delivery", "mode" => "hybrid"})

    assert best["section"] == 2

    assert %{"hits" => [_], "fallback" => "unavailable", "mode" => "lexical"} =
             call(ctx, :get, "search", %{"q" => "dispatch timeout", "mode" => "hybrid"})

    assert %{"hits" => [_]} = call(ctx, :get, "search", %{"q" => "dispatch"})
    call(ctx, :post, "reindex", Map.put(args, "request_id", "rebuild"))
    assert %{"semantic" => %{"indexed" => 0, "sections" => 2}} = call(ctx, :get, "status")
  end

  test "active product, operations and learning nodes can anchor a project without changing their kind",
       ctx do
    for kind <- [:product, :operation, :learning, :person] do
      slug = Atom.to_string(kind)

      {:ok, node} =
        OptimalEngine.Topology.Node.upsert(%{
          workspace_id: ctx.ws.id,
          tenant_id: ctx.ws.tenant_id,
          name: slug,
          slug: slug,
          kind: kind
        })

      grant(ctx.ws, ctx.principal, slug)
      bind = %{"project" => slug, "node_id" => node.id, "request_id" => "bind-" <> slug}

      if kind == :person do
        call(ctx, :post, "bind", bind, 404)
      else
        call(ctx, :post, "bind", bind)
        status = call(ctx, :get, "status", %{"project" => slug})
        assert status["node_id"] == node.id
        assert status["node_kind"] == slug
      end
    end
  end

  test "hierarchy cannot loop through an older label and a retraction frees the path", ctx do
    {_, source} = capture_pair(ctx)

    team = fn key, version ->
      call(ctx, :post, "terms", %{
        "key" => key,
        "type" => "team",
        "label" => "#{key} v#{version}",
        "definition" => "Operations team",
        "expected_version" => version - 1,
        "request_id" => "term-#{key}-#{version}"
      })["id"]
    end

    a = team.("north", 1)
    b = team.("south", 1)
    c = team.("west", 1)

    assert_edge = fn sub, obj, rel, key, status ->
      call(
        ctx,
        :post,
        "facts",
        %{
          "subject" => sub,
          "predicate" => rel,
          "object" => obj,
          "request_id" => key,
          "evidence" => %{"revision_id" => source["revision_id"], "section" => 1}
        },
        status
      )
    end

    for predicate <- ["reports-to", "part-of"] do
      first = assert_edge.(a, b, predicate, predicate <> "-ab", 200)
      assert_edge.(b, c, predicate, predicate <> "-bc", 200)

      newest =
        if predicate == "reports-to",
          do: team.("north", 2),
          else: call(ctx, :get, "terms", %{"key" => "north"})["id"]

      assert assert_edge.(c, newest, predicate, predicate <> "-cycle", 422)["error"] ==
               "hierarchy_cycle"

      call(ctx, :post, "retract", %{
        "id" => first["id"],
        "reason" => "Reorganized",
        "request_id" => predicate <> "-retract"
      })

      assert_edge.(c, newest, predicate, predicate <> "-ca", 200)
    end
  end
end
