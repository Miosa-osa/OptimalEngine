defmodule Mix.Tasks.Optimal.IngestWorkspace do
  @shortdoc "Walk a workspace directory and ingest every signal file"

  @moduledoc """
  Walks a workspace directory laid out per the `sample-workspace/`
  convention and ingests every signal into the engine:

      <workspace>/
      ├── nodes/
      │   └── <node-slug>/
      │       ├── context.md
      │       ├── signal.md
      │       └── signals/YYYY-MM-DD-slug.md
      └── .wiki/
          └── <slug>.md

  For each `signals/*.md` file the task:

    1. Parses YAML frontmatter + markdown body.
    2. Derives the node from the file's directory path.
    3. Creates a signal row (`type='signal'`) in `contexts`.
    4. Extracts entities declared in the frontmatter `entities` list
       into the `entities` table.
    5. Writes an `ingest` event to the audit log.

  Wiki pages under `.wiki/` are written in the same transaction as projection pages.
  They are useful for browsing, but they are not canonical truth unless their
  contents re-enter the engine as source-backed Claims/Facts.

  ## Usage

      mix optimal.ingest_workspace sample-workspace/
      mix optimal.ingest_workspace ~/Desktop/my-engine --tenant sample
      mix optimal.ingest_workspace sample-workspace/ --workspace sample-q1
      mix optimal.ingest_workspace sample-workspace/ --reset
  """

  use Mix.Task

  alias Mix.Optimal.WorkspaceImport, as: Import
  alias OptimalEngine.Topology.Node
  alias OptimalEngine.Wiki.Page

  @kinds Enum.map(Node.kinds(), &Atom.to_string/1)

  @impl Mix.Task
  def run(args) do
    {opts, rest} =
      OptionParser.parse!(args, strict: [tenant: :string, workspace: :string, reset: :boolean])

    root =
      case rest do
        [dir] ->
          Path.expand(dir)

        _ ->
          Mix.raise(
            "Usage: mix optimal.ingest_workspace <path> [--tenant id] [--workspace id] [--reset]"
          )
      end

    unless File.dir?(root), do: Mix.raise("Not a directory: #{root}")
    dirs = entries(Path.join(root, "nodes")) |> Enum.filter(&File.dir?/1)
    nodes = Enum.map(dirs, &read_node/1)

    files =
      for dir <- dirs, path <- markdown_files(Path.join(dir, "signals")) do
        {fm, body} = read_markdown(path)
        {path, fm["node"] || Path.basename(dir), fm, body}
      end

    pages =
      for path <- markdown_files(Path.join(root, ".wiki")),
          Path.basename(path) != "SCHEMA.md",
          do: read_page(path)

    if nodes == [] and pages == [], do: Mix.raise("No nodes or wiki pages in #{root}")

    Mix.Task.run("app.start")

    {scope, entities} =
      Import.run!(opts, "workspace-ingest", nodes, pages, fn db ->
        {ids, count} =
          Enum.map_reduce(files, 0, fn file, count ->
            {id, n} = save_signal(db, file)
            {id, n + count}
          end)

        {count, ids}
      end)

    IO.puts("""

    Workspace ingested.
      root:        #{root}
      tenant:      #{scope.tenant}
      workspace:   #{scope.workspace}
      nodes:       #{length(nodes)}
      signals:     #{length(files)}
      entities:    #{entities}
      wiki pages:  #{length(pages)}
    """)
  end

  defp entries(path) do
    case File.ls(path) do
      {:ok, names} -> Enum.sort(names) |> Enum.map(&Path.join(path, &1))
      {:error, :enoent} -> []
      {:error, reason} -> Mix.raise("Cannot read #{path}: #{:file.format_error(reason)}")
    end
  end

  defp markdown_files(dir) do
    Enum.filter(entries(dir), &(Path.extname(&1) == ".md" and File.regular?(&1)))
  end

  defp read_node(dir) do
    slug = Path.basename(dir)
    file = Path.join(dir, "context.md")
    {fm, body} = if File.exists?(file), do: read_markdown(file), else: {%{}, ""}
    name = fm["name"] || fm["title"] || markdown_heading(body) || slug
    kind = fm["kind"] || markdown_identity(body, "Node type") || declared_type(fm["type"])
    parent = fm["parent"] || markdown_identity(body, "Parent")
    {slug, name, kind, parent, fm["style"] || "internal"}
  end

  defp declared_type("operational"), do: "operation"
  defp declared_type(kind) when kind in @kinds, do: kind
  defp declared_type(_), do: "context"

  # Keep a legacy path-only ID only if it already identifies this exact scoped file.
  defp signal_identity(db, path) do
    basename = Path.basename(path, ".md")
    legacy = "ws:#{String.slice(digest(path), 0, 12)}:#{basename}"
    scoped = "ws:#{digest(Jason.encode!([db.tenant, db.workspace, path]))}:#{basename}"

    case Import.query!(
           db,
           """
           SELECT id, metadata FROM contexts WHERE tenant_id=?1 AND workspace_id=?2 AND id IN (?3, ?4) AND path=?5
             AND json_extract(metadata, '$.tag')='workspace-ingest'
           """,
           [legacy, scoped, path]
         ) do
      [[id, metadata]] -> {id, Jason.decode!(metadata)}
      [] -> {scoped, %{"tag" => db.tag}}
      _ -> Mix.raise("Ambiguous signal identity for #{path}")
    end
  end

  defp digest(raw), do: :crypto.hash(:sha256, raw) |> Base.encode16(case: :lower)

  defp save_signal(db, {path, node, fm, body}) do
    {id, metadata} = signal_identity(db, path)
    uri = "optimal://nodes/#{node}/signals/#{Path.basename(path)}"
    {summary, overview} = derive_tiers(body)

    changed =
      Import.execute!(
        db,
        """
        INSERT INTO contexts (
          tenant_id, workspace_id, id, uri, type, path, title, l0_abstract, l1_overview,
          content, genre, mode, signal_type, format, structure, node,
          sn_ratio, entities, created_at, modified_at, metadata
        )
        VALUES (?1, ?2, ?3, ?4, 'signal', ?5, ?6, ?7, ?8, ?9, ?10, ?11,
          'inform', 'markdown', 'prose', ?12, ?13, '[]',
          COALESCE(?14, datetime('now')), datetime('now'), '{"tag":"workspace-ingest"}')
        ON CONFLICT(id) DO UPDATE SET
          content=excluded.content, title=excluded.title, l0_abstract=excluded.l0_abstract,
          l1_overview=excluded.l1_overview, node=excluded.node, genre=excluded.genre,
          mode=excluded.mode, sn_ratio=excluded.sn_ratio, modified_at=datetime('now')
        WHERE contexts.tenant_id=excluded.tenant_id AND contexts.workspace_id=excluded.workspace_id
          AND contexts.path=excluded.path AND json_extract(contexts.metadata,'$.tag')='workspace-ingest'
        """,
        [
          id,
          uri,
          path,
          fm["title"] || Path.basename(path, ".md"),
          summary,
          overview,
          body,
          fm["genre"] || "note",
          fm["mode"] || "linguistic",
          node,
          to_float(fm["sn_ratio"]) || 0.6,
          fm["authored_at"]
        ]
      )

    if changed != 1, do: Mix.raise("Signal belongs to another source")

    count = replace_entities(db, id, fm["entities"] || [], metadata)

    Import.execute!(
      db,
      """
      INSERT INTO events (tenant_id, workspace_id, principal, kind, target_uri, metadata)
      VALUES (?1, ?2, 'system:workspace-ingest', 'ingest', ?3, '{"source":"workspace"}')
      """,
      [uri]
    )

    {id, count}
  end

  defp replace_entities(db, id, entities, metadata) when is_list(entities) do
    declared = Enum.map(entities, &extract_entity/1) |> Map.new()
    previous = Map.get(metadata, "imported_entities", %{})

    for {name, type} <- previous, declared[name] != type do
      Import.execute!(
        db,
        """
        DELETE FROM entities WHERE tenant_id=?1 AND workspace_id=?2
          AND context_id=?3 AND name=?4 AND type=?5
        """,
        [id, name, type]
      )
    end

    # Only remove links this importer actually inserted. A name that
    # matched a pre-existing manual link stays under its original owner.
    owned =
      Map.filter(declared, fn {name, type} ->
        inserted =
          Import.execute!(
            db,
            """
            INSERT INTO entities (tenant_id, workspace_id, context_id, name, type)
            VALUES (?1, ?2, ?3, ?4, ?5) ON CONFLICT(context_id, name) DO NOTHING
            """,
            [id, name, type]
          )

        inserted == 1 or previous[name] == type
      end)

    if owned != previous do
      Import.execute!(
        db,
        """
        UPDATE contexts SET metadata=?4 WHERE tenant_id=?1 AND workspace_id=?2 AND id=?3
        """,
        [id, Jason.encode!(Map.put(metadata, "imported_entities", owned))]
      )
    end

    map_size(owned)
  end

  defp replace_entities(_, id, _, _), do: Mix.raise("Expected a list of entities in #{id}")

  defp extract_entity(%{"name" => n} = entity) when is_binary(n) and n != "" do
    case entity["type"] || "concept" do
      type when is_binary(type) and type != "" -> {n, type}
      _ -> Mix.raise("Invalid entity type")
    end
  end

  defp extract_entity(n) when is_binary(n) and n != "", do: {n, "concept"}
  defp extract_entity(_), do: Mix.raise("Invalid entity declaration")

  defp read_page(path) do
    {fm, body} = read_markdown(path)

    %Page{
      slug: fm["slug"] || Path.basename(path, ".md"),
      audience: fm["audience"] || "default",
      version: to_int(fm["version"]) || 1,
      frontmatter: fm,
      body: body,
      last_curated: fm["last_curated"] || DateTime.to_iso8601(DateTime.utc_now()),
      curated_by: fm["curated_by"] || "workspace-ingest"
    }
  end

  defp read_markdown(path) do
    case File.read!(path) |> String.replace("\r\n", "\n") do
      "---\n" <> rest ->
        case String.split(rest, "\n---\n", parts: 2) do
          [yaml, body] ->
            case YamlElixir.read_from_string(yaml) do
              {:ok, fm} when is_map(fm) -> {fm, String.trim_leading(body)}
              _ -> Mix.raise("Invalid frontmatter in #{path}")
            end

          _ ->
            Mix.raise("Unterminated frontmatter in #{path}")
        end

      body ->
        {%{}, body}
    end
  end

  # The decomposer eventually produces proper L0 / L1 from the parsed
  # markdown; for ingest we just grab the first "## Summary" block for
  # L0 and the first N paragraphs for L1. Stand-in until the pipeline
  # runs over the ingested rows.
  defp derive_tiers(body) do
    summary =
      case Regex.run(~r/##\s+Summary\s*\n+(.+?)(?=\n##|\z)/s, body) do
        [_, s] -> String.trim(s)
        _ -> body |> String.split("\n\n") |> List.first() |> to_string() |> String.trim()
      end
      |> String.slice(0, 400)

    overview = String.slice(body, 0, 2000)

    {summary, overview}
  end

  defp markdown_heading(body) do
    case Regex.run(~r/^#\s+(.+)$/m, body) do
      [_, heading] -> String.trim(heading)
      _ -> nil
    end
  end

  defp markdown_identity(body, label) do
    pattern = ~r/^-\s+#{Regex.escape(label)}:\s+`?([^`\n]+)`?\s*$/mi

    case Regex.run(pattern, body) do
      [_, value] -> String.trim(value)
      _ -> nil
    end
  end

  defp to_float(nil), do: nil
  defp to_float(n) when is_number(n), do: n / 1

  defp to_float(s) when is_binary(s) do
    case Float.parse(s) do
      {f, _} -> f
      _ -> nil
    end
  end

  defp to_int(nil), do: nil
  defp to_int(n) when is_integer(n), do: n

  defp to_int(s) when is_binary(s) do
    case Integer.parse(s) do
      {n, _} -> n
      _ -> nil
    end
  end
end
