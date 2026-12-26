defmodule OptimalEngine.Signal.TaxonomyGenreAlignmentTest do
  @moduledoc """
  OE-017: Capture and ingest genre alignment with the 143-genre OptimalOS
  taxonomy (`docs/taxonomy/genres.md`).

  Captures, frontmatter documents, connector pulls, and workspace edits default
  or infer valid canonical genres instead of raw `document`, `observation`, or
  `log` placeholders, while explicit caller-supplied genres remain backward
  compatible.
  """

  use ExUnit.Case, async: false
  import Plug.Test
  import Plug.Conn

  alias OptimalEngine.API.Router
  alias OptimalEngine.Connectors.Routing, as: ConnectorRouting
  alias OptimalEngine.Pipeline.{Classifier, Intake}
  alias OptimalEngine.Signal
  alias OptimalEngine.Signal.GenreRegistry
  alias OptimalEngine.Store

  @router_opts Router.init([])

  setup do
    n = System.unique_integer([:positive])
    workspace = "default:oe017-#{n}"
    %{workspace: workspace, n: n}
  end

  defp post_ingest(body) do
    conn(:post, "/api/ingest", Jason.encode!(body))
    |> put_req_header("content-type", "application/json")
    |> Router.call(@router_opts)
  end

  describe "canonical 143-genre taxonomy registry" do
    test "loads all 143 OptimalOS genres including readme" do
      assert GenreRegistry.count() == 143
      assert GenreRegistry.valid?("readme")
      assert {:ok, %{category: "technical"}} = GenreRegistry.fetch("readme")
    end

    test "canonicalize/2 maps raw document/observation/log placeholders to valid canonical genres" do
      assert GenreRegistry.placeholder?("document")
      assert GenreRegistry.placeholder?("observation")
      assert GenreRegistry.placeholder?("log")

      for raw <- ~w(document observation log file workspace-edit) do
        plain = GenreRegistry.canonicalize(raw, content: "Unstructured capture about latency.")
        assert plain == "note"
        assert GenreRegistry.valid?(plain)
      end

      assert GenreRegistry.canonicalize("document",
               title: "Q3 Revenue Report",
               content: "Revenue increased 18% across accounts."
             ) == "report"

      assert GenreRegistry.canonicalize("document",
               content:
                 "# Search Spec\n\n## Requirements\n- Fast\n\n## Acceptance Criteria\n- Tested"
             ) == "spec"

      assert GenreRegistry.canonicalize("log",
               content: "Decision: move search indexing to async queue."
             ) == "decision-log"

      assert GenreRegistry.canonicalize("chat", content: "hey can we review this?") == "message"
    end

    test "canonicalize/2 normalizes underscores and known aliases to canonical taxonomy genres" do
      assert GenreRegistry.canonicalize("decision_log") == "decision-log"
      assert GenreRegistry.canonicalize("status_report") == "status-report"
      assert GenreRegistry.canonicalize("meeting") == "transcript"
      assert GenreRegistry.canonicalize("memo") == "brief"

      assert GenreRegistry.canonicalize("memo",
               title: "Acme Deal Memo",
               content: "Enterprise contract terms for Acme."
             ) == "deal-memo"

      assert GenreRegistry.canonicalize("post") == "newsletter"
      assert GenreRegistry.canonicalize("form_submission") == "feedback-form"
      assert GenreRegistry.canonicalize("slides") == "outline"
      assert GenreRegistry.canonicalize("table") == "report"
      assert GenreRegistry.canonicalize("pr") == "pr-description"
      assert GenreRegistry.canonicalize("issue") == "ticket"

      for target <- Map.values(GenreRegistry.aliases()) do
        assert GenreRegistry.valid?(target), "alias target #{target} must be in GenreRegistry"
      end
    end

    test "canonicalize/2 preserves explicit custom genres by default" do
      assert GenreRegistry.canonicalize("custom-workflow-tag") == "custom-workflow-tag"

      assert GenreRegistry.canonicalize("custom-workflow-tag",
               content: "Plain note text",
               preserve_custom: false
             ) == "note"
    end
  end

  describe "frontmatter and capture classification" do
    test "frontmatter with raw document, observation, or log canonicalizes to taxonomy genres" do
      doc_md = """
      ---
      genre: document
      title: Q3 Revenue Report
      ---
      Quarterly recurring revenue reached $1.4M across enterprise accounts.
      """

      assert Classifier.classify(doc_md).genre == "report"

      obs_md = """
      ---
      genre: observation
      ---
      Observed that nightly index compaction finished in 42 seconds.
      """

      assert Classifier.classify(obs_md).genre == "note"

      log_md = """
      ---
      genre: log
      ---
      Decision: keep SQLite WAL mode enabled across desktop installs.
      """

      assert Classifier.classify(log_md).genre == "decision-log"
    end

    test "POST /api/ingest infers canonical taxonomy genres when genre is omitted or blank",
         ctx do
      cases = [
        {%{
           "workspace" => ctx.workspace,
           "text" => "Observed that the nightly batch finished cleanly with zero retries.",
           "write_files" => false
         }, "note"},
        {%{
           "workspace" => ctx.workspace,
           "genre" => "",
           "title" => "Q4 Revenue Report",
           "text" => "Quarterly revenue totaled $1.8M with 94% gross retention.",
           "write_files" => false
         }, "report"},
        {%{
           "workspace" => ctx.workspace,
           "title" => "Northwind Service Agreement",
           "text" => "This service agreement outlines deliverables and payment milestones.",
           "write_files" => false
         }, "contract"},
        {%{
           "workspace" => ctx.workspace,
           "title" => "Executive Strategy Memo",
           "text" => "We are aligning delivery capacity around three anchor accounts.",
           "write_files" => false
         }, "brief"},
        {%{
           "workspace" => ctx.workspace,
           "title" => "Example Agency Weekly Meeting",
           "text" => "Reviewed client onboarding timeline and open account renewals.",
           "write_files" => false
         }, "transcript"}
      ]

      for {payload, expected_genre} <- cases do
        conn = post_ingest(payload)
        assert conn.status == 200, conn.resp_body
        body = Jason.decode!(conn.resp_body)
        assert body["genre"] == expected_genre
        assert GenreRegistry.valid?(body["genre"])
      end
    end

    test "POST /api/ingest and Intake.process preserve explicit caller-supplied genres", ctx do
      explicit_canonical =
        post_ingest(%{
          "workspace" => ctx.workspace,
          "genre" => "invoice",
          "text" => "General text without invoice cues.",
          "write_files" => false
        })

      assert explicit_canonical.status == 200
      assert Jason.decode!(explicit_canonical.resp_body)["genre"] == "invoice"

      explicit_custom =
        post_ingest(%{
          "workspace" => ctx.workspace,
          "genre" => "custom-caller-genre",
          "text" => "Caller explicitly requested a custom genre label.",
          "write_files" => false
        })

      assert explicit_custom.status == 200
      assert Jason.decode!(explicit_custom.resp_body)["genre"] == "custom-caller-genre"

      {:ok, result} =
        Intake.process("Explicit intake override text.",
          workspace_id: ctx.workspace,
          genre: "custom-intake-genre",
          write_files: false
        )

      assert result.signal.genre == "custom-intake-genre"
    end
  end

  describe "connector intake genre alignment" do
    test "connector signals with raw document or meeting genres land as canonical taxonomy genres",
         ctx do
      notion_doc = %Signal{
        id: "sig_notion_#{ctx.n}",
        title: "Platform Launch Proposal",
        content: "Proposed deliverables and timeline for the Q4 platform launch.",
        path: "optimal://connectors/notion/page-#{ctx.n}",
        genre: "document",
        mode: :linguistic,
        entities: []
      }

      {:ok, notion_res} =
        ConnectorRouting.intake_signal("default", notion_doc, %{
          workspace_id: ctx.workspace,
          config: %{}
        })

      {:ok, [[notion_genre]]} =
        Store.raw_query("SELECT genre FROM contexts WHERE id = ?1", [notion_res.context_id])

      assert notion_genre == "proposal"
      assert GenreRegistry.valid?(notion_genre)

      fathom_meeting = %Signal{
        id: "sig_fathom_#{ctx.n}",
        title: "Customer Discovery Sync",
        content: "Alice: Thanks for joining.\nBob: Happy to share our workflow.\nAlice: Great.",
        path: "optimal://connectors/fathom/rec-#{ctx.n}",
        genre: "meeting",
        mode: :linguistic,
        entities: []
      }

      {:ok, fathom_res} =
        ConnectorRouting.intake_signal("default", fathom_meeting, %{
          workspace_id: ctx.workspace,
          config: %{}
        })

      {:ok, [[fathom_genre]]} =
        Store.raw_query("SELECT genre FROM contexts WHERE id = ?1", [fathom_res.context_id])

      assert fathom_genre == "transcript"
      assert GenreRegistry.valid?(fathom_genre)
    end
  end
end
