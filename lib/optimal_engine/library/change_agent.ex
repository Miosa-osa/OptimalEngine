defmodule OptimalEngine.Library.ChangeAgent do
  @moduledoc """
  Plans a change under the submitting principal. A plan pins both its inputs
  and the destination. Only a separate human review operation can append it.
  Approval never selects the reference copy.
  """
  import OptimalEngine.Library.Repository
  alias OptimalEngine.Authority.CanonicalJSON
  alias OptimalEngine.Library.{Documents, Access}

  def propose(q, p) do
    parent = Documents.revision(q, p["parent_id"])
    doc = Documents.document(q, parent["document_id"])
    branch = text(p["branch"], 96) |> String.trim() |> String.normalize(:nfc)
    key = String.downcase(branch)

    check(
      key not in ["master", "source"] and not String.match?(key, ~r/[[:cntrl:]]/u),
      :invalid_branch
    )

    check(is_list(p["evidence"]) and length(p["evidence"]) in 1..32, :evidence_required)
    evidence = Enum.map(p["evidence"], &pin(q, &1))

    body =
      case {p["restore_id"], p["content"]} do
        {nil, content} ->
          text(content, 1_000_000)

        {rev, nil} ->
          old = Documents.revision(q, rev)

          check(
            old["document_id"] == doc["id"] and old["sequence"] < parent["sequence"],
            :invalid_restore
          )

          old["content"]

        _ ->
          fail(:invalid_restore)
      end

    check(body != parent["content"], :no_change)
    Documents.section_texts(body)

    data = %{
      "parent_id" => parent["revision_id"],
      "before_digest" => parent["digest"],
      "expected_reference" => text(p["expected_reference"]),
      "branch" => branch,
      "branch_key" => key,
      "content" => body,
      "after_digest" => digest(body),
      "trigger" => text(p["trigger"], 96),
      "reason" => text(p["reason"], 2048),
      "evidence" => evidence,
      "restore_id" => p["restore_id"],
      "effective_at" => timestamp(p["effective_at"], q.at),
      "run" => %{
        "id" => id("run"),
        "agent" => "Change Agent",
        "version" => 1,
        "delegated_by" => q.scope.actor,
        "tools" => ["read_revision", "pin_section", "compare", "propose"],
        "recorded_at" => q.at
      }
    }

    check_head(q, doc, data)
    proposal = id("prop")
    sha = CanonicalJSON.hash(data)

    execute(
      q,
      """
        INSERT INTO library_proposals (id,document_id,actor,payload,status,digest,created_at)
        VALUES (?1,?2,?3,?4,'pending',?5,?6)
      """,
      [proposal, doc["id"], q.scope.actor, Jason.encode!(data), sha, q.at]
    )

    receipt = %{
      "proposal_id" => proposal,
      "digest" => sha,
      "status" => "pending",
      "sequence" => q.seq
    }

    {doc["id"], Map.merge(receipt, summary(data)), receipt}
  end

  defp pin(q, %{"revision_id" => id, "section" => n}) do
    r = Documents.revision(q, id)
    sec = Documents.section!(r, n)

    %{
      "document_id" => r["document_id"],
      "revision_id" => id,
      "digest" => r["digest"],
      "section" => n,
      "section_digest" => sec["digest"]
    }
  end

  defp pin(_, _), do: fail(:invalid_evidence)

  defp summary(p),
    do:
      Map.take(
        p,
        ~w(parent_id before_digest after_digest branch trigger reason run evidence restore_id effective_at)
      )

  defp check_head(q, doc, p) do
    check(doc["reference_id"] == p["expected_reference"], :conflict)

    case rows(
           q,
           "SELECT id,branch FROM library_revisions WHERE document_id=?1 AND branch_key=?2 ORDER BY seq DESC LIMIT 1",
           [doc["id"], p["branch_key"]]
         ) do
      [] -> :ok
      [[id, branch]] -> check(id == p["parent_id"] and branch == p["branch"], :conflict)
    end
  end

  defp load(q, id) do
    [doc, payload, status, hash] =
      one(
        q,
        """
          SELECT p.document_id,p.payload,p.status,p.digest FROM library_proposals p
          JOIN library_documents d ON p.document_id=d.id WHERE d.space_id=?1 AND p.id=?2
        """,
        [q.space, text(id)]
      )

    data = Jason.decode!(payload)
    check(CanonicalJSON.hash(data) == hash, :integrity_error)
    {Documents.document(q, doc), data, %{"proposal_id" => id, "digest" => hash, "status" => status}}
  end

  def list(q, p) do
    status = p["status"] || "pending"
    check(status in ~w(pending approved rejected), :invalid_status)
    cursor = p["after"] || ""
    check(is_binary(cursor), :invalid_cursor)

    entries =
      rows(
        q,
        """
          SELECT p.id,p.status,p.document_id,d.title,p.actor,p.created_at,p.digest
          FROM library_proposals p JOIN library_documents d ON p.document_id=d.id
          WHERE d.space_id=?1 AND p.status=?2 AND p.id>?3 ORDER BY p.id LIMIT 51
        """,
        [q.space, status, cursor]
      )

    page =
      entries
      |> Enum.take(50)
      |> Enum.map(fn [id, state, doc, title, actor, at, hash] ->
        %{
          "proposal_id" => id,
          "document_id" => doc,
          "title" => title,
          "status" => state,
          "actor" => actor,
          "created_at" => at,
          "digest" => hash
        }
      end)

    %{"proposals" => page, "next" => if(length(entries) > 50, do: List.last(page)["proposal_id"])}
  end

  def preview(q, id) do
    {doc, data, receipt} = load(q, id)
    parent = Documents.revision(q, data["parent_id"])

    evidence =
      Enum.map(data["evidence"], fn item ->
        check(pin(q, item) == item, :integrity_error)
        section = Documents.section!(Documents.revision(q, item["revision_id"]), item["section"])
        Map.put(item, "text", section["text"])
      end)

    Map.merge(data, receipt)
    |> Map.merge(%{
      "document_id" => doc["id"],
      "reference_id" => doc["reference_id"],
      "evidence" => evidence,
      "diff" => diff(parent["content"], data["content"])
    })
  end

  # A bounded linear comparison, even when every line changed.
  defp diff(old, new) do
    left = String.split(old, "\n")
    right = String.split(new, "\n")
    first = common(left, right, 0)
    a = Enum.drop(left, first)
    b = Enum.drop(right, first)
    last = common(Enum.reverse(a), Enum.reverse(b), 0)

    [
      %{
        "from_line" => first + 1,
        "before" => Enum.take(a, length(a) - last),
        "after" => Enum.take(b, length(b) - last)
      }
    ]
  end

  defp common([h | a], [h | b], n), do: common(a, b, n + 1)
  defp common(_, _, n), do: n

  def review(q, p) do
    Access.human!(q.scope, "library:review")
    {doc, data, receipt} = load(q, p["proposal_id"])
    check(receipt["status"] == "pending" and receipt["digest"] == p["digest"], :conflict)

    {result, rev} =
      case p["decision"] do
        "approve" ->
          check_head(q, doc, data)
          parent = Documents.revision(q, data["parent_id"])

          check(
            parent["document_id"] == doc["id"] and parent["digest"] == data["before_digest"],
            :integrity_error
          )

          Enum.each(data["evidence"], fn item -> check(pin(q, item) == item, :integrity_error) end)
          id = id("rev")

          Documents.append(
            q,
            doc["id"],
            id,
            parent["revision_id"],
            data["branch"],
            data["content"],
            Map.merge(summary(data), Map.take(receipt, ["proposal_id", "digest"])),
            data["effective_at"]
          )

          {"approved", id}

        "reject" ->
          {"rejected", nil}

        _ ->
          fail(:invalid_decision)
      end

    check(
      execute(q, "UPDATE library_proposals SET status=?1 WHERE id=?2 AND status='pending'", [
        result,
        p["proposal_id"]
      ]) == 1,
      :conflict
    )

    response = Map.merge(receipt, %{"revision_id" => rev, "status" => result, "sequence" => q.seq})

    details =
      Map.merge(summary(data), response)
      |> Map.merge(%{"result" => result, "review_note" => if(p["note"], do: text(p["note"], 2048))})

    {doc["id"], details, response}
  end

  def reference(q, p) do
    Access.human!(q.scope, "library:review")
    rev = Documents.revision(q, p["revision_id"])
    doc = Documents.document(q, rev["document_id"])
    check(doc["reference_id"] == p["expected_reference"], :conflict)
    check(rev["revision_id"] != doc["reference_id"], :no_change)

    check(
      execute(
        q,
        "UPDATE library_documents SET reference_id=?1 WHERE id=?2 AND space_id=?3 AND reference_id=?4",
        [rev["revision_id"], doc["id"], q.space, doc["reference_id"]]
      ) == 1,
      :conflict
    )

    receipt = %{"id" => doc["id"], "reference_id" => rev["revision_id"], "sequence" => q.seq}

    {doc["id"],
     Map.merge(receipt, %{
       "previous_id" => doc["reference_id"],
       "reason" => text(p["reason"], 2048),
       "result" => "selected"
     }), receipt}
  end
end
