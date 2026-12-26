defmodule Mix.Tasks.Optimal.Seed do
  @shortdoc "Load a small demo dataset so the graph + RAG + wiki have something to show"

  @moduledoc """
  Seeds the engine with a realistic public demo workspace dataset: one
  organization, product, project, operations, research, package, and signal flow.

  Use this after a fresh `mix compile` to have something to look at when
  you run graph, RAG, wiki, or API commands against an empty engine.

  ## Usage

      mix optimal.seed                    — default ~20 signals
      mix optimal.seed --reset            — wipe demo rows first, re-seed
      mix optimal.seed --tenant sample      — target sample:default
      mix optimal.seed --tenant sample --workspace sample:ops

  ## What gets created

    * a workspace-like node tree using current semantic node IDs
    * ~20 signals spanning decisions, calls, plans, transcripts
    * ~30 extracted entities with type stamps (person, org, product,
      concept, operation) so the `/api/optimal/graph` co-occurrence
      query produces a navigable graph
    * 1 curated wiki page so `/api/wiki` has at least one example

  Each run appends new demo signals.
  Use `--reset` to replace only demo signals in the selected workspace.
  """

  use Mix.Task

  alias Mix.Optimal.WorkspaceImport, as: Import
  alias OptimalEngine.Wiki.Page

  @impl Mix.Task
  def run(args) do
    {opts, rest} =
      OptionParser.parse!(args, strict: [tenant: :string, workspace: :string, reset: :boolean])

    if rest != [], do: Mix.raise("Usage: mix optimal.seed [--tenant id] [--workspace id] [--reset]")
    Mix.Task.run("app.start")

    nodes = demo_nodes()
    signals = signal_fixtures()

    {scope, stats} =
      Import.run!(opts, "demo-seed", nodes, [wiki_page()], fn db ->
        records = Enum.map(signals, &seed_signal(db, &1))
        seed_cluster(db, records)
        {counts(db), Enum.map(records, & &1.id)}
      end)

    IO.puts("""

    Demo seed complete.
      tenant:          #{scope.tenant}
      workspace:       #{scope.workspace}
      nodes:           #{stats.nodes}
      signals:         #{stats.contexts}
      entities:        #{stats.entities}
      chunks:          #{stats.chunks}
      classifications: #{stats.classifications}
      intents:         #{stats.intents}
      clusters:        #{stats.clusters}
      events:          #{stats.events}
      wiki pages:      1
    """)
  end

  defp counts(db) do
    for table <- ~w(nodes contexts entities chunks classifications intents clusters events)a,
        into: %{} do
      [[n]] =
        Import.query!(db, "SELECT COUNT(*) FROM #{table} WHERE tenant_id=?1 AND workspace_id=?2")

      {table, n}
    end
  end

  defp demo_nodes do
    [
      {"entity-company", "Example Company", "entity", nil, "internal"},
      {"team", "Team", "team", "entity-company", "internal"},
      {"product-customer-portal", "Customer Portal", "product", "entity-company", "internal"},
      {"product-customer-portal-core", "Customer Portal Core", "project", "product-customer-portal",
       "internal"},
      {"product-customer-portal-services", "Customer Portal Services", "operation",
       "product-customer-portal", "internal"},
      {"product-customer-portal-investors", "Investor Materials", "context",
       "product-customer-portal", "internal"},
      {"project-platform-launch", "Platform Launch", "project", "product-customer-portal",
       "internal"},
      {"project-platform-launch-customer-portal", "Customer Portal Delivery", "project",
       "project-platform-launch", "external"},
      {"operation-delivery", "Delivery Operations", "operation", "entity-company", "internal"},
      {"operation-revenue", "Revenue Operations", "operation", "entity-company", "internal"},
      {"operation-weekly-review", "Weekly Review", "operation", "entity-company", "internal"},
      {"operation-weekly-review-beginner", "Beginner Review Track", "project",
       "operation-weekly-review", "internal"},
      {"operation-weekly-review-advanced", "Advanced Review Track", "project",
       "operation-weekly-review", "internal"},
      {"learning-research-library", "Research Library", "learning", "entity-company", "internal"},
      {"inbox", "Inbox", "context", nil, "internal"}
    ]
  end

  # This command is often run in separate BEAM instances. A process-local
  # counter would reuse a primary key in a later invocation.
  defp new_id(slug),
    do: "seed-#{slug}-#{Base.url_encode64(:crypto.strong_rand_bytes(16), padding: false)}"

  defp seed_signal(db, sig) do
    id = new_id(sig.slug)
    uri = "optimal://nodes/#{sig.node}/signals/#{sig.slug}.md"

    Import.execute!(
      db,
      """
      INSERT INTO contexts (
        tenant_id, workspace_id, id, uri, type, path, title, l0_abstract, l1_overview,
        content, genre, mode, signal_type, format, structure, node,
        sn_ratio, entities, created_at, modified_at, metadata
      )
      VALUES (?1, ?2, ?3, ?4, 'signal', ?4, ?5, ?6, ?6, ?7, ?8, 'linguistic',
              'inform', 'markdown', 'prose', ?9, 0.75, '[]',
              datetime('now'), datetime('now'), '{"tag":"demo-seed"}')
      """,
      [id, uri, sig.title, sig.abstract, sig.content, sig.genre, sig.node]
    )

    for {name, type} <- sig.entities do
      Import.execute!(
        db,
        """
        INSERT INTO entities (tenant_id, workspace_id, context_id, name, type)
        VALUES (?1, ?2, ?3, ?4, ?5) ON CONFLICT(context_id, name) DO NOTHING
        """,
        [id, name, type]
      )
    end

    doc = "#{id}:doc"
    section = "#{id}:sec:0"
    insert_chunk(db, id, doc, nil, "document", sig.content)
    insert_chunk(db, id, section, doc, "section", sig.content)

    sig.content
    |> String.split(~r/\.\s+/, trim: true)
    |> Enum.with_index()
    |> Enum.each(fn {text, i} ->
      insert_chunk(db, id, "#{id}:par:#{i}", section, "paragraph", text <> ".")
      insert_chunk(db, id, "#{id}:sen:#{i}", "#{id}:par:#{i}", "sentence", text <> ".")
    end)

    Import.execute!(
      db,
      """
      INSERT INTO classifications (tenant_id, workspace_id, chunk_id, mode, genre, signal_type, format, structure, sn_ratio, confidence)
      VALUES (?1, ?2, ?3, 'linguistic', ?4, 'inform', 'markdown', 'prose', 0.75, 0.85)
      """,
      [doc, sig.genre]
    )

    Import.execute!(
      db,
      """
      INSERT INTO intents (tenant_id, workspace_id, chunk_id, intent, confidence)
      VALUES (?1, ?2, ?3, ?4, 0.80)
      """,
      [doc, Atom.to_string(intent_for_genre(sig.genre))]
    )

    Import.execute!(
      db,
      """
      INSERT INTO events (tenant_id, workspace_id, principal, kind, target_uri, metadata)
      VALUES (?1, ?2, 'system:demo-seed', 'ingest', ?3, ?4)
      """,
      ["optimal://contexts/#{id}", Jason.encode!(%{genre: sig.genre, node: sig.node, tag: db.tag})]
    )

    Map.put(sig, :id, id)
  end

  defp insert_chunk(db, signal_id, chunk_id, parent_id, scale, text) do
    Import.execute!(
      db,
      """
      INSERT INTO chunks (tenant_id, workspace_id, id, signal_id, parent_id, scale, text, length_bytes)
      VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)
      """,
      [chunk_id, signal_id, parent_id, scale, text, byte_size(text)]
    )
  end

  defp seed_cluster(db, signals) do
    members = Enum.filter(signals, &String.contains?(&1.content, "customer portal"))

    if members != [] do
      id = new_id("cluster-customer-portal")

      Import.execute!(
        db,
        """
        INSERT INTO clusters (tenant_id, workspace_id, id, theme, intent_dominant, member_count)
        VALUES (?1, ?2, ?3, 'Customer Portal delivery + pricing', 'inform', ?4)
        """,
        [id, length(members)]
      )

      for sig <- members do
        Import.execute!(
          db,
          """
          INSERT INTO cluster_members (tenant_id, workspace_id, cluster_id, chunk_id, weight)
          VALUES (?1, ?2, ?3, ?4, 0.85)
          """,
          [id, "#{sig.id}:doc"]
        )
      end
    end
  end

  defp intent_for_genre("transcript"), do: :capture
  defp intent_for_genre("decision_log"), do: :decide
  defp intent_for_genre("plan"), do: :commit
  defp intent_for_genre("spec"), do: :commit
  defp intent_for_genre("note"), do: :inform
  defp intent_for_genre(_), do: :inform

  defp wiki_page do
    slug = "customer-portal-pricing-decision"

    %Page{
      slug: slug,
      audience: "default",
      version: 1,
      frontmatter: %{
        "slug" => slug,
        "title" => "Customer Portal pricing decision",
        "tag" => "demo-seed"
      },
      body: """
      ## Summary

      Customer Portal partner pricing set at $2K per seat for Q4 based on the
      customer call {{cite: optimal://nodes/operation-weekly-review/signals/customer-pricing-call.md}}.

      ## Related

      Partner closed the first customer portal deal {{cite: optimal://nodes/project-platform-launch/signals/first-customer-portal-close.md}}.
      """,
      last_curated: DateTime.utc_now() |> DateTime.to_iso8601(),
      curated_by: "deterministic:demo-seed"
    }
  end

  # ─── fixtures ───────────────────────────────────────────────────────────
  #
  # Generic Example-Corp demo dataset. Names are placeholders ("Alice",
  # "Bob", …) chosen so the seeder can ship with the public repo without
  # exposing any real person's correspondence. Swap them for your own
  # fixtures when you wire the engine into a real workspace.

  defp signal_fixtures do
    [
      %{
        slug: "customer-pricing-call",
        node: "operation-weekly-review",
        title: "Customer pricing call — Q4",
        genre: "transcript",
        abstract: "Customer wants $2K per seat pricing for the customer portal product.",
        content:
          "Customer lead called to discuss customer portal pricing for Q4. They want $2K per seat. Alice agreed to run the numbers with Bob before replying.",
        entities: [
          {"Alice", "person"},
          {"Bob", "person"},
          {"Customer Lead", "person"},
          {"Customer Portal Product", "product"},
          {"Customer Academy", "operation"}
        ]
      },
      %{
        slug: "first-customer-portal-close",
        node: "project-platform-launch",
        title: "First customer portal deal closed",
        genre: "note",
        abstract: "Partner closed first customer portal deal.",
        content:
          "Partner Dan closed the first customer portal deal with a Sacramento clinic network. Onboarding handoff to Eve; Alice CC'd for context.",
        entities: [
          {"Dan", "person"},
          {"Eve", "person"},
          {"Alice", "person"},
          {"Customer Portal Product", "product"},
          {"Partner Network", "org"}
        ]
      },
      %{
        slug: "platform-microvm-spec",
        node: "product-customer-portal",
        title: "Core platform — microVM isolation",
        genre: "spec",
        abstract: "Per-tenant microVM isolation on the core platform.",
        content:
          "Bob and Carol scoped per-tenant microVM isolation on the core compute plane. Each tenant gets an isolated VM; an in-VM daemon runs inside. Dan owns the proxy layer.",
        entities: [
          {"Bob", "person"},
          {"Carol", "person"},
          {"Dan", "person"},
          {"Core Platform", "product"},
          {"microVM", "concept"},
          {"in-VM daemon", "concept"}
        ]
      },
      %{
        slug: "services-sales-package",
        node: "product-customer-portal",
        title: "Managed services — sales enablement package",
        genre: "plan",
        abstract: "Send Bob the managed-services sales package by Thursday.",
        content:
          "Assemble the managed-services sales package for the partner network — ad scripts, walk-through videos, the offer stack — and hand off by Thursday. Dan provides conversion data.",
        entities: [
          {"Bob", "person"},
          {"Dan", "person"},
          {"Managed Services", "product"},
          {"Partner Network", "org"},
          {"Ad Scripts", "concept"}
        ]
      },
      %{
        slug: "media-stack-handoff",
        node: "learning-research-library",
        title: "Media stack build handoff",
        genre: "decision_log",
        abstract: "Media stack handed off after spec review.",
        content:
          "Decided: Carol takes the media-stack build now that Bob finished the spec review. Eve owns the launch series.",
        entities: [
          {"Carol", "person"},
          {"Bob", "person"},
          {"Eve", "person"},
          {"Media Stack", "product"}
        ]
      },
      %{
        slug: "academy-course-structure",
        node: "operation-weekly-review",
        title: "Academy course structure — beginner + advanced",
        genre: "plan",
        abstract: "Academy splits into beginner + advanced tracks with a premium tier on top.",
        content:
          "Academy structure confirmed: beginner track, advanced track, and a $10K premium tier on top. Alice co-teaches beginner; Bob handles advanced. Dan runs sales.",
        entities: [
          {"Alice", "person"},
          {"Bob", "person"},
          {"Dan", "person"},
          {"Customer Academy", "operation"}
        ]
      },
      %{
        slug: "services-invoice-1234",
        node: "operation-delivery",
        title: "Services division — invoice 1234",
        genre: "note",
        abstract: "Services invoice 1234 to the customer portal partner for October.",
        content:
          "Services Division invoiced the customer portal partner $8,500 for October agency services (invoice 1234). 30-day terms.",
        entities: [
          {"Services Division", "org"},
          {"Customer Portal Product", "product"}
        ]
      },
      %{
        slug: "platform-youtube-pilot",
        node: "product-customer-portal",
        title: "Platform YouTube channel — first pilot",
        genre: "plan",
        abstract: "Frank kicks off the platform YouTube channel with pilot episode.",
        content:
          "Frank is kicking off the platform YouTube channel; pilot episode on compute-layer design. Alice appears as guest.",
        entities: [
          {"Frank", "person"},
          {"Alice", "person"},
          {"Platform YouTube", "concept"}
        ]
      },
      %{
        slug: "technical-partnership",
        node: "product-customer-portal",
        title: "Bob — 50/50 technical partnership",
        genre: "decision_log",
        abstract: "Bob confirmed as 50/50 technical partner on the core platform.",
        content:
          "Decision: Bob is now 50/50 technical partner on the core platform. Licensing, infrastructure, middleware all report to him.",
        entities: [
          {"Bob", "person"},
          {"Alice", "person"},
          {"Core Platform", "product"}
        ]
      },
      %{
        slug: "advisor-consortium-call",
        node: "entity-company",
        title: "Advisor consortium call — strategy framing",
        genre: "transcript",
        abstract: "Advisor walked through the consortium pitch framing.",
        content:
          "Advisor Gina walked through the consortium pitch — strategy framing. Henry joined on recruitment. Alice to follow up with a brief.",
        entities: [
          {"Gina", "person"},
          {"Henry", "person"},
          {"Alice", "person"}
        ]
      },
      %{
        slug: "beginner-track-pilot",
        node: "operation-weekly-review-beginner",
        title: "Beginner track pilot — 12-week curriculum",
        genre: "plan",
        abstract: "Beginner track curriculum pilot ready; first cohort in two weeks.",
        content:
          "Beginner track curriculum locked: 12 weeks, 3 modules, weekly live session. Alice co-teaching with Ivan. Judy runs office hours. First cohort launches in two weeks; Dan will drive enrollment.",
        entities: [
          {"Alice", "person"},
          {"Ivan", "person"},
          {"Judy", "person"},
          {"Dan", "person"},
          {"Customer Academy", "operation"}
        ]
      },
      %{
        slug: "advanced-track-labs",
        node: "operation-weekly-review-advanced",
        title: "Advanced track — hands-on labs specification",
        genre: "spec",
        abstract: "Advanced track labs spec — 8 hands-on exercises covering the full pipeline.",
        content:
          "Advanced track labs: 8 exercises covering ingest → classify → embed → retrieve → curate. Bob authors the retrieval labs. Carol authors the embedding labs. Ivan covers the pipeline glue. Peer review by Alice before ship.",
        entities: [
          {"Bob", "person"},
          {"Carol", "person"},
          {"Ivan", "person"},
          {"Alice", "person"},
          {"Customer Academy", "operation"}
        ]
      },
      %{
        slug: "investor-deck-v2",
        node: "product-customer-portal-investors",
        title: "Investor deck v2 — revenue model update",
        genre: "plan",
        abstract: "Investor deck v2 updates the revenue model and adds partner traction slide.",
        content:
          "Investor deck v2: added partner traction slide (customer portal, 3 signed), revised revenue model (SaaS + services), tightened the ask to $8M Series A. Grace reviewed; Alice to present to Karl next week.",
        entities: [
          {"Grace", "person"},
          {"Alice", "person"},
          {"Karl", "person"},
          {"Investor Deck", "product"}
        ]
      },
      %{
        slug: "customer-portal-partner-onboarding",
        node: "project-platform-launch-customer-portal",
        title: "Customer Portal partner onboarding — runbook",
        genre: "spec",
        abstract: "Runbook for onboarding a new customer portal partner in under 10 days.",
        content:
          "Customer Portal onboarding runbook: day 1 kickoff, day 2-4 data mapping, day 5 staging deploy, day 7 pilot users, day 10 go-live. Dan is the accountable owner. Eve runs the technical handoff. Heidi handles legal.",
        entities: [
          {"Dan", "person"},
          {"Eve", "person"},
          {"Heidi", "person"},
          {"Customer Portal Product", "product"},
          {"Partner Network", "org"}
        ]
      },
      %{
        slug: "media-content-calendar",
        node: "learning-research-library",
        title: "Q1 media content calendar",
        genre: "plan",
        abstract: "Q1 media calendar — 12 episodes, 3 content pillars, weekly cadence.",
        content:
          "Q1 media calendar confirmed: 12 episodes across 3 pillars (platform deep-dives, customer stories, industry analysis). Carol produces, Eve edits, Frank hosts. Target is 2x subscriber growth by end of Q1.",
        entities: [
          {"Carol", "person"},
          {"Eve", "person"},
          {"Frank", "person"},
          {"Media Stack", "product"}
        ]
      },
      %{
        slug: "security-audit-followup",
        node: "product-customer-portal-core",
        title: "Security audit — remediation plan",
        genre: "decision_log",
        abstract: "Security audit closed with 3 mediums + 1 high; remediation plan shipped.",
        content:
          "Security audit results: 3 medium findings (session handling, input validation, rate limiting), 1 high finding (ACL propagation bug). Carol fixes the high this week. Bob owns the mediums across the sprint. Nina verifies before close-out.",
        entities: [
          {"Carol", "person"},
          {"Bob", "person"},
          {"Nina", "person"},
          {"Core Platform", "product"}
        ]
      },
      %{
        slug: "customer-success-q4-review",
        node: "operation-weekly-review",
        title: "Customer success Q4 review",
        genre: "note",
        abstract: "Q4 customer-success metrics — NPS 54, retention 91%, expansion 38%.",
        content:
          "Q4 customer success: NPS 54 (up from 47), retention 91% (flat), expansion revenue 38% (up from 29%). Judy drove the expansion number via quarterly health checks. Alice wants to double expansion next quarter.",
        entities: [
          {"Judy", "person"},
          {"Alice", "person"},
          {"Customer Academy", "operation"}
        ]
      },
      %{
        slug: "data-architecture-review",
        node: "product-customer-portal-core",
        title: "Data-architecture review — new signal types",
        genre: "spec",
        abstract:
          "Review of adding time-series + geo signal types to the data-architecture registry.",
        content:
          "Data-architecture review: adding time-series (IoT telemetry) and geo (polygon / trajectory) as first-class modalities. Carol designs the processor bindings. Bob extends the SQL schema. Ivan writes the tests. Target: ship in 2 sprints.",
        entities: [
          {"Carol", "person"},
          {"Bob", "person"},
          {"Ivan", "person"},
          {"DataArchitecture", "product"},
          {"time-series", "concept"},
          {"geo", "concept"}
        ]
      },
      %{
        slug: "partner-renewal-pipeline",
        node: "project-platform-launch",
        title: "Partner renewal pipeline — Q1",
        genre: "plan",
        abstract: "6 partner renewals in Q1 pipeline — 4 likely, 2 at risk.",
        content:
          "Q1 partner renewals: 6 in flight — 4 likely (Example Clinics, BetaHealth, CareLink, DentAI) and 2 at risk (EpicMed, FastScan). Dan runs point. Eve handles the technical uplift clauses. Heidi redlines contracts.",
        entities: [
          {"Dan", "person"},
          {"Eve", "person"},
          {"Heidi", "person"},
          {"Partner Network", "org"},
          {"Customer Portal Product", "product"}
        ]
      },
      %{
        slug: "office-hours-learnings",
        node: "operation-weekly-review-beginner",
        title: "Office hours — week 4 learnings",
        genre: "note",
        abstract: "Week 4 office hours feedback — two concept gaps identified.",
        content:
          "Office hours week 4: two consistent concept gaps — students struggle with chunk-level ACLs and the S/N ratio. Judy recommends an extra lecture on each. Alice agrees; update coming next week.",
        entities: [
          {"Judy", "person"},
          {"Alice", "person"},
          {"Customer Academy", "operation"},
          {"S/N ratio", "concept"}
        ]
      },
      %{
        slug: "vendor-selection-embeddings",
        node: "product-customer-portal-core",
        title: "Embedding vendor selection — decision",
        genre: "decision_log",
        abstract:
          "Decision: default to local nomic-embed-text + nomic-embed-vision, with optional cloud fallback.",
        content:
          "After the vendor review (local vs. cloud embedders, cost, latency, alignment), decided to default to local nomic-embed-text + nomic-embed-vision. Cloud fallback for enterprise tenants who opt in. Ivan implements the config switch. Carol verifies alignment across the two spaces.",
        entities: [
          {"Ivan", "person"},
          {"Carol", "person"},
          {"Core Platform", "product"},
          {"embeddings", "concept"}
        ]
      },
      %{
        slug: "compliance-soc2-scoping",
        node: "product-customer-portal",
        title: "SOC 2 scoping — Type II path",
        genre: "plan",
        abstract: "SOC 2 Type II scope defined; target audit window starts Q2.",
        content:
          "SOC 2 Type II scope: all tenant data processing + credential storage + audit log. Observation window starts Q2. Heidi owns policy drafts. Carol runs technical controls. Bob fixes the audit trail gaps.",
        entities: [
          {"Heidi", "person"},
          {"Carol", "person"},
          {"Bob", "person"},
          {"SOC 2", "concept"}
        ]
      },
      %{
        slug: "founder-weekly-notes",
        node: "entity-company",
        title: "Founder weekly — focus notes",
        genre: "note",
        abstract: "Weekly focus: close Series A, ship 3D graph, hire head of growth.",
        content:
          "Weekly focus: close Series A (Karl lead), ship 3D graph viewer, hire head of growth. Unblock Carol on the data-architecture review; unblock Dan on the two at-risk renewals. Skip the vendor call — delegate to Ivan.",
        entities: [
          {"Karl", "person"},
          {"Carol", "person"},
          {"Dan", "person"},
          {"Ivan", "person"}
        ]
      }
    ]
  end
end
