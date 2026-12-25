defmodule OptimalEngine.Wiki.StoreTest do
  use ExUnit.Case, async: false

  alias OptimalEngine.Wiki
  alias OptimalEngine.Wiki.{Page, Store}

  test "put/1 + latest/3 round-trip" do
    unique = System.unique_integer([:positive])

    page = %Page{
      tenant_id: "default",
      slug: "round-trip-#{unique}",
      audience: "default",
      version: 1,
      frontmatter: %{"slug" => "round-trip-#{unique}"},
      body: "## Summary\n\nContent {{cite: optimal://x}}.",
      last_curated: DateTime.utc_now() |> DateTime.to_iso8601(),
      curated_by: "test"
    }

    assert :ok = Store.put(page)
    assert {:ok, fetched} = Store.latest(page.tenant_id, page.slug, page.audience)
    assert fetched.slug == page.slug
    assert fetched.body == page.body
    assert fetched.version == 1
  end

  test "identical names and versions belong to independent workspaces" do
    slug = "private-#{System.unique_integer([:positive])}"

    page = %Page{
      tenant_id: "default",
      workspace_id: "a",
      slug: slug,
      audience: "default",
      version: 1,
      body: "first"
    }

    :ok = Store.put(page)
    other = %{page | workspace_id: "b", body: "second"}
    :ok = Store.record_curation_attempt(other)
    assert {:ok, %{frontmatter: fm}} = Store.latest("default", slug, "default", "a")
    refute Map.has_key?(fm, Store.attempt_key())
    assert :ok = Store.put(other)
    assert {:ok, %{body: "second"}} = Store.latest("default", slug, "default", "b")
    assert {:ok, %{body: "first"}} = Store.latest("default", slug, "default", "a")
  end

  test "curating a page and its citations succeeds or rolls back together in its workspace" do
    slug = "evidence-#{System.unique_integer([:positive])}"
    ws = "default:#{slug}"

    page = %Page{
      tenant_id: "default",
      workspace_id: ws,
      slug: slug,
      audience: "default",
      version: 1,
      body: "first"
    }

    :ok = Store.put(page)

    for {id, owner} <- [{slug, ws}, {"other-#{slug}", "default:other"}] do
      {:ok, _} =
        OptimalEngine.Store.raw_query(
          "INSERT INTO chunks (id, tenant_id, workspace_id, signal_id, scale, text) VALUES (?1, 'default', ?2, 's', 'document', 't')",
          [id, owner]
        )
    end

    cite = fn id -> %{chunk_id: id, text: "evidence", uri: "optimal://chunks/#{id}"} end
    assert {:ok, %{page: next}} = Wiki.curate_and_persist(page, [cite.(slug)], deterministic: true)

    for id <- ["absent-#{slug}", "other-#{slug}"] do
      assert {:error, _} =
               Wiki.curate_and_persist(next, [cite.(slug), cite.(id)], deterministic: true)

      assert {:ok, %{version: 2}} = Store.latest("default", slug, "default", ws)

      assert {:ok, [[^ws, ^slug]]} =
               OptimalEngine.Store.raw_query(
                 "SELECT workspace_id, chunk_id FROM citations WHERE wiki_slug=?1",
                 [slug]
               )
    end
  end

  test "list/1 returns latest per (slug, audience) pair" do
    suffix = System.unique_integer([:positive])

    page_v1 = %Page{
      tenant_id: "default",
      slug: "list-#{suffix}",
      audience: "default",
      version: 1,
      frontmatter: %{},
      body: "v1 body"
    }

    page_v2 = %{page_v1 | version: 2, body: "v2 body"}

    :ok = Store.put(page_v1)
    :ok = Store.put(page_v2)

    {:ok, pages} = Store.list("default")

    matching = Enum.filter(pages, &(&1.slug == "list-#{suffix}"))
    assert length(matching) == 1
    assert hd(matching).version == 2
    assert hd(matching).body == "v2 body"
  end

  test "put_citations/4 persists + clear_citations/3 removes" do
    suffix = System.unique_integer([:positive])
    slug = "cite-#{suffix}"
    tenant = "default"

    # Seed a chunk row so FK holds
    OptimalEngine.Store.raw_query(
      "INSERT OR IGNORE INTO chunks (id, tenant_id, signal_id, scale, text) VALUES (?1, ?2, 's', 'document', 't')",
      ["cite-chunk-#{suffix}", tenant]
    )

    assert :ok =
             Store.put_citations(tenant, slug, "default", [
               %{chunk_id: "cite-chunk-#{suffix}", text: "fact 1"}
             ])

    {:ok, [[count]]} =
      OptimalEngine.Store.raw_query(
        "SELECT COUNT(*) FROM citations WHERE wiki_slug = ?1",
        [slug]
      )

    assert count >= 1

    :ok = Store.clear_citations(tenant, slug, "default")

    {:ok, [[count_after]]} =
      OptimalEngine.Store.raw_query(
        "SELECT COUNT(*) FROM citations WHERE wiki_slug = ?1",
        [slug]
      )

    assert count_after == 0
  end

  test "curate_and_persist/3 drives the citations store 0 -> populated via the real curation flow" do
    suffix = System.unique_integer([:positive])
    slug = "curate-persist-#{suffix}"
    tenant = "default"
    chunk_id = "curate-chunk-#{suffix}"

    # Real Tier-2 chunk the citation will back-link to (FK target).
    OptimalEngine.Store.raw_query(
      "INSERT OR IGNORE INTO chunks (id, tenant_id, signal_id, scale, text) VALUES (?1, ?2, 's', 'document', 't')",
      [chunk_id, tenant]
    )

    # Store starts empty for this page.
    {:ok, [[before]]} =
      OptimalEngine.Store.raw_query(
        "SELECT COUNT(*) FROM citations WHERE wiki_slug = ?1",
        [slug]
      )

    assert before == 0

    page = %Page{
      tenant_id: tenant,
      slug: slug,
      audience: "default",
      version: 1,
      frontmatter: %{"slug" => slug},
      body: "## Summary\n\nExisting content.\n",
      last_curated: DateTime.utc_now() |> DateTime.to_iso8601(),
      curated_by: "seed"
    }

    :ok = Store.put(page)

    citations = [
      %{
        chunk_id: chunk_id,
        text: "The client signed the phase 2 retainer for $5k.",
        uri: "optimal://chunks/#{chunk_id}"
      }
    ]

    # Real public flow: curate (deterministic, no Ollama) + persist page + citations.
    assert {:ok, result} = Wiki.curate_and_persist(page, citations, deterministic: true)
    assert result.citations_persisted == 1
    assert result.page.version == 2
    assert result.page.body =~ "{{cite: optimal://chunks/#{chunk_id}}}"

    # The citations store went 0 -> 1 with correct shape + provenance.
    {:ok, rows} =
      OptimalEngine.Store.raw_query(
        "SELECT wiki_slug, wiki_audience, chunk_id, claim_hash FROM citations WHERE wiki_slug = ?1",
        [slug]
      )

    assert [[^slug, "default", ^chunk_id, claim_hash]] = rows
    assert is_binary(claim_hash) and claim_hash != ""

    # Provenance: citation chunk_id resolves to a real chunk row.
    {:ok, [[chunk_count]]} =
      OptimalEngine.Store.raw_query(
        "SELECT COUNT(*) FROM chunks WHERE id = ?1",
        [chunk_id]
      )

    assert chunk_count == 1
  end
end
