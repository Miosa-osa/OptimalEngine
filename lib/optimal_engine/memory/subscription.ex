defmodule OptimalEngine.Memory.Subscription do
  @moduledoc """
  Subscription describes what an agent (or human principal) wants pushed
  to them proactively. The Surfacer GenServer matches incoming events
  against active subscriptions and pushes envelopes through whatever
  channels the subscriber has configured (SSE or webhook).

  Scopes:
    * `:workspace` — anything in this workspace
    * `:node`      — only signals/pages anchored to a specific node
    * `:topic`     — entity-based (`scope_value` = entity name or wiki slug)
    * `:audience`  — only audience-aware variants for that audience

  Categories follow Engramme's "Questions in the Wild" taxonomy
  (March 2026), reframed for enterprise. Stored as a JSON list so the
  taxonomy can grow without a migration.
  """

  alias OptimalEngine.Authority.CanonicalJSON
  alias OptimalEngine.Store
  alias OptimalEngine.Tenancy.Tenant
  alias OptimalEngine.Workspace

  @columns "id, tenant_id, workspace_id, principal_id, scope, scope_value, categories, activity, status, created_at, metadata"
  @allowed_scopes [:workspace, :node, :topic, :audience]

  # Enterprise-relevant subset of Engramme's 18 categories.
  # Skipped: passwords, own_account_ids, household_objects, personal_task_knowledge.
  @categories [
    :recent_actions,
    :autobiographical_past,
    :contacts,
    :schedules,
    :ownership,
    :open_tasks,
    :tip_of_tongue,
    :professional_knowledge,
    :file_locations,
    :procedures,
    :event_locations,
    :factual,
    :contradictions,
    :unassigned
  ]

  @type scope :: :workspace | :node | :topic | :audience
  @type category :: atom()

  @type t :: %__MODULE__{
          id: String.t(),
          tenant_id: String.t(),
          workspace_id: String.t(),
          principal_id: String.t() | nil,
          scope: scope(),
          scope_value: String.t() | nil,
          categories: [category()],
          activity: String.t() | nil,
          status: :active | :paused,
          created_at: String.t() | nil,
          metadata: map()
        }

  defstruct id: nil,
            tenant_id: Tenant.default_id(),
            workspace_id: Workspace.default_id(),
            principal_id: nil,
            scope: :workspace,
            scope_value: nil,
            categories: [],
            activity: nil,
            status: :active,
            created_at: nil,
            metadata: %{}

  @doc "All categories the surfacer recognizes."
  @spec categories() :: [category()]
  def categories, do: @categories

  # ── CRUD ───────────────────────────────────────────────────────────────

  @doc """
  Creates a subscription. Required: `workspace_id`. All else optional.
  Default scope is `:workspace` (everything in the workspace surfaces);
  default categories are all of them.
  """
  @spec create(map()) :: {:ok, t()} | {:error, term()}
  def create(attrs) when is_map(attrs) do
    workspace_id = Map.get(attrs, :workspace_id, Workspace.default_id())
    tenant_id = Map.get_lazy(attrs, :tenant_id, fn -> Workspace.tenant_of(workspace_id) end)
    principal_id = Map.get(attrs, :principal_id)
    scope = Map.get(attrs, :scope, :workspace)
    scope_value = Map.get(attrs, :scope_value)
    categories = Map.get(attrs, :categories, @categories)
    activity = Map.get(attrs, :activity)
    metadata = Map.get(attrs, :metadata, %{})
    id = Map.get(attrs, :id) || derive_id(tenant_id, workspace_id, principal_id, scope, scope_value)

    cond do
      scope not in @allowed_scopes ->
        {:error, {:invalid_scope, scope}}

      scope != :workspace and not (is_binary(scope_value) and scope_value != "") ->
        {:error, :missing_scope_value}

      not (is_nil(scope_value) or is_binary(scope_value)) ->
        {:error, :invalid_scope_value}

      not Enum.all?(categories, &(&1 in @categories)) ->
        {:error, {:invalid_category, Enum.find(categories, &(&1 not in @categories))}}

      true ->
        sql = """
        INSERT INTO surfacing_subscriptions (
          id, tenant_id, workspace_id, principal_id, scope, scope_value,
          categories, activity, status, metadata
        ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, 'active', ?9)
        ON CONFLICT(id) DO UPDATE SET
          scope = excluded.scope,
          scope_value = excluded.scope_value,
          categories = excluded.categories,
          activity = excluded.activity,
          status = 'active',
          metadata = excluded.metadata,
          paused_at = NULL
        WHERE surfacing_subscriptions.tenant_id = excluded.tenant_id
          AND surfacing_subscriptions.workspace_id = excluded.workspace_id
          AND (surfacing_subscriptions.principal_id = excluded.principal_id
            OR (surfacing_subscriptions.principal_id IS NULL AND excluded.principal_id IS NULL))
        RETURNING #{@columns}
        """

        params = [
          id,
          tenant_id,
          workspace_id,
          principal_id,
          Atom.to_string(scope),
          scope_value,
          encode_categories(categories),
          activity,
          Jason.encode!(metadata)
        ]

        case Store.raw_query(sql, params) do
          {:ok, [row]} -> {:ok, row_to_struct(row)}
          {:ok, []} -> {:error, :scope_conflict}
          other -> other
        end
    end
  end

  @doc "Fetch one subscription by tenant and id, regardless of status."
  @spec get(String.t(), String.t()) :: {:ok, t()} | {:error, term()}
  def get(tenant_id, id) do
    sql = "SELECT #{@columns} FROM surfacing_subscriptions WHERE tenant_id = ?1 AND id = ?2"

    case Store.raw_query(sql, [tenant_id, id]) do
      {:ok, [row]} -> {:ok, row_to_struct(row)}
      {:ok, []} -> {:error, :not_found}
      other -> other
    end
  end

  @doc """
  Lists subscriptions in a tenant and workspace, newest first.
  A principal also sees shared subscriptions with no assigned owner.
  Status defaults to active, with paused and all available.
  """
  @spec list(keyword()) :: {:ok, [t()]} | {:error, term()}
  def list(opts \\ []) do
    {where, params} = filters(opts)
    limit = Keyword.get(opts, :limit, 50)
    offset = Keyword.get(opts, :offset, 0)
    n = length(params)

    select_rows(
      where <> " ORDER BY created_at DESC, id DESC LIMIT ?#{n + 1} OFFSET ?#{n + 2}",
      params ++ [limit, offset]
    )
  end

  @doc "Counts subscriptions using the same filters as list/1."
  @spec count(keyword()) :: {:ok, non_neg_integer()} | {:error, term()}
  def count(opts \\ []) do
    {where, params} = filters(opts)

    with {:ok, [[n]]} <-
           Store.raw_query("SELECT COUNT(*) FROM surfacing_subscriptions " <> where, params),
         do: {:ok, n}
  end

  @doc "All active subscribers eligible for an event in one workspace."
  @spec active_in(String.t(), String.t()) :: [t()]
  def active_in(tenant_id, workspace_id) do
    {where, params} = filters(tenant_id: tenant_id, workspace_id: workspace_id)

    case select_rows(where, params) do
      {:ok, subs} -> subs
      _ -> []
    end
  end

  defp filters(opts) do
    workspace = Keyword.get(opts, :workspace_id, Workspace.default_id())
    tenant = Keyword.get_lazy(opts, :tenant_id, fn -> Workspace.tenant_of(workspace) end)

    status =
      case Keyword.get(opts, :status, :active) do
        :all -> ""
        :active -> " AND status = 'active'"
        :paused -> " AND status = 'paused'"
      end

    where = "WHERE tenant_id = ?1 AND workspace_id = ?2" <> status

    case opts[:principal_id] do
      nil -> {where, [tenant, workspace]}
      id -> {where <> " AND (principal_id IS NULL OR principal_id = ?3)", [tenant, workspace, id]}
    end
  end

  defp select_rows(where, params) do
    with {:ok, rows} <-
           Store.raw_query("SELECT #{@columns} FROM surfacing_subscriptions " <> where, params),
         do: {:ok, Enum.map(rows, &row_to_struct/1)}
  end

  @doc "Pauses a subscription."
  def pause(sub),
    do:
      mutate(
        sub,
        "UPDATE surfacing_subscriptions SET status = 'paused', paused_at = datetime('now')"
      )

  @doc "Reactivates a paused subscription."
  def resume(sub),
    do: mutate(sub, "UPDATE surfacing_subscriptions SET status = 'active', paused_at = NULL")

  @doc "Deletes a subscription."
  def delete(sub), do: mutate(sub, "DELETE FROM surfacing_subscriptions")

  # HTTP callers pass the row they authorized. Scope the mutation itself in
  # case the subscription changed between the lookup and the write.
  defp mutate(%__MODULE__{} = sub, sql) do
    where = " WHERE tenant_id = ?1 AND workspace_id = ?2 AND id = ?3"
    args = [sub.tenant_id, sub.workspace_id, sub.id]

    {where, args} =
      if sub.principal_id,
        do: {where <> " AND principal_id = ?4", args ++ [sub.principal_id]},
        else: {where <> " AND principal_id IS NULL", args}

    case Store.raw_query(sql <> where <> " RETURNING id", args) do
      {:ok, [[_]]} -> :ok
      {:ok, []} -> {:error, :not_found}
      other -> other
    end
  end

  defp mutate(id, sql) when is_binary(id) do
    with {:ok, _} <- Store.raw_query(sql <> " WHERE id = ?1", [id]), do: :ok
  end

  # Opaque, URL-safe identifiers keep topic names and key ids out of stream URLs.
  defp derive_id(tenant, workspace, principal, scope, value) do
    "sub:" <> CanonicalJSON.hash([tenant, workspace, principal, Atom.to_string(scope), value])
  end

  defp encode_categories(cats) do
    cats |> Enum.map(&Atom.to_string/1) |> Jason.encode!()
  end

  defp decode_categories(json) do
    case Jason.decode(json) do
      {:ok, list} when is_list(list) -> Enum.flat_map(list, &known_atom(&1, @categories))
      _ -> []
    end
  end

  defp row_to_struct([
         id,
         tenant_id,
         workspace_id,
         principal_id,
         scope,
         scope_value,
         cats,
         activity,
         status,
         created_at,
         meta
       ]) do
    %__MODULE__{
      id: id,
      tenant_id: tenant_id,
      workspace_id: workspace_id,
      principal_id: principal_id,
      scope: known_atom(scope, @allowed_scopes, :workspace),
      scope_value: scope_value,
      categories: decode_categories(cats),
      activity: activity,
      status: known_atom(status, [:active, :paused], :paused),
      created_at: created_at,
      metadata: decode_json(meta)
    }
  end

  # A stored name becomes an atom only if it is one of the atoms the code knows;
  # `String.to_atom/1` on stored text would let a row mint atoms without limit.
  defp known_atom(name, known) when is_binary(name),
    do: Enum.filter(known, &(Atom.to_string(&1) == name))

  defp known_atom(_name, _known), do: []

  defp known_atom(name, known, default) do
    case known_atom(name, known) do
      [atom] -> atom
      [] -> default
    end
  end

  defp decode_json(nil), do: %{}
  defp decode_json(""), do: %{}

  defp decode_json(s) when is_binary(s) do
    case Jason.decode(s) do
      {:ok, m} when is_map(m) -> m
      _ -> %{}
    end
  end
end
