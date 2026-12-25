defmodule OptimalEngine.Library.Documents do
  @moduledoc """
  A fixed master, append-only variations, and an independent reference pointer.
  Source text is kept byte-for-byte. Section numbers are ordinal within a
  revision, so a repeated heading still has an unambiguous address.
  """
  import OptimalEngine.Library.Repository
  alias OptimalEngine.Authority.CanonicalJSON
  alias OptimalEngine.Library.Access

  @kinds ~w(note conversation playbook report action-item reference decision source)
  @origins ~w(file voice connector api manual)
  @max_sections 1024
  @doc_columns "id,title,kind,master_id,reference_id,metadata,created_at"
  def kinds, do: @kinds

  def capture(q, p) do
    check(q.scope.visibility == "private", :forbidden)
    check(p["type"] in @kinds and p["origin"] in @origins, :invalid_type)
    source = text(p["source"], 512)
    body = text(p["content"], 1_000_000)
    hash = CanonicalJSON.hash([p["origin"], source])

    metadata = %{
      "source" => source,
      "origin" => p["origin"],
      "observed_at" => timestamp(p["observed_at"], q.at),
      "source_author" => optional(p["source_author"]),
      "owner" => q.scope.actor
    }

    create(q, hash, text(p["title"]), p["type"], body, metadata)
  end

  def update_source(q, p) do
    check(q.scope.visibility == "private", :forbidden)
    parent = revision(q, p["parent_id"])
    doc = document(q, parent["document_id"])
    check(doc["type"] in ~w(note source conversation), :invalid_type)

    [head] =
      one(
        q,
        "SELECT id FROM library_revisions WHERE document_id=?1 AND branch_key IN ('master','source') ORDER BY seq DESC LIMIT 1",
        [doc["id"]]
      )

    check(parent["revision_id"] == head, :conflict)
    body = text(p["content"], 1_000_000)
    check(body != parent["content"], :no_change)
    rev = id("rev")
    observed = timestamp(p["observed_at"], q.at)

    details = %{
      "reason" => text(p["reason"], 2048),
      "trigger" => "source_updated",
      "parent_id" => head,
      "revision_id" => rev,
      "before_digest" => parent["digest"],
      "after_digest" => digest(body),
      "observed_at" => observed,
      "ingested_at" => q.at,
      "importer" => q.scope.actor,
      "result" => "recorded"
    }

    append(q, doc["id"], rev, head, "source", body, Map.merge(doc["metadata"], details), observed)

    response =
      receipt(q, doc["id"], rev, body)
      |> Map.put("master_id", doc["master_id"])
      |> Map.put("sequence", q.seq)

    {doc["id"], details, response}
  end

  defp optional(nil), do: nil
  defp optional(s), do: text(s)

  def create(q, hash, title, kind, body, metadata) do
    existing =
      rows(
        q,
        """
          SELECT d.id,d.master_id,r.digest FROM library_documents d
          JOIN library_revisions r ON r.id=d.master_id AND r.document_id=d.id
          WHERE d.space_id=?1 AND d.source_key=?2
        """,
        [q.space, hash]
      )

    case existing do
      [] ->
        doc = id("doc")
        rev = id("rev")

        execute(
          q,
          """
            INSERT INTO library_documents (id,space_id,source_key,title,kind,master_id,reference_id,metadata,created_at)
            VALUES (?1,?2,?3,?4,?5,?6,?6,?7,?8)
          """,
          [doc, q.space, hash, title, kind, rev, Jason.encode!(metadata), q.at]
        )

        evidence =
          Map.merge(metadata, %{
            "digest" => digest(body),
            "ingested_at" => q.at,
            "importer" => q.scope.actor
          })

        append(q, doc, rev, nil, "master", body, evidence, metadata["observed_at"] || q.at)
        {doc, %{"result" => "created", "revision_id" => rev}, receipt(q, doc, rev, body)}

      [[doc, rev, prior]] ->
        check(digest(body) == prior, :source_changed)
        {doc, %{"result" => "unchanged", "revision_id" => rev}, receipt(q, doc, rev, body)}
    end
  end

  defp receipt(q, doc, rev, body) do
    Map.merge(Access.describe(q.scope), %{
      "id" => doc,
      "revision_id" => rev,
      "master_id" => rev,
      "digest" => digest(body)
    })
  end

  def append(q, doc, rev, parent, branch, body, evidence, effective) do
    execute(
      q,
      """
        INSERT INTO library_revisions (id,document_id,parent_id,branch,seq,content,digest,evidence,actor,recorded_at,effective_at,branch_key)
        VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,?12)
      """,
      [
        rev,
        doc,
        parent,
        branch,
        q.seq,
        body,
        digest(body),
        Jason.encode!(evidence),
        q.scope.actor,
        q.at,
        effective,
        String.downcase(branch)
      ]
    )

    title = document(q, doc)["title"]
    OptimalEngine.Library.Search.index(q, rev, title, body)
  end

  defp map_doc([doc, title, kind, master, current, meta, at]),
    do: %{
      "id" => doc,
      "title" => title,
      "type" => kind,
      "master_id" => master,
      "reference_id" => current,
      "metadata" => Jason.decode!(meta),
      "created_at" => at
    }

  def document(q, doc) do
    one(q, "SELECT #{@doc_columns} FROM library_documents WHERE space_id=?1 AND id=?2", [
      q.space,
      text(doc)
    ])
    |> map_doc()
  end

  def browse(q, p) do
    after_id = p["after"] || ""
    check(is_binary(after_id), :invalid_cursor)
    kind = p["type"] || ""
    check(kind in @kinds or kind == "", :invalid_type)

    docs =
      rows(
        q,
        """
          SELECT #{@doc_columns} FROM library_documents WHERE space_id=?1 AND id>?2
          AND (?3='' OR kind=?3) ORDER BY id LIMIT 51
        """,
        [q.space, after_id, kind]
      )
      |> Enum.map(&map_doc/1)

    page = Enum.take(docs, 50)

    Map.merge(Access.describe(q.scope), %{
      "documents" => page,
      "next" => if(length(docs) > 50, do: List.last(page)["id"])
    })
  end

  def revision(q, id) do
    [doc, parent, branch, seq, body, sha, ev, actor, at, effective] =
      one(
        q,
        """
          SELECT r.document_id,r.parent_id,r.branch,r.seq,r.content,r.digest,r.evidence,r.actor,r.recorded_at,r.effective_at
          FROM library_revisions r JOIN library_documents d ON r.document_id=d.id
          WHERE d.space_id=?1 AND r.id=?2
        """,
        [q.space, text(id)]
      )

    check(digest(body) == sha, :integrity_error)

    %{
      "document_id" => doc,
      "revision_id" => id,
      "parent_id" => parent,
      "branch" => branch,
      "sequence" => seq,
      "content" => body,
      "digest" => sha,
      "evidence" => Jason.decode!(ev),
      "actor" => actor,
      "recorded_at" => at,
      "effective_at" => effective
    }
  end

  def open(q, id, section) do
    rev = revision(q, id)

    origin =
      Map.merge(Access.describe(q.scope), rev)
      |> Map.put("document", document(q, rev["document_id"]))

    if section do
      check(is_binary(section) and Regex.match?(~r/\A[1-9][0-9]{0,5}\z/, section), :invalid_section)
      item = section!(rev, String.to_integer(section))
      origin |> Map.delete("content") |> Map.put("section", item)
    else
      origin
    end
  end

  def section!(rev, n) when is_integer(n) and n > 0 do
    Enum.at(sections(rev["content"]), n - 1) || fail(:not_found)
  end

  def section!(_, _), do: fail(:invalid_section)

  # Stop at the first extra section. A proposal must be indexable before
  # someone is asked to review it, with the same limit as a direct capture.
  def section_texts(body) do
    parts = String.split(body, ~r/(?=^\#{1,6}[ \t]+)/m, trim: true, parts: @max_sections + 1)
    check(length(parts) <= @max_sections, :too_many_sections)
    parts
  end

  def sections(body) do
    body
    |> section_texts()
    |> Enum.with_index(1)
    |> Enum.map(fn {s, n} -> %{"number" => n, "text" => s, "digest" => digest(s)} end)
  end
end
