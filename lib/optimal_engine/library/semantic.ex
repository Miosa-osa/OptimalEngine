defmodule OptimalEngine.Library.Semantic do
  @moduledoc """
  Opt-in section embeddings computed on this machine. Source writes and
  lexical search have no model dependency. Embedding work runs outside
  storage transactions, with access and input identity checked again on use.
  """
  alias OptimalEngine.Embed.Endpoint
  alias OptimalEngine.Library.{Access, Documents, Repository}
  alias OptimalEngine.Pipeline.Clusterer.Similarity
  import OptimalEngine.Library.Repository

  @model "nomic-embed-text"
  @projection "nomic-embed-text/768/prefix-v1"
  @batch 16
  @page 128
  @budget 8192

  defp port do
    case Integer.parse(System.get_env("OPTIMAL_LIBRARY_EMBED_PORT", "")) do
      {n, ""} when n in 1..65_535 -> n
      _ -> nil
    end
  end

  def status(q) do
    [total, indexed] =
      one(
        q,
        """
        SELECT count(s.id),count(e.section_id)
        FROM library_documents d JOIN library_sections s ON s.revision_id=d.reference_id
        LEFT JOIN library_embeddings e ON e.section_id=s.id AND e.model=?2
        WHERE d.space_id=?1
        """,
        [q.space, @projection]
      )

    %{
      "model" => @projection,
      "enabled" => not is_nil(port()),
      "sections" => total,
      "indexed" => indexed,
      "query_limit" => @budget
    }
  end

  def index(scope, p) do
    case Repository.read(scope, &prepare(&1, p)) do
      {:ok, {:replay, response}} ->
        {:ok, response}

      {:ok, {port, batch, more}} ->
        inputs =
          Enum.map(batch, fn {_, _, body} -> "search_document: " <> String.slice(body, 0, 6000) end)

        case local(port, inputs, 10_000) do
          {:ok, vectors} ->
            Repository.write(scope, "embed", p, &record(&1, p, batch, more, vectors))

          _ ->
            {:error, :embedding_unavailable}
        end

      error ->
        error
    end
  end

  defp prepare(q, p) do
    Access.human!(q.scope, "library:manage")

    case replay(q, "embed", p) do
      {:replay, _} = cached ->
        cached

      {:new, _, _} ->
        port = port() || fail(:embedding_disabled)
        revision = Documents.revision(q, p["revision_id"])
        from = Map.get(p, "after_section", 0)
        check(is_integer(from) and from in 0..1023, :invalid_cursor)
        parts = Documents.sections(revision["content"])

        batch =
          rows(
            q,
            "SELECT id,section_no,content FROM library_sections WHERE revision_id=?1 AND section_no>?2 ORDER BY section_no LIMIT #{@batch}",
            [revision["revision_id"], from]
          )

        check(batch != [], :not_found)

        pinned =
          Enum.map(batch, fn [id, n, content] ->
            check(Enum.at(parts, n - 1)["text"] == content, :integrity_error)
            {id, n, content}
          end)

        last = elem(List.last(pinned), 1)
        {port, pinned, if(last < length(parts), do: last)}
    end
  end

  defp record(q, p, batch, more, vectors) do
    Access.human!(q.scope, "library:manage")
    rev = Documents.revision(q, p["revision_id"])

    for {{id, n, content}, vector} <- Enum.zip(batch, vectors) do
      check(
        rows(q, "SELECT id,content FROM library_sections WHERE revision_id=?1 AND section_no=?2", [
          rev["revision_id"],
          n
        ]) == [[id, content]],
        :conflict
      )

      execute(
        q,
        """
        INSERT INTO library_embeddings(section_id,model,section_digest,embedding) VALUES(?1,?2,?3,?4)
        ON CONFLICT(section_id,model) DO UPDATE SET section_digest=excluded.section_digest,embedding=excluded.embedding
        """,
        [id, @projection, digest(content), encode(vector)]
      )
    end

    result = %{
      "revision_id" => rev["revision_id"],
      "model" => @projection,
      "sections" => length(batch),
      "next" => more,
      "sequence" => q.seq
    }

    {rev["document_id"], result, result}
  end

  defp local(port, inputs, timeout) do
    with {:ok, vectors} <- Endpoint.local_many(port, @model, inputs, timeout),
         true <-
           Enum.all?(vectors, fn v ->
             length(v) == 768 and Enum.all?(v, &(is_number(&1) and abs(&1) < 1.0e6)) and
               Enum.any?(v, &(&1 != 0))
           end) do
      {:ok, vectors}
    else
      _ -> {:error, :embedding_unavailable}
    end
  end

  defp encode(v), do: Base.encode64(for x <- v, into: <<>>, do: <<x::float-little-32>>)

  defp decode(v) do
    case Base.decode64(v) do
      {:ok, data} when byte_size(data) == 3072 ->
        vector = for <<x::float-little-32 <- data>>, do: x
        check(length(vector) == 768 and Enum.all?(vector, &(abs(&1) < 1.0e6)), :integrity_error)
        vector

      _ ->
        fail(:integrity_error)
    end
  end

  # Check scope before touching the model, and again in the snapshot that
  # resolves citations. A disabled or slow model cannot block text search.
  def query(_, %{"mode" => "lexical"}), do: {:ok, :lexical}

  def query(scope, %{"mode" => mode} = p) when mode in ["hybrid", "semantic"] do
    with {:ok, question} <- Repository.read(scope, fn _ -> text(p["q"], 512) end) do
      case port() do
        nil ->
          {:ok, {:fallback, "disabled"}}

        port ->
          case local(port, ["search_query: " <> question], 800) do
            {:ok, [v]} -> {:ok, {:vector, mode, v}}
            _ -> {:ok, {:fallback, "unavailable"}}
          end
      end
    end
  end

  def query(_, p),
    do: if(Map.has_key?(p, "mode"), do: {:error, :invalid_mode}, else: {:ok, :lexical})

  def rank(_q, _, lexical, :lexical, _), do: {lexical, %{"mode" => "lexical"}}

  def rank(_q, _, lexical, {:fallback, reason}, _),
    do: {lexical, %{"mode" => "lexical", "fallback" => reason}}

  def rank(q, current, lexical, {:vector, mode, v}, labels) do
    case top(q, current, v, 0, [], 0) do
      {:fallback, _} = f ->
        rank(q, current, lexical, f, labels)

      {ranked, count} ->
        dense =
          Enum.map(ranked, fn {_, id, sha} ->
            hit =
              one(
                q,
                """
                SELECT d.id,d.title,d.kind,r.id,r.digest,s.section_no,s.content,r.branch
                FROM library_sections s JOIN library_revisions r ON r.id=s.revision_id
                JOIN library_documents d ON d.id=r.document_id WHERE d.space_id=?1 AND s.id=?2
                """,
                [q.space, id]
              )

            check(digest(Enum.at(hit, 6)) == sha, :integrity_error)
            hit
          end)

        hits = if mode == "hybrid", do: fuse(lexical, dense, labels), else: dense
        {hits, %{"mode" => mode, "model" => @projection, "compared" => count}}
    end
  end

  # Fold a bounded number of vectors in stable order. Never present a scan
  # truncated at the budget as a complete semantic result.
  defp top(q, current, query, offset, best, count) do
    page =
      rows(
        q,
        """
        SELECT s.ordinal,s.id,e.section_digest,e.embedding FROM library_sections s
        JOIN library_embeddings e ON e.section_id=s.id AND e.model=?2
        JOIN library_revisions r ON r.id=s.revision_id JOIN library_documents d ON d.id=r.document_id
        WHERE d.space_id=?1 AND s.ordinal>?3 #{current} ORDER BY s.ordinal LIMIT #{@page}
        """,
        [q.space, @projection, offset]
      )

    cond do
      page == [] and count == 0 ->
        {:fallback, "not_indexed"}

      page == [] ->
        {best, count}

      count + length(page) > @budget ->
        {:fallback, "scope_too_large"}

      true ->
        candidates =
          for [_, id, sha, packed] <- page,
              score = Similarity.cosine(query, decode(packed)),
              score >= 0.75,
              do: {score, id, sha}

        sorted =
          Enum.sort_by(best ++ candidates, fn {score, id, _} -> {-score, id} end) |> Enum.take(10)

        top(q, current, query, hd(List.last(page)), sorted, count + length(page))
    end
  end

  # Reciprocal rank fusion compares positions rather than unrelated scores.
  defp fuse(lexical, dense, {words, aliases}) do
    # In a longer question, a single incidental word can swamp the best
    # semantic hit. Give identifiers and controlled aliases their full vote.
    {supported, tail} =
      if dense != [] and length(words) >= 3 and aliases == [] do
        Enum.split_with(lexical, fn [_, title, _, _, _, _, body, _] ->
          tokens =
            (title <> " " <> String.slice(body, 0, 6000))
            |> OptimalEngine.EntityRegistry.normalize()
            |> String.split()
            |> MapSet.new()

          matches = Enum.filter(words, &MapSet.member?(tokens, &1))
          length(matches) > 1 or Enum.any?(matches, &String.match?(&1, ~r/\d/u))
        end)
      else
        {lexical, []}
      end

    (rrf(supported, dense) ++ tail) |> Enum.uniq() |> Enum.take(10)
  end

  defp rrf(lexical, dense) do
    for hits <- [lexical, dense], {hit, rank} <- Enum.with_index(hits, 1), reduce: %{} do
      acc -> Map.update(acc, hit, 1 / (60 + rank), &(&1 + 1 / (60 + rank)))
    end
    |> Enum.sort_by(fn {hit, score} -> {-score, Enum.at(hit, 3), Enum.at(hit, 5)} end)
    |> Enum.take(10)
    |> Enum.map(&elem(&1, 0))
  end
end
