defmodule OptimalEngine.Library.History do
  @moduledoc "Replay the visible reference at a recorded sequence without changing it."
  import OptimalEngine.Library.Repository
  alias OptimalEngine.Library.Documents

  def cutoff(q, p) do
    case p["as_of_sequence"] do
      nil ->
        [n] = one(q, "SELECT sequence FROM library_spaces WHERE id=?1", [q.space])
        n

      s ->
        cursor(s)
    end
  end

  def after_seq(p), do: cursor(p["after"] || "0")

  defp cursor(s) do
    check(is_binary(s) and Regex.match?(~r/\A[0-9]{1,18}\z/, s), :invalid_cursor)
    String.to_integer(s)
  end

  def show(q, id, p) do
    doc = Documents.document(q, id)
    cutoff = cutoff(q, p)
    after_seq = after_seq(p)

    ref =
      case rows(
             q,
             "SELECT response FROM library_events WHERE space_id=?1 AND document_id=?2 AND operation='reference' AND seq<=?3 ORDER BY seq DESC LIMIT 1",
             [q.space, id, cutoff]
           ) do
        [] -> doc["master_id"]
        [[payload]] -> Jason.decode!(payload)["reference_id"]
      end

    [created] =
      one(q, "SELECT seq FROM library_revisions WHERE document_id=?1 AND id=?2 AND seq<=?3", [
        id,
        doc["master_id"],
        cutoff
      ])

    all =
      rows(
        q,
        """
          SELECT id,seq,operation,actor,recorded_at,details FROM library_events
          WHERE space_id=?1 AND (document_id=?2 OR (operation='receive' AND seq=?5))
          AND seq>?3 AND seq<=?4 ORDER BY seq LIMIT 51
        """,
        [q.space, id, after_seq, cutoff, created]
      )

    events =
      all
      |> Enum.take(50)
      |> Enum.map(fn [event, seq, op, actor, at, details] ->
        %{
          "event_id" => event,
          "sequence" => seq,
          "operation" => op,
          "actor" => actor,
          "recorded_at" => at,
          "details" => Jason.decode!(details)
        }
      end)

    next = if length(all) > 50, do: List.last(events)["sequence"]

    revisions =
      rows(
        q,
        "SELECT id,parent_id,seq,branch,digest,actor,recorded_at,effective_at FROM library_revisions WHERE document_id=?1 AND seq>?2 AND seq<=?3 ORDER BY seq",
        [id, after_seq, next || cutoff]
      )
      |> Enum.map(fn [rev, parent, seq, branch, sha, actor, at, effective] ->
        %{
          "revision_id" => rev,
          "parent_id" => parent,
          "sequence" => seq,
          "branch" => branch,
          "digest" => sha,
          "actor" => actor,
          "recorded_at" => at,
          "effective_at" => effective
        }
      end)

    %{
      "document_id" => id,
      "master_id" => doc["master_id"],
      "reference_id" => ref,
      "as_of_sequence" => cutoff,
      "events" => events,
      "revisions" => revisions,
      "next" => next
    }
  end
end
