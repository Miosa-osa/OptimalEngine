defmodule Mix.Tasks.Optimal.IngestWorkspaceTest do
  use ExUnit.Case, async: false

  alias OptimalEngine.Store

  @tag :tmp_dir
  test "reimporting a legacy file retains its ID and replaces only its declared links", %{
    tmp_dir: dir
  } do
    workspace = "legacy-#{Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)}"
    signals = Path.join(dir, "nodes/#{workspace}/signals")
    File.mkdir_p!(signals)
    file = Path.join(signals, "source.md")
    hash = :crypto.hash(:sha256, file) |> Base.encode16(case: :lower) |> String.slice(0, 12)
    id = "ws:#{hash}:source"

    assert :ok =
             Store.raw_execute(
               """
               INSERT INTO contexts (id, tenant_id, workspace_id, uri, path, type, content, metadata)
               VALUES (?1, 'default', ?2, 'optimal://old', ?3, 'signal', 'before', '{"tag":"workspace-ingest"}')
               """,
               [id, workspace, file]
             )

    assert :ok =
             Store.raw_execute(
               """
               INSERT INTO entities (tenant_id, workspace_id, context_id, name, type, capacity_hours)
               VALUES ('default', ?1, ?2, 'Manual', 'person', 17)
               """,
               [workspace, id]
             )

    for entity <- ~w(Original Updated Updated) do
      File.write!(file, "---\nentities: [#{entity}]\n---\nafter")
      Mix.Tasks.Optimal.IngestWorkspace.run([dir, "--workspace", workspace])
    end

    assert {:ok, [[^id, "Manual", 17.0], [^id, "Updated", 40.0]]} =
             Store.raw_query(
               """
               SELECT c.id, e.name, e.capacity_hours FROM contexts c LEFT JOIN entities e ON e.context_id=c.id
               WHERE c.workspace_id=?1 AND c.tenant_id='default' ORDER BY e.name
               """,
               [workspace]
             )
  end

  @tag :tmp_dir
  test "a rejected reset rolls back all writes, even when the error is in a later file", %{
    tmp_dir: dir
  } do
    workspace = "safe-#{System.unique_integer([:positive])}"
    signals = Path.join(dir, "nodes/desk/signals")
    File.mkdir_p!(signals)
    file = Path.join(signals, "first.md")
    File.write!(file, "before")
    args = [dir, "--workspace", workspace, "--reset"]
    Mix.Tasks.Optimal.IngestWorkspace.run(args)
    File.write!(file, "after")
    File.write!(Path.join(signals, "second.md"), "---\nentities: [unterminated\n---\n")

    assert_raise Mix.Error, fn -> Mix.Tasks.Optimal.IngestWorkspace.run(args) end

    assert {:ok, [["before"]]} =
             Store.raw_query(
               "SELECT content FROM contexts WHERE tenant_id='default' AND workspace_id=?1",
               [workspace]
             )
  end

  @tag :tmp_dir
  test "a tenant cannot target the registered default workspace even for a wiki-only import", %{
    tmp_dir: dir
  } do
    File.mkdir_p!(Path.join(dir, ".wiki"))
    File.write!(Path.join(dir, ".wiki/other.md"), "unrelated")

    assert_raise Mix.Error, fn ->
      Mix.Tasks.Optimal.IngestWorkspace.run([dir, "--tenant", "foreign", "--workspace", "default"])
    end
  end

  test "one folder in two workspaces keeps separate files and entity links after reset" do
    suffix = System.unique_integer([:positive])
    dir = Path.join(System.tmp_dir!(), "shared-import-#{suffix}")
    on_exit(fn -> File.rm_rf(dir) end)
    signals = Path.join(dir, "nodes/shared/signals")
    File.mkdir_p!(signals)
    file = Path.join(signals, "source.md")
    write = fn text -> File.write!(file, "---\nentities: [Dispatch]\n---\n#{text}") end

    scopes = [
      {"default", "desk-#{suffix}"},
      {"default", "peer-#{suffix}"},
      {"external-#{suffix}", "field-#{suffix}"}
    ]

    import_scope = fn {tenant, ws}, extra ->
      Mix.Tasks.Optimal.IngestWorkspace.run([dir, "--tenant", tenant, "--workspace", ws] ++ extra)
    end

    for {_, ws} = scope <- scopes do
      write.(ws)
      import_scope.(scope, [])
    end

    lookup = fn ->
      {:ok, rows} =
        Store.raw_query(
          """
          SELECT c.tenant_id, c.workspace_id, c.content, e.name FROM contexts c
          JOIN entities e ON c.id=e.context_id AND c.tenant_id=e.tenant_id AND c.workspace_id=e.workspace_id
          WHERE c.path=?1 ORDER BY c.workspace_id
          """,
          [file]
        )

      rows
    end

    expected = for {tenant, ws} <- scopes, do: [tenant, ws, ws, "Dispatch"]
    assert lookup.() == Enum.sort_by(expected, &Enum.at(&1, 1))
    write.("replacement")
    import_scope.(hd(scopes), ["--reset"])

    assert lookup.() ==
             List.replace_at(Enum.sort_by(expected, &Enum.at(&1, 1)), 0, [
               "default",
               "desk-#{suffix}",
               "replacement",
               "Dispatch"
             ])
  end

  test "the bootstrap workspace keeps the declared kinds and valid links on repeat import" do
    ws = "sample-#{System.unique_integer([:positive])}"

    for _ <- 1..2 do
      Mix.Tasks.Optimal.IngestWorkspace.run(["sample-workspace", "--workspace", ws])

      assert {:ok, rows} =
               Store.raw_query(
                 """
                 SELECT n.kind, t.slug FROM nodes n
                 LEFT JOIN node_types t ON n.node_type_id = t.id
                   AND n.workspace_id = t.workspace_id AND n.tenant_id = t.tenant_id
                   AND t.lifecycle_state = 'active'
                 WHERE n.workspace_id = ?1 ORDER BY n.kind
                 """,
                 [ws]
               )

      assert rows == Enum.map(~w(entity learning operation product project), &[&1, &1])
    end
  end

  test "ingests duplicate node slugs, entities, and wiki pages within workspace scope" do
    suffix = System.unique_integer([:positive])
    root = Path.join(System.tmp_dir!(), "ingest_workspace_scope_#{suffix}")
    workspace_a = "ingest-a-#{suffix}"
    workspace_b = "ingest-b-#{suffix}"

    on_exit(fn -> File.rm_rf(root) end)

    for {workspace, context} <- [
          {workspace_a, "---\nname: Shared Person\nkind: person\n---\n"},
          {workspace_b,
           "# Shared Person\n\n## Identity\n\n- Node type: `person`\n- Status: `active`\n"}
        ] do
      workspace_root = Path.join(root, workspace)
      signal_dir = Path.join([workspace_root, "nodes", "shared-person", "signals"])
      wiki_dir = Path.join(workspace_root, ".wiki")
      File.mkdir_p!(signal_dir)
      File.mkdir_p!(wiki_dir)

      File.write!(
        Path.join([workspace_root, "nodes", "shared-person", "context.md"]),
        context
      )

      File.write!(
        Path.join(signal_dir, "2026-07-12-update.md"),
        "---\ntitle: Scoped update\nentities:\n  - Shared Company\n---\n\nScoped signal.\n"
      )

      File.write!(
        Path.join(wiki_dir, "overview.md"),
        "---\nslug: overview-#{workspace}\n---\n\nScoped wiki.\n"
      )

      Mix.Task.reenable("optimal.ingest_workspace")

      Mix.Tasks.Optimal.IngestWorkspace.run([
        workspace_root,
        "--workspace",
        workspace
      ])
    end

    assert {:ok, [[2]]} =
             Store.raw_query(
               "SELECT COUNT(*) FROM nodes WHERE slug = 'shared-person' AND workspace_id IN (?1, ?2)",
               [workspace_a, workspace_b]
             )

    assert {:ok, [[2]]} =
             Store.raw_query(
               "SELECT COUNT(*) FROM nodes WHERE slug = 'shared-person' AND kind = 'person' AND workspace_id IN (?1, ?2)",
               [workspace_a, workspace_b]
             )

    assert {:ok, [[2]]} =
             Store.raw_query(
               "SELECT COUNT(*) FROM entities WHERE name = 'Shared Company' AND workspace_id IN (?1, ?2)",
               [workspace_a, workspace_b]
             )

    assert {:ok, [[2]]} =
             Store.raw_query(
               "SELECT COUNT(*) FROM wiki_pages WHERE workspace_id IN (?1, ?2) AND slug LIKE 'overview-%'",
               [workspace_a, workspace_b]
             )
  end
end
