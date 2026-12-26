defmodule OptimalEngine.Library.Repository do
  @moduledoc """
  The write boundary for the library. The sequence is the commit order inside
  one space, independent of wall clocks. A repeat returns the original compact
  receipt. Only an identical request by the same principal can reuse a key.
  """
  alias OptimalEngine.Authority.CanonicalJSON
  alias OptimalEngine.Store
  alias OptimalEngine.Store.ReadSnapshot
  alias OptimalEngine.Library.Access

  def id(prefix),
    do: prefix <> "_" <> Base.url_encode64(:crypto.strong_rand_bytes(18), padding: false)

  defp now, do: DateTime.utc_now() |> DateTime.truncate(:microsecond) |> DateTime.to_iso8601()
  def digest(bytes), do: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)
  def fail(reason), do: throw({:library, reason})
  def check(true, _reason), do: :ok
  def check(_, reason), do: fail(reason)

  def text(value, max \\ 256) do
    check(
      is_binary(value) and byte_size(value) in 1..max and String.valid?(value) and
        not String.contains?(value, <<0>>) and String.trim(value) != "",
      :invalid_text
    )

    value
  end

  def timestamp(nil, fallback), do: fallback

  def timestamp(value, _) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, t, _} -> DateTime.to_iso8601(t)
      _ -> fail(:invalid_timestamp)
    end
  end

  def timestamp(_, _), do: fail(:invalid_timestamp)

  def rows(%{reader: snap}, sql, args), do: result(ReadSnapshot.query(snap, sql, args))
  def rows(%{tx: tx}, sql, args), do: result(Store.txn_query(tx, sql, args))
  def execute(%{tx: tx}, sql, args), do: result(Store.txn_execute(tx, sql, args))
  defp result({:ok, value}), do: value
  defp result({:error, _}), do: fail(:storage_failure)

  def one(q, sql, args) do
    case rows(q, sql, args) do
      [row] -> row
      [] -> fail(:not_found)
      _ -> fail(:ambiguous)
    end
  end

  def read(scope, fun) do
    ReadSnapshot.interactive(fn reader ->
      guarded(fn ->
        q = %{reader: reader, scope: scope, space: scope.id}
        fun.(valid_scope(q))
      end)
    end)
  end

  defp guarded(fun) do
    {:ok, fun.()}
  catch
    {:library, reason} -> {:error, reason}
  end

  @project_kinds ~w(project domain context product operation learning)
  @page_size 50

  # A grant can precede the first document. Never enumerate other principals'
  # private spaces or use their presence to decide if a project exists.
  def projects(%Access{permission: :read, project: nil} = scope, cursor) do
    ReadSnapshot.interactive(fn reader ->
      guarded(fn ->
        q = %{reader: reader, scope: scope}
        active_workspace!(q)
        check(cursor == "" or Access.valid_slug?(cursor), :invalid_cursor)
        prefix = Access.uri(%{scope | project: ""})
        found = granted_projects(q, prefix, prefix <> cursor, [])
        {page, rest} = Enum.split(found, @page_size)
        %{"projects" => page, "next" => if(rest != [], do: List.last(page))}
      end)
    end)
  end

  defp granted_projects(%{scope: s} = q, prefix, cursor, acc) do
    # Match read or stronger grants for this actor only. A group or direct
    # denial takes precedence even when a different grant is present.
    batch =
      rows(
        q,
        """
          WITH grants AS (
            SELECT a.resource_uri FROM acls a
            WHERE a.tenant_id=?1 AND a.resource_uri>?2 AND substr(a.resource_uri,1,length(?3))=?3
              AND (a.principal_id=?4 OR a.group_id IN
                (SELECT group_id FROM principal_groups WHERE principal_id=?4))
            GROUP BY a.resource_uri
            HAVING MAX(CASE WHEN a.permission='deny' THEN 1 ELSE 0 END)=0
               AND MAX(CASE WHEN a.permission IN ('admin','write','read') THEN 1 ELSE 0 END)=1
            ORDER BY a.resource_uri LIMIT #{@page_size + 1}
          )
          SELECT g.resource_uri,ls.classification,ls.node_id,n.kind FROM grants g
          LEFT JOIN library_spaces ls ON ls.tenant_id=?1 AND ls.workspace_id=?5
            AND ls.organization_id=?6 AND ls.owner=?7 AND ls.visibility=?8
            AND ls.project=substr(g.resource_uri,length(?3)+1)
          LEFT JOIN nodes n ON n.id=ls.node_id AND n.tenant_id=ls.tenant_id
            AND n.workspace_id=ls.workspace_id AND n.slug=ls.project
            AND n.status='active' AND n.lifecycle_state='active'
          ORDER BY g.resource_uri
        """,
        [s.tenant, cursor, prefix, s.actor, s.workspace, s.org, s.owner, s.visibility]
      )

    visible =
      for [uri, classification, node, kind] <- batch,
          classification in [nil, s.classification],
          is_nil(node) or kind in @project_kinds,
          project = String.replace_prefix(uri, prefix, ""),
          Access.valid_slug?(project),
          do: project

    found = acc ++ visible

    if length(found) <= @page_size and length(batch) > @page_size do
      granted_projects(q, prefix, hd(List.last(batch)), found)
    else
      found
    end
  end

  defp active_workspace!(%{scope: s} = q) do
    [raw] =
      one(
        q,
        """
          SELECT w.metadata FROM workspaces w JOIN organizations o ON w.organization_id=o.id
          WHERE w.id=?1 AND w.tenant_id=?2 AND o.id=?3 AND o.tenant_id=?2
          AND w.status='active' AND o.status='active'
        """,
        [s.workspace, s.tenant, s.org]
      )

    actual =
      case Jason.decode(raw || "{}") do
        {:ok, %{"data_class" => c}} when c in ~w(public internal confidential restricted) -> c
        {:ok, %{"data_class" => _}} -> "restricted"
        {:ok, %{}} -> "internal"
        _ -> "restricted"
      end

    check(actual == s.classification, :forbidden)

    if s.kind == :user do
      one(q, "SELECT id FROM principals WHERE tenant_id=?1 AND id=?2 AND kind='user'", [
        s.tenant,
        s.actor
      ])
    end

    actual
  end

  defp valid_scope(%{scope: s} = q) do
    check(Access.valid_slug?(s.project), :invalid_scope)
    actual = active_workspace!(q)
    stored = rows(q, "SELECT classification,node_id FROM library_spaces WHERE id=?1", [s.id])

    {node, kind} =
      case stored do
        [] ->
          {nil, nil}

        [[^actual, nil]] ->
          {nil, nil}

        [[^actual, id]] ->
          {id, node_kind(q, id) || fail(:forbidden)}

        _ ->
          fail(:forbidden)
      end

    Access.authorize!(q)
    Map.merge(q, %{node: node, node_kind: kind})
  end

  # Set only the direct project grant. A deny from a group still wins.
  # The acting administrator owns the receipt, never the recipient's shelf.
  def set_access(%{scope: s} = q, p) do
    check(s.permission == :manage_access, :forbidden)
    target = text(p["principal_id"])
    reason = text(p["reason"], 2048)
    permission = p["permission"]
    check(permission in ~w(read write deny), :invalid_permission)
    one(q, "SELECT id FROM principals WHERE tenant_id=?1 AND id=?2", [s.tenant, target])
    args = [s.tenant, Access.uri(s), target]

    previous =
      case rows(
             q,
             "SELECT DISTINCT permission FROM acls WHERE tenant_id=?1 AND resource_uri=?2 AND principal_id=?3 AND group_id IS NULL",
             args
           ) do
        [] -> "absent"
        [[v]] when v in ~w(read write deny) -> v
        _ -> fail(:conflict)
      end

    check(previous == p["expected_permission"], :conflict)

    execute(
      q,
      "DELETE FROM acls WHERE tenant_id=?1 AND resource_uri=?2 AND principal_id=?3 AND group_id IS NULL",
      args
    )

    execute(
      q,
      "INSERT INTO acls (tenant_id,resource_uri,principal_id,permission) VALUES (?1,?2,?3,?4)",
      args ++ [permission]
    )

    receipt = %{
      "principal_id" => target,
      "permission" => permission,
      "previous" => previous,
      "sequence" => q.seq
    }

    {nil, Map.put(receipt, "reason", reason), receipt}
  end

  # A project can also be a continuing product, process or research topic.
  # Keep the existing node type and never use a person as a project root.
  defp node_kind(%{scope: s} = q, id) do
    case rows(
           q,
           """
             SELECT kind FROM nodes
             WHERE tenant_id=?1 AND workspace_id=?2 AND id=?3 AND slug=?4
               AND status='active' AND lifecycle_state='active'
           """,
           [s.tenant, s.workspace, id, s.project]
         ) do
      [[kind]] when kind in @project_kinds -> kind
      _ -> nil
    end
  end

  # A binding points at an already-authorized node. It never creates a
  # topology row from a private path or changes a node owned by a workspace.
  def bind(q, p) do
    Access.human!(q.scope, "library:manage")
    id = text(p["node_id"], 512)
    check(is_binary(node_kind(q, id)), :not_found)
    check(q.node in [nil, id], :conflict)

    check(
      execute(
        q,
        "UPDATE library_spaces SET node_id=?2 WHERE id=?1 AND (node_id IS NULL OR node_id=?2)",
        [q.space, id]
      ) == 1,
      :conflict
    )

    receipt = %{"node_id" => id, "sequence" => q.seq}
    {nil, receipt, receipt}
  end

  # Look up the same replay fence before work outside the transaction.
  # The commit path checks it again after taking the write snapshot.
  def replay(q, op, input) do
    request = digest(text(input["request_id"], 128))
    hash = CanonicalJSON.hash([op, Map.drop(input, ~w(actor_id tenant tenant_id))])

    case rows(
           q,
           "SELECT fingerprint,response FROM library_events WHERE space_id=?1 AND actor=?2 AND request_id=?3",
           [q.space, q.scope.actor, request]
         ) do
      [[^hash, saved]] -> {:replay, Jason.decode!(saved)}
      [] -> {:new, request, hash}
      _ -> fail(:request_conflict)
    end
  end

  def write(%Access{} = s, op, input, fun) do
    Store.transaction(fn tx ->
      guarded(fn ->
        q = %{tx: tx, scope: s, space: s.id}
        q = valid_scope(q)

        if input["require_local_workspace"] == true do
          check(not OptimalEngine.Library.Search.workspace_sync?(q), :conflict)
        end

        check(input["expected_node_id"] in [nil, q.node], :conflict)
        check(input["expected_classification"] in [nil, s.classification], :conflict)
        check(input["expected_owner"] in [nil, s.owner], :conflict)

        execute(
          q,
          """
            INSERT INTO library_spaces (id,tenant_id,organization_id,workspace_id,project,owner,visibility,classification)
            VALUES (?1,?2,?3,?4,?5,?6,?7,?8) ON CONFLICT(id) DO NOTHING
          """,
          [s.id, s.tenant, s.org, s.workspace, s.project, s.owner, s.visibility, s.classification]
        )

        case replay(q, op, input) do
          {:replay, saved} -> saved
          {:new, request, hash} -> commit(q, op, request, hash, fun)
        end
      end)
    end)
  end

  # Redact prior receipts, preserving only replay fences. Otherwise a
  # delayed capture retry could bring back an erased source. No other
  # project or independently approved team copy is removed.
  def erase(q, p) do
    Access.human!(q.scope, "library:manage")
    check(q.scope.visibility == "private", :forbidden)

    [holds] =
      one(
        q,
        "SELECT count(*) FROM legal_holds h JOIN contexts c ON c.id=h.signal_id WHERE h.tenant_id=?1 AND h.released_at IS NULL AND c.tenant_id=?1 AND c.created_by=?2",
        [q.scope.tenant, q.scope.actor]
      )

    check(holds == 0, :forbidden)
    check(p["confirm_project"] == q.scope.project, :invalid_scope)
    check(p["expected_sequence"] == q.seq - 1, :conflict)
    count = execute(q, "DELETE FROM library_documents WHERE space_id=?1", [q.space])
    execute(q, "DELETE FROM library_terms WHERE space_id=?1", [q.space])
    execute(q, "DELETE FROM library_labels WHERE space_id=?1", [q.space])

    execute(
      q,
      "UPDATE library_events SET details='{}', response='{}', fingerprint='erased', document_id=NULL WHERE space_id=?1",
      [q.space]
    )

    result = %{"erased" => count, "sequence" => q.seq}
    {nil, result, result}
  end

  defp commit(q, op, request, hash, fun) do
    check(
      execute(q, "UPDATE library_spaces SET sequence=sequence+1 WHERE id=?1", [q.space]) == 1,
      :conflict
    )

    [seq] = one(q, "SELECT sequence FROM library_spaces WHERE id=?1", [q.space])
    at = now()
    ctx = Map.merge(q, %{seq: seq, at: at, event: id("evt"), request: request})
    {doc_id, details, response} = fun.(ctx)

    execute(
      q,
      """
        INSERT INTO library_events (id,space_id,seq,actor,request_id,operation,fingerprint,document_id,details,response,recorded_at)
        VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11)
      """,
      [
        ctx.event,
        q.space,
        seq,
        q.scope.actor,
        request,
        op,
        hash,
        doc_id,
        Jason.encode!(details),
        Jason.encode!(response),
        at
      ]
    )

    response
  end
end
