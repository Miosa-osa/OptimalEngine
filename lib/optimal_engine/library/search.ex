defmodule OptimalEngine.Library.Search do
  @moduledoc """
  Scoped extractive retrieval. The citation always points to the immutable
  section that supplied the answer. No document text goes to an external model.
  """
  alias OptimalEngine.{EntityRegistry, Store.FullText}
  alias OptimalEngine.Library.{Access, Documents, Repository, Taxonomy, Semantic}
  import OptimalEngine.Library.Repository

  @stop ~w(a an and are as at by can did do does for from how i in is it me my of on or our please should tell that the this to was what when where which who why with would you)
  @max_sections 1024

  def index(q, rev, title, body) do
    parts = Documents.sections(body)
    check(length(parts) <= @max_sections, :too_many_sections)

    for part <- parts do
      execute(
        q,
        "INSERT INTO library_sections(id,revision_id,section_no,title,content) VALUES(?1,?2,?3,?4,?5)",
        [id("section"), rev, part["number"], title, part["text"]]
      )
    end

    execute(q, "UPDATE library_revisions SET indexed=1 WHERE id=?1", [rev])
  end

  def rebuild(q, p) do
    Access.human!(q.scope, "library:manage")
    rev = Documents.revision(q, p["revision_id"])
    doc = Documents.document(q, rev["document_id"])
    execute(q, "DELETE FROM library_sections WHERE revision_id=?1", [rev["revision_id"]])
    index(q, rev["revision_id"], doc["title"], rev["content"])
    receipt = %{"revision_id" => rev["revision_id"], "sequence" => q.seq}
    {doc["id"], receipt, receipt}
  end

  def status(q) do
    [docs, revs, pending] =
      one(
        q,
        """
          SELECT count(DISTINCT d.id),count(r.id),coalesce(sum(CASE WHEN r.indexed=0 THEN 1 ELSE 0 END),0)
          FROM library_documents d JOIN library_revisions r ON d.id=r.document_id WHERE d.space_id=?1
        """,
        [q.space]
      )

    [props] =
      one(
        q,
        """
          SELECT count(p.id) FROM library_documents d JOIN library_proposals p ON d.id=p.document_id
          WHERE d.space_id=?1 AND p.status='pending'
        """,
        [q.space]
      )

    [sequence] =
      one(q, "SELECT COALESCE(MAX(sequence),0) FROM library_spaces WHERE id=?1", [q.space])

    Map.merge(Access.describe(q.scope), %{
      "node_id" => q.node,
      "node_kind" => q.node_kind,
      "principal_id" => q.scope.actor,
      "permissions" => Access.permissions(q),
      "sequence" => sequence,
      "documents" => docs,
      "revisions" => revs,
      "pending" => pending,
      "proposals" => props,
      "mode" => "lexical",
      "semantic" => Semantic.status(q),
      "workspace_sync_enabled" => workspace_sync?(q),
      "sync" => false
    })
  end

  def workspace_sync?(q) do
    rows(q, "SELECT 1 FROM sync_workspaces WHERE workspace_id=?1", [q.scope.workspace]) != []
  end

  def search(scope, p) do
    with {:ok, query} <- Semantic.query(scope, p) do
      case FullText.refresh(["library_fts"]) do
        :ok -> Repository.read(scope, &find(&1, p, query))
        _ -> {:error, :storage_failure}
      end
    end
  end

  defp find(q, p, query) do
    tokens =
      p["q"]
      |> text(512)
      |> EntityRegistry.normalize()
      |> String.split()
      |> Enum.filter(&String.match?(&1, ~r/[\p{L}\p{N}]/u))
      |> Enum.take(24)

    check(tokens != [], :invalid_query)
    aliases = Taxonomy.expand(q, tokens)
    words = Enum.reject(tokens, &(&1 in @stop))
    terms = Enum.uniq(aliases ++ if(words == [], do: tokens, else: words))
    match = Enum.map_join(terms, " OR ", &("\"" <> String.replace(&1, "\"", "\"\"") <> "\""))

    {source, where, score, param} =
      case FullText.postgres?() do
        true ->
          {:ok, json} = FullText.query_param("library_fts", match)

          {"optimal_fts_match('library_fts',?1) f JOIN library_sections s ON s.id=f.doc_key",
           "TRUE", "f.score", json}

        false ->
          {"library_fts JOIN library_sections s ON s.ordinal=library_fts.rowid",
           "library_fts MATCH ?1", "-bm25(library_fts)", match}
      end

    current = if p["history"] == "true", do: "", else: "AND r.id=d.reference_id"

    matches =
      rows(
        q,
        """
          SELECT d.id,d.title,d.kind,r.id,r.digest,s.section_no,s.content,r.branch
          FROM #{source}
          JOIN library_revisions r ON r.id=s.revision_id
          JOIN library_documents d ON d.id=r.document_id
          WHERE #{where} AND d.space_id=?2 #{current}
          ORDER BY #{score} DESC,d.id,r.seq DESC,s.section_no LIMIT 10
        """,
        [param, q.space]
      )

    {matches, retrieval} = Semantic.rank(q, current, matches, query, {terms, aliases})

    hits =
      Enum.map(matches, fn [doc, title, type, rev, sha, n, body, branch] ->
        section = Documents.section!(Documents.revision(q, rev), n)
        check(section["text"] == body, :integrity_error)

        params =
          URI.encode_query(%{
            "workspace" => q.scope.workspace,
            "project" => q.scope.project,
            "visibility" => q.scope.visibility,
            "section" => n
          })

        %{
          "document_id" => doc,
          "title" => title,
          "type" => type,
          "revision_id" => rev,
          "digest" => sha,
          "branch" => branch,
          "section" => n,
          "section_digest" => section["digest"],
          "quote" => String.slice(body, 0, 1600),
          "url" => "/api/library/revisions/" <> rev <> "?" <> params
        }
      end)

    Map.merge(Access.describe(q.scope), %{
      "hits" => hits,
      "expanded_labels" => aliases
    })
    |> Map.merge(retrieval)
  end
end
