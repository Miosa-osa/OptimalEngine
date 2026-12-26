defmodule OptimalEngine.Wiki.Store do
  @moduledoc """
  Store helpers for Tier-3 wiki pages and their citations.

  Persistence lives in two Phase 1 tables:

    * `wiki_pages` — one row per `(tenant_id, workspace_id, slug, audience, version)`
    * `citations` — one row per `(tenant_id, workspace_id, wiki_slug, wiki_audience, chunk_id, claim_hash)`

  This module converts between the `%Page{}` struct and the row tuples,
  handles version bumps, and provides read helpers for the Curator + CLI.
  """

  alias OptimalEngine.Store
  alias OptimalEngine.Wiki.Page

  @doc "Upsert a page in its own workspace and notify readers only after commit."
  @spec put(Page.t(), [map()]) :: :ok | {:error, term()}
  def put(%Page{} = page, citations \\ []) when is_list(citations) do
    page = %{page | workspace_id: page.workspace_id || "default"}

    result =
      Store.transaction(fn txn ->
        with {:ok, _} <- write_page(txn, page), do: write_citations(txn, page, citations)
      end)

    with {:ok, _} <- result do
      notify_surfacer(page)
      :ok
    end
  end

  @doc "Stage a page in a bulk import. Notify readers only after the outer transaction commits."
  def write_page(txn, page) do
    sql = """
    INSERT INTO wiki_pages (tenant_id, workspace_id, slug, audience, version, frontmatter, body, last_curated, curated_by)
    VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, COALESCE(?8, datetime('now')), ?9)
    ON CONFLICT(tenant_id, workspace_id, slug, audience, version) DO UPDATE SET
      frontmatter = excluded.frontmatter, body = excluded.body,
      last_curated = excluded.last_curated, curated_by = excluded.curated_by
    """

    Store.txn_execute(txn, sql, [
      page.tenant_id,
      page.workspace_id,
      page.slug,
      page.audience,
      page.version,
      Jason.encode!(page.frontmatter || %{}),
      page.body,
      page.last_curated,
      page.curated_by
    ])
  end

  @attempt_key "curation_attempted_at"

  @doc "Frontmatter key holding the time of the last curation that changed nothing."
  @spec attempt_key() :: String.t()
  def attempt_key, do: @attempt_key

  @doc """
  Record a curation attempt that produced no new version (refused or failed)
  in the page's frontmatter, leaving `last_curated`, the body and the
  version alone. The scheduler does not retry the page until the next stale
  window. Writes the row directly: it is bookkeeping, not a page update, so
  it does not notify the Surfacer or the memory bridge.
  """
  @spec record_curation_attempt(Page.t()) :: :ok | {:error, term()}
  def record_curation_attempt(%Page{} = page) do
    frontmatter =
      (page.frontmatter || %{})
      |> Map.put(@attempt_key, DateTime.utc_now() |> DateTime.to_iso8601())
      |> Jason.encode!()

    sql = """
    UPDATE wiki_pages SET frontmatter = ?1
    WHERE tenant_id = ?2 AND slug = ?3 AND audience = ?4 AND version = ?5 AND workspace_id = ?6
    """

    case Store.raw_query(sql, [
           frontmatter,
           page.tenant_id,
           page.slug,
           page.audience,
           page.version,
           page.workspace_id || "default"
         ]) do
      {:ok, _} -> :ok
      other -> other
    end
  end

  @doc false
  def notify_surfacer(%Page{} = page) do
    workspace_id = Map.get(page, :workspace_id) || OptimalEngine.Workspace.default_id()
    body_preview = page.body |> to_string() |> String.slice(0, 500)

    OptimalEngine.Memory.Surfacer.notify_wiki_updated(
      workspace_id,
      page.slug,
      tenant_id: page.tenant_id,
      audience: page.audience || "default",
      body_preview: body_preview,
      entities: extract_entities(page.frontmatter)
    )

    maybe_extract_memories(page, workspace_id)
  rescue
    # Never let a Surfacer failure block a curator write — curation is
    # the load-bearing path; surfacing is opportunistic.
    e ->
      require Logger
      Logger.warning("[Wiki.Store] Surfacer notify failed: #{inspect(e)}")
  end

  # Phase 17.1/7 bridge — if `memory.extract_from_wiki: true` in workspace
  # config, fire WikiBridge.extract_from_wiki_page/2 in a detached task so
  # it cannot block the wiki write path.
  defp maybe_extract_memories(%Page{} = page, workspace_id) do
    require Logger
    alias OptimalEngine.Workspace.Config

    # Resolve the workspace slug for config lookup.  `workspace_id` here is
    # the raw value from the Page struct which may be an id or a slug; Config
    # accepts either form via get_section/2.
    mem_cfg = Config.get_section(workspace_id, :memory, %{extract_from_wiki: false})

    if Map.get(mem_cfg, :extract_from_wiki, false) do
      Task.start(fn ->
        opts = [
          workspace_id: workspace_id,
          tenant_id: page.tenant_id || "default"
        ]

        case OptimalEngine.Memory.WikiBridge.extract_from_wiki_page(page, opts) do
          {:ok, ids} when ids != [] ->
            Logger.info(
              "[Wiki.Store] WikiBridge extracted #{length(ids)} memories from #{page.slug}"
            )

          {:ok, _} ->
            :ok

          {:error, reason} ->
            Logger.warning(
              "[Wiki.Store] WikiBridge.extract_from_wiki_page failed: #{inspect(reason)}"
            )
        end
      end)
    end

    :ok
  rescue
    e ->
      require Logger
      Logger.warning("[Wiki.Store] maybe_extract_memories error: #{inspect(e)}")
      :ok
  end

  defp extract_entities(%{entities: ents}) when is_list(ents) do
    Enum.map(ents, fn
      %{name: n} -> n
      n when is_binary(n) -> n
      _ -> nil
    end)
    |> Enum.reject(&is_nil/1)
  end

  defp extract_entities(_), do: []

  @doc """
  Fetch the latest version of a page by `(tenant_id, slug, audience)`.

  Optional `workspace_id` (defaults to `"default"`) scopes the lookup
  to a single workspace's wiki — Phase 1.6 isolation.
  """
  @spec latest(String.t(), String.t(), String.t(), String.t()) ::
          {:ok, Page.t()} | {:error, :not_found}
  def latest(tenant_id, slug, audience \\ "default", workspace_id \\ "default") do
    sql = """
    SELECT tenant_id, workspace_id, slug, audience, version, frontmatter, body, last_curated, curated_by
    FROM wiki_pages
    WHERE tenant_id = ?1 AND workspace_id = ?2 AND slug = ?3 AND audience = ?4
    ORDER BY version DESC
    LIMIT 1
    """

    case Store.raw_query(sql, [tenant_id, workspace_id, slug, audience]) do
      {:ok, [row]} -> {:ok, row_to_page(row)}
      {:ok, []} -> {:error, :not_found}
      other -> other
    end
  end

  @latest """
  SELECT w.tenant_id, w.workspace_id, w.slug, w.audience, w.version, w.frontmatter, w.body, w.last_curated, w.curated_by
  FROM wiki_pages w
  JOIN (
    SELECT slug, audience, MAX(version) AS version
    FROM wiki_pages WHERE tenant_id = ?1 AND workspace_id = ?2 GROUP BY slug, audience
  ) latest USING (slug, audience, version)
  WHERE w.tenant_id = ?1 AND w.workspace_id = ?2
  """

  @doc "List the latest version of each slug and audience, with limit and offset."
  @spec list(String.t(), String.t(), keyword()) :: {:ok, [Page.t()]} | {:error, term()}
  def list(tenant_id, workspace_id \\ "default", opts \\ []) do
    limit = Keyword.get(opts, :limit, 50)
    offset = Keyword.get(opts, :offset, 0)

    pages(@latest <> " ORDER BY w.slug, w.audience LIMIT ?3 OFFSET ?4", [
      tenant_id,
      workspace_id,
      limit,
      offset
    ])
  end

  @doc false
  def older_than(tenant, workspace, days) do
    pages(
      @latest <>
        " AND datetime(w.last_curated) < datetime('now', ?3) ORDER BY w.last_curated, w.slug, w.audience",
      [tenant, workspace, "-#{days} days"]
    )
  end

  defp pages(sql, params) do
    with {:ok, rows} <- Store.raw_query(sql, params), do: {:ok, Enum.map(rows, &row_to_page/1)}
  end

  @doc "Count the distinct slug and audience pairs within a workspace."
  @spec count(String.t(), String.t()) :: {:ok, non_neg_integer()} | {:error, term()}
  def count(tenant_id, workspace_id \\ "default") do
    sql =
      "SELECT COUNT(*) FROM (SELECT 1 FROM wiki_pages WHERE tenant_id = ?1 AND workspace_id = ?2 GROUP BY slug, audience) pages"

    with {:ok, [[n]]} <- Store.raw_query(sql, [tenant_id, workspace_id]), do: {:ok, n}
  end

  @doc "Record citations atomically in the default workspace. Use put/2 when curating a page."
  def put_citations(tenant_id, slug, audience, citations) when is_list(citations) do
    page = %Page{tenant_id: tenant_id, slug: slug, audience: audience}
    with {:ok, _} <- Store.transaction(&write_citations(&1, page, citations)), do: :ok
  end

  # A merge can keep earlier text. Preserve the evidence and labels inherited
  # from earlier versions. A repeated citation should not add another link.
  defp write_citations(txn, page, citations) do
    sql = """
    INSERT INTO citations (tenant_id, workspace_id, wiki_slug, wiki_audience, chunk_id, claim_hash)
    SELECT ?1, ?2, ?3, ?4, ?5, ?6
    WHERE NOT EXISTS (
      SELECT 1 FROM citations WHERE tenant_id=?1 AND workspace_id=?2 AND wiki_slug=?3
      AND wiki_audience=?4 AND chunk_id=?5 AND claim_hash=?6
    )
    """

    Enum.reduce_while(citations, {:ok, 0}, fn citation, {:ok, n} ->
      chunk = citation[:chunk_id] || citation["chunk_id"]
      hash = citation[:claim_hash] || citation["claim_hash"] || derive_claim_hash(citation)
      params = [page.tenant_id, page.workspace_id, page.slug, page.audience, chunk, hash]

      with {:ok, [[1]]} <-
             Store.txn_query(
               txn,
               "SELECT 1 FROM chunks WHERE id=?1 AND tenant_id=?2 AND workspace_id=?3",
               [chunk, page.tenant_id, page.workspace_id]
             ),
           {:ok, count} <- Store.txn_execute(txn, sql, params) do
        {:cont, {:ok, n + count}}
      else
        {:ok, []} -> {:halt, {:error, :invalid_citation}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  @doc "Delete citations for a page in the default workspace."
  @spec clear_citations(String.t(), String.t(), String.t()) :: :ok | {:error, term()}
  def clear_citations(tenant_id, slug, audience) do
    sql =
      "DELETE FROM citations WHERE tenant_id=?1 AND workspace_id='default' AND wiki_slug=?2 AND wiki_audience=?3"

    with {:ok, _} <- Store.raw_query(sql, [tenant_id, slug, audience]), do: :ok
  end

  defp row_to_page([
         tenant_id,
         workspace_id,
         slug,
         audience,
         version,
         fm_json,
         body,
         last_curated,
         curated_by
       ]) do
    frontmatter =
      case Jason.decode(fm_json || "{}") do
        {:ok, m} -> m
        _ -> %{}
      end

    %Page{
      tenant_id: tenant_id,
      workspace_id: workspace_id,
      slug: slug,
      audience: audience,
      version: version,
      frontmatter: frontmatter,
      body: body,
      last_curated: last_curated,
      curated_by: curated_by
    }
  end

  defp derive_claim_hash(%{text: text}) when is_binary(text) do
    :crypto.hash(:sha256, text) |> Base.encode16(case: :lower) |> String.slice(0, 16)
  end

  defp derive_claim_hash(_), do: "unknown"
end
