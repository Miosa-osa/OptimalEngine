defmodule OptimalEngine.Topology.NodeType do
  @moduledoc """
  Workspace-scoped Node Type records.

  A Node Type gives a Node durable meaning inside a workspace. Examples:
  project, person, product, operation, context. Workspaces can use the seeded
  standard types or add custom types without changing the core Node table.
  """

  alias OptimalEngine.Store
  alias OptimalEngine.Tenancy.Tenant

  @standard_node_types [
    {"entity", "Entity", "Business, organization, institution, or operating entity."},
    {"domain", "Domain", "An area of responsibility or expertise."},
    {"division", "Division", "Major operating branch inside an organization or workspace."},
    {"department", "Department", "Functional area inside an entity."},
    {"team", "Team", "Group of people or agents working together."},
    {"role", "Role", "Named responsibility or position held by a person or agent."},
    {"project", "Project", "Bounded initiative with a target outcome."},
    {"process", "Process", "Repeatable sequence of work with defined inputs and outputs."},
    {"task", "Task", "Assignable unit of work with a completion state."},
    {"operation", "Operation", "Ongoing process or business function."},
    {"learning", "Learning", "Knowledge acquisition or capability development."},
    {"person", "Person", "Individual human, agent, partner, customer, or stakeholder."},
    {"customer", "Customer", "Client account or customer organization receiving ongoing value."},
    {"product", "Product", "Product, platform, system, or offer."},
    {"partnership", "Partnership",
     "Collaboration, joint venture, or external working relationship."},
    {"context", "Context", "Reference context with a lifecycle and relationships."}
  ]

  @type t :: %__MODULE__{
          id: String.t(),
          tenant_id: String.t(),
          workspace_id: String.t(),
          slug: String.t(),
          name: String.t(),
          category: String.t(),
          description: String.t() | nil,
          metadata: map(),
          lifecycle_state: String.t(),
          created_by: String.t() | nil,
          created_at: String.t() | nil,
          updated_at: String.t() | nil
        }

  defstruct id: nil,
            tenant_id: Tenant.default_id(),
            workspace_id: "default",
            slug: nil,
            name: nil,
            category: "custom",
            description: nil,
            metadata: %{},
            lifecycle_state: "active",
            created_by: nil,
            created_at: nil,
            updated_at: nil

  @doc "Add missing standard definitions without changing local names, IDs or archived types."
  def ensure_standard(%{tenant_id: tenant, id: workspace}) do
    Store.transaction(fn txn ->
      Enum.reduce_while(@standard_node_types, {:ok, nil}, fn type, acc ->
        case insert_standard(txn, tenant, workspace, type) do
          {:ok, _} -> {:cont, acc}
          error -> {:halt, error}
        end
      end)
    end)
    |> case do
      {:ok, _} -> :ok
      error -> error
    end
  end

  @doc "Resolve an active type in the same transaction as its node. Only built-in types can be created implicitly."
  def resolve(txn, tenant, workspace, kind, requested \\ nil) do
    slug =
      case kind do
        "unit" -> "department"
        "org" -> "entity"
        other -> other
      end

    {column, value} = if is_nil(requested), do: {"slug", slug}, else: {"id", requested}

    sql =
      "SELECT id, lifecycle_state FROM node_types WHERE tenant_id=?1 AND workspace_id=?2 AND #{column}=?3"

    params = [tenant, workspace, value]

    case Store.txn_query(txn, sql, params) do
      {:ok, [[id, "active"]]} ->
        {:ok, id}

      {:ok, []} when is_nil(requested) ->
        with type when not is_nil(type) <- List.keyfind(@standard_node_types, slug, 0),
             {:ok, _} <- insert_standard(txn, tenant, workspace, type),
             {:ok, [[id, "active"]]} <- Store.txn_query(txn, sql, params) do
          {:ok, id}
        else
          {:error, _} = error -> error
          _ -> {:error, :unavailable_node_type}
        end

      {:ok, _} ->
        {:error, :unavailable_node_type}

      error ->
        error
    end
  end

  defp insert_standard(txn, tenant, workspace, {slug, name, description}) do
    Store.txn_execute(
      txn,
      """
      INSERT INTO node_types (id, tenant_id, workspace_id, slug, name, category, description)
      SELECT ?1, ?2, ?3, ?4, ?5, 'standard', ?6
      WHERE NOT EXISTS (SELECT 1 FROM workspaces WHERE id=?3 AND tenant_id<>?2)
      ON CONFLICT DO NOTHING
      """,
      ["#{workspace}:#{slug}", tenant, workspace, slug, name, description]
    )
  end

  @spec upsert(map()) :: {:ok, t()} | {:error, term()}
  def upsert(%{slug: slug, name: name} = attrs) when is_binary(slug) and is_binary(name) do
    tenant_id = Map.get(attrs, :tenant_id, Tenant.default_id())
    workspace_id = Map.get(attrs, :workspace_id, "default")
    id = Map.get(attrs, :id) || "#{workspace_id}:#{slug}"
    category = Map.get(attrs, :category, "custom")
    description = Map.get(attrs, :description)
    metadata = Map.get(attrs, :metadata, %{})
    lifecycle_state = Map.get(attrs, :lifecycle_state, "active")
    created_by = Map.get(attrs, :created_by)

    sql = """
    INSERT INTO node_types (
      id, tenant_id, workspace_id, slug, name, category, description,
      metadata, lifecycle_state, created_by
    ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)
    ON CONFLICT(id) DO UPDATE SET
      name = excluded.name,
      category = excluded.category,
      description = excluded.description,
      metadata = excluded.metadata,
      lifecycle_state = excluded.lifecycle_state,
      updated_at = datetime('now')
    WHERE node_types.tenant_id = excluded.tenant_id AND node_types.workspace_id = excluded.workspace_id
    """

    case Store.raw_execute(sql, [
           id,
           tenant_id,
           workspace_id,
           slug,
           name,
           category,
           description,
           Jason.encode!(metadata),
           lifecycle_state,
           created_by
         ]) do
      :ok ->
        get(id, tenant_id: tenant_id, workspace_id: workspace_id)

      other ->
        other
    end
  end

  @spec get(String.t(), keyword()) :: {:ok, t()} | {:error, :not_found}
  def get(id, opts \\ []) when is_binary(id) do
    tenant_id = Keyword.get(opts, :tenant_id, Tenant.default_id())
    workspace_id = Keyword.get(opts, :workspace_id)

    case Store.raw_query(
           "SELECT " <>
             select_columns() <>
             " FROM node_types WHERE id = ?1 AND tenant_id = ?2" <>
             workspace_clause(workspace_id, 3),
           scoped_params([id, tenant_id], workspace_id)
         ) do
      {:ok, [row]} -> {:ok, row_to_struct(row)}
      {:ok, []} -> {:error, :not_found}
      other -> other
    end
  end

  @spec get_by_slug(String.t(), keyword()) :: {:ok, t()} | {:error, :not_found}
  def get_by_slug(slug, opts \\ []) when is_binary(slug) do
    tenant_id = Keyword.get(opts, :tenant_id, Tenant.default_id())
    workspace_id = Keyword.get(opts, :workspace_id, "default")

    case Store.raw_query(
           "SELECT " <>
             select_columns() <>
             " FROM node_types WHERE slug = ?1 AND tenant_id = ?2 AND workspace_id = ?3",
           [slug, tenant_id, workspace_id]
         ) do
      {:ok, [row]} -> {:ok, row_to_struct(row)}
      {:ok, []} -> {:error, :not_found}
      other -> other
    end
  end

  @spec list(keyword()) :: {:ok, [t()]} | {:error, term()}
  def list(opts \\ []) do
    tenant_id = Keyword.get(opts, :tenant_id, Tenant.default_id())
    workspace_id = Keyword.get(opts, :workspace_id, "default")

    case Store.raw_query(
           "SELECT " <>
             select_columns() <>
             " FROM node_types WHERE tenant_id = ?1 AND workspace_id = ?2 ORDER BY slug",
           [tenant_id, workspace_id]
         ) do
      {:ok, rows} -> {:ok, Enum.map(rows, &row_to_struct/1)}
      other -> other
    end
  end

  defp select_columns do
    "id, tenant_id, workspace_id, slug, name, category, description, metadata, lifecycle_state, created_by, created_at, updated_at"
  end

  defp row_to_struct([
         id,
         tenant_id,
         workspace_id,
         slug,
         name,
         category,
         description,
         metadata,
         lifecycle_state,
         created_by,
         created_at,
         updated_at
       ]) do
    %__MODULE__{
      id: id,
      tenant_id: tenant_id,
      workspace_id: workspace_id,
      slug: slug,
      name: name,
      category: category,
      description: description,
      metadata: decode_json(metadata),
      lifecycle_state: lifecycle_state,
      created_by: created_by,
      created_at: created_at,
      updated_at: updated_at
    }
  end

  defp workspace_clause(nil, _position), do: ""
  defp workspace_clause(_workspace_id, position), do: " AND workspace_id = ?#{position}"

  defp scoped_params(params, nil), do: params
  defp scoped_params(params, workspace_id), do: params ++ [workspace_id]

  defp decode_json(nil), do: %{}
  defp decode_json(""), do: %{}

  defp decode_json(value) when is_binary(value) do
    case Jason.decode(value) do
      {:ok, decoded} when is_map(decoded) -> decoded
      _ -> %{}
    end
  end
end
