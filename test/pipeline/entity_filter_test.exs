defmodule OptimalEngine.Pipeline.EntityFilterTest do
  use ExUnit.Case, async: false

  import Plug.Test

  alias OptimalEngine.API.Router
  alias OptimalEngine.Context
  alias OptimalEngine.Insight.MemoryExtractor
  alias OptimalEngine.Pipeline.Classifier
  alias OptimalEngine.Pipeline.EntityFilter
  alias OptimalEngine.Store

  @opts Router.init([])

  describe "EntityFilter.valid_entity?/1" do
    test "rejects common English stop words and non-name sentence starters" do
      for word <- [
            "The",
            "First",
            "New",
            "Said",
            "All",
            "BUILD",
            "This",
            "That",
            "When",
            "Here",
            "There",
            "What",
            "Where",
            "Note",
            "Summary",
            "TODO",
            "Monday",
            "January",
            "The First",
            "2026",
            "ab",
            ""
          ] do
        refute EntityFilter.valid_entity?(word), "expected #{inspect(word)} to be rejected"
      end
    end

    test "accepts real person, organization, product, and project names" do
      for name <- [
            "Alice Smith",
            "Morgan Hayes",
            "Northwind Agency LLC",
            "Optimal Engine",
            "OptimalOS",
            "Stripe",
            "ACME",
            "alice@example.com",
            "Platform Launch"
          ] do
        assert EntityFilter.valid_entity?(name), "expected #{inspect(name)} to be accepted"
      end
    end
  end

  describe "EntityFilter.infer_type/2" do
    test "classifies organizations, products, projects, and people accurately instead of defaulting to person" do
      assert EntityFilter.infer_type("Northwind Agency LLC") == "organization"
      assert EntityFilter.infer_type("Acme Corp") == "organization"
      assert EntityFilter.infer_type("support@acme.com") == "organization"

      assert EntityFilter.infer_type("Optimal Engine") == "product"
      assert EntityFilter.infer_type("OptimalOS") == "product"
      assert EntityFilter.infer_type("ACME") == "product"

      assert EntityFilter.infer_type("Platform Launch") == "project"
      assert EntityFilter.infer_type("Ad Funnel") == "project"

      assert EntityFilter.infer_type("Alice Smith") == "person"
      assert EntityFilter.infer_type("alice@example.com") == "person"

      # Unknown single-word terms must not blindly default to "person"
      assert EntityFilter.infer_type("Northwind") != "person"
    end

    test "prefers known topology/canonical types when provided" do
      known = %{"northwind" => "organization", "morgan" => "person", "fieldnote" => "product"}
      assert EntityFilter.infer_type("Northwind", known) == "organization"
      assert EntityFilter.infer_type("Morgan", known) == "person"
      assert EntityFilter.infer_type("Fieldnote", known) == "product"
    end
  end

  describe "extraction and graph edge filtering" do
    test "Classifier.extract_entities drops stop words even when present in known_entities" do
      text =
        "The First New update Said All BUILD items for This That When Here with Northwind Agency LLC and Alice Smith."

      known = [
        "The",
        "First",
        "New",
        "Said",
        "All",
        "BUILD",
        "This",
        "That",
        "When",
        "Here",
        "Northwind Agency LLC",
        "Alice Smith"
      ]

      extracted = Classifier.extract_entities(text, known)
      assert "Northwind Agency LLC" in extracted
      assert "Alice Smith" in extracted

      for bad <- ["The", "First", "New", "Said", "All", "BUILD", "This", "That", "When", "Here"] do
        refute bad in extracted, "expected stopword #{bad} to be excluded"
      end
    end

    test "MemoryExtractor.extract_entities filters stop words from proper noun matches" do
      text =
        "First we reviewed New metrics. Said All teams joined Here when Alice Smith met Northwind Agency."

      extracted = MemoryExtractor.extract_entities(text)
      refute "First" in extracted
      refute "New" in extracted
      refute "Said" in extracted
      refute "All" in extracted
      refute "Here" in extracted
      assert "Alice Smith" in extracted
    end

    test "Store.insert_context filters stop-word entities and stores inferred types" do
      suffix = System.unique_integer([:positive])
      ws = "entity-type-ws-#{suffix}"
      id = "ent-ctx-#{suffix}"

      :ok =
        Store.insert_context(%Context{
          id: id,
          uri: "optimal://#{ws}/team/#{id}.md",
          type: :signal,
          title: "Entity Typing Test",
          content: "Northwind Agency LLC works on OptimalOS with Alice Smith.",
          node: "team",
          sn_ratio: 0.8,
          entities: ["The", "First", "BUILD", "Northwind Agency LLC", "OptimalOS", "Alice Smith"],
          created_at: DateTime.utc_now(),
          modified_at: DateTime.utc_now(),
          workspace_id: ws,
          tenant_id: "default"
        })

      {:ok, rows} =
        Store.raw_query(
          "SELECT name, type FROM entities WHERE context_id = ?1 ORDER BY name",
          [id]
        )

      by_name = Map.new(rows, fn [n, t] -> {n, t} end)
      refute Map.has_key?(by_name, "The")
      refute Map.has_key?(by_name, "First")
      refute Map.has_key?(by_name, "BUILD")

      assert by_name["Northwind Agency LLC"] == "organization"
      assert by_name["OptimalOS"] == "product"
      assert by_name["Alice Smith"] == "person"
    end

    test "Store.insert_context uses declared Topology Node kinds for single-word entities" do
      suffix = System.unique_integer([:positive])
      ws = "entity-node-kind-#{suffix}"
      id = "ent-nk-#{suffix}"
      node_name = "Northwind#{suffix}"

      {:ok, _} =
        Store.raw_query(
          "INSERT INTO nodes (id, tenant_id, slug, name, kind) VALUES (?1, 'default', ?2, ?3, 'organization')",
          ["node-#{suffix}", "northwind-#{suffix}", node_name]
        )

      :ok =
        Store.insert_context(%Context{
          id: id,
          uri: "optimal://#{ws}/team/#{id}.md",
          type: :signal,
          title: "Topology Kind Test",
          content: "Working with #{node_name}.",
          node: "team",
          sn_ratio: 0.8,
          entities: [node_name],
          created_at: DateTime.utc_now(),
          modified_at: DateTime.utc_now(),
          workspace_id: ws,
          tenant_id: "default"
        })

      {:ok, [[stored_type]]} =
        Store.raw_query(
          "SELECT type FROM entities WHERE context_id = ?1 AND name = ?2",
          [id, node_name]
        )

      assert stored_type == "organization"
    end

    test "GET /api/graph excludes legacy stop-word entities from summaries and shared_entity edges" do
      suffix = System.unique_integer([:positive])
      ws = "entity-graph-ws-#{suffix}"

      for n <- 1..2 do
        id = "eg-#{suffix}-#{n}"

        :ok =
          Store.insert_context(%Context{
            id: id,
            uri: "optimal://#{ws}/team/#{id}.md",
            type: :signal,
            title: "Doc #{n}",
            content: "Body #{n}",
            node: "team",
            sn_ratio: 0.7,
            entities: ["Northwind Agency LLC"],
            created_at: DateTime.utc_now(),
            modified_at: DateTime.utc_now(),
            workspace_id: ws,
            tenant_id: "default"
          })

        # Simulate legacy stop-word entity rows already sitting in the DB
        {:ok, _} =
          Store.raw_query(
            "INSERT OR IGNORE INTO entities (context_id, name, type, workspace_id, tenant_id) VALUES (?1, 'The', 'person', ?2, 'default')",
            [id, ws]
          )

        {:ok, _} =
          Store.raw_query(
            "INSERT OR IGNORE INTO entities (context_id, name, type, workspace_id, tenant_id) VALUES (?1, 'BUILD', 'person', ?2, 'default')",
            [id, ws]
          )
      end

      conn =
        conn(:get, "/api/graph?workspace=#{ws}")
        |> put_peer_data(%{address: {127, 0, 0, 1}, port: 0, ssl_cert: nil})
        |> Router.call(@opts)

      assert conn.status == 200
      body = Jason.decode!(conn.resp_body)

      entity_names = Enum.map(body["entities"], & &1["name"])
      refute "The" in entity_names
      refute "BUILD" in entity_names
      assert "Northwind Agency LLC" in entity_names

      for edge <- body["edges"] do
        if edge["relation"] == "shared_entity" do
          refute "The" in (edge["entities"] || [])
          refute "BUILD" in (edge["entities"] || [])
        end
      end
    end
  end
end
