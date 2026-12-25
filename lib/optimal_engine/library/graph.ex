defmodule OptimalEngine.Library.Graph do
  @moduledoc """
  The ontology restricts both ends of a directed fact. Graph reads join the
  scoped, immutable term versions, with evidence pinned to a single section.
  Retraction closes an assertion at a recorded sequence and preserves history.
  """
  alias OptimalEngine.Library.{Access, Documents, History, Taxonomy}
  import OptimalEngine.Library.Repository

  @ontology %{
    "owns" => {~w(team person organization role), ~w(process project system policy asset)},
    "uses" => {~w(process team role person project), ~w(asset system policy)},
    "implements" => {~w(process system), ~w(policy)},
    "reports-to" => {~w(person role team), ~w(person role team organization)},
    "part-of" =>
      {~w(project process topic system team), ~w(organization project process topic system team)},
    "depends-on" => {~w(system project process asset), ~w(system project process asset)},
    "governs" => {~w(policy), ~w(process system project asset)}
  }

  defp ontology do
    Map.new(@ontology, fn {key, {s, o}} -> {key, %{"subject" => s, "object" => o}} end)
  end

  def assert_fact(q, p) do
    Access.human!(q.scope, "library:manage")
    s = Taxonomy.by_id(q, p["subject"])
    o = Taxonomy.by_id(q, p["object"])
    {subjects, objects} = Map.get(@ontology, p["predicate"]) || fail(:invalid_predicate)

    check(
      s["type"] in subjects and o["type"] in objects and s["key"] != o["key"],
      :invalid_relationship
    )

    if p["predicate"] in ["reports-to", "part-of"] do
      check_hierarchy(q, p["predicate"], s["key"], o["key"])
    end

    check(is_map(p["evidence"]), :evidence_required)
    r = Documents.revision(q, p["evidence"]["revision_id"])
    section = Documents.section!(r, p["evidence"]["section"])
    effective = timestamp(p["effective_at"], q.at)
    id = id("fact")

    check(
      rows(
        q,
        "SELECT id FROM library_facts WHERE space_id=?1 AND subject=?2 AND predicate=?3 AND object_id=?4 AND retracted IS NULL ORDER BY asserted LIMIT 1",
        [q.space, s["id"], p["predicate"], o["id"]]
      ) == [],
      :conflict
    )

    execute(
      q,
      """
        INSERT INTO library_facts(id,space_id,subject,predicate,object_id,revision_id,section_no,section_digest,asserted,effective_at)
        VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9,?10)
      """,
      [
        id,
        q.space,
        s["id"],
        p["predicate"],
        o["id"],
        r["revision_id"],
        section["number"],
        section["digest"],
        q.seq,
        effective
      ]
    )

    receipt = %{"id" => id, "sequence" => q.seq, "effective_at" => effective}
    {r["document_id"], Map.merge(receipt, Map.take(p, ~w(subject predicate object))), receipt}
  end

  # A new parent must never lead back to its child, including via facts
  # pinned to an earlier version of the same term. UNION deduplicates visits.
  defp check_hierarchy(q, predicate, child, parent) do
    result =
      rows(
        q,
        """
          WITH RECURSIVE ancestors(term_key) AS (
            SELECT term_key FROM library_terms WHERE space_id=?1 AND term_key=?2
            UNION
            SELECT o.term_key FROM ancestors a
              JOIN library_terms s ON s.space_id=?1 AND s.term_key=a.term_key
              JOIN library_facts f ON f.space_id=?1 AND f.subject=s.id
              JOIN library_terms o ON o.space_id=?1 AND o.id=f.object_id
              WHERE f.predicate=?3 AND f.retracted IS NULL
          )
          SELECT count(*) FROM ancestors WHERE term_key=?4
        """,
        [q.space, parent, predicate, child]
      )

    check(result == [[0]], :hierarchy_cycle)
  end

  def retract(q, p) do
    Access.human!(q.scope, "library:manage")

    [doc] =
      one(
        q,
        "SELECT r.document_id FROM library_facts f JOIN library_revisions r ON r.id=f.revision_id WHERE f.space_id=?1 AND f.id=?2 AND f.retracted IS NULL",
        [q.space, text(p["id"])]
      )

    execute(
      q,
      "UPDATE library_facts SET retracted=?1 WHERE space_id=?2 AND id=?3 AND retracted IS NULL",
      [q.seq, q.space, p["id"]]
    )

    receipt = %{"id" => p["id"], "sequence" => q.seq, "status" => "retracted"}
    {doc, Map.put(receipt, "reason", text(p["reason"], 2048)), receipt}
  end

  def get(q, %{"id" => "doc_" <> _ = id} = p) do
    h = History.show(q, id, p)
    nodes = Enum.map(h["revisions"], &Map.put(&1, "id", &1["revision_id"]))

    revisions =
      Enum.flat_map(nodes, fn r ->
        rev = Documents.revision(q, r["id"])
        parents = if r["parent_id"], do: [edge(r["id"], "derived-from", r["parent_id"])], else: []

        cites =
          for ev <- rev["evidence"]["evidence"] || [],
              do: Map.put(edge(r["id"], "cites", ev["revision_id"]), "evidence", ev)

        parents ++ cites
      end)

    edges = [
      edge(id, "master", h["master_id"]),
      edge(id, "reference", h["reference_id"]),
      edge(id, "part-of", q.scope.project) | revisions
    ]

    %{
      "nodes" => [Map.take(Documents.document(q, id), ~w(id title type)) | nodes],
      "edges" => edges,
      "next" => h["next"],
      "as_of_sequence" => h["as_of_sequence"]
    }
  end

  def get(q, %{"id" => id} = p) do
    term = Taxonomy.by_id(q, id)
    at = History.cutoff(q, p)
    check(term["sequence"] <= at, :not_found)
    cursor = History.after_seq(p)

    matches =
      rows(
        q,
        """
          SELECT id,subject,predicate,object_id,revision_id,section_no,section_digest,asserted,effective_at
          FROM library_facts WHERE space_id=?1 AND (subject=?2 OR object_id=?2)
          AND asserted<=?3 AND (retracted IS NULL OR retracted>?3) AND asserted>?4
          ORDER BY asserted LIMIT 51
        """,
        [q.space, id, at, cursor]
      )

    edges =
      matches
      |> Enum.take(50)
      |> Enum.map(fn [fid, s, pred, o, rev, n, sha, seq, effective] ->
        Map.merge(edge(s, pred, o), %{
          "id" => fid,
          "sequence" => seq,
          "effective_at" => effective,
          "evidence" => %{"revision_id" => rev, "section" => n, "section_digest" => sha}
        })
      end)

    ids = [id | Enum.flat_map(edges, &[&1["subject"], &1["object"]])] |> Enum.uniq()

    %{
      "nodes" => Enum.map(ids, &Taxonomy.by_id(q, &1)),
      "edges" => edges,
      "as_of_sequence" => at,
      "next" => if(length(matches) > 50, do: List.last(edges)["sequence"])
    }
  end

  def get(q, _) do
    s = q.scope

    %{
      "types" => Taxonomy.types(),
      "relationships" => ontology(),
      "scope" => Map.put(Access.describe(s), "node_id", q.node),
      "edges" => [
        edge(s.org, "scoped-to", s.tenant),
        edge(s.workspace, "part-of", s.org),
        edge(q.node || s.project, "part-of", s.workspace)
      ]
    }
  end

  defp edge(a, r, b), do: %{"subject" => a, "predicate" => r, "object" => b}
end
