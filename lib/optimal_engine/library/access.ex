defmodule OptimalEngine.Library.Access do
  @moduledoc """
  Binds a library request to a verified key and an active, registered workspace.
  The API and the Authority plug have already checked operation and workspace
  grants. Private content is additionally separated by principal and project.
  """
  alias OptimalEngine.{Workspace, Organization}
  alias OptimalEngine.API.{Actor, AuthorityPlug, Reader, WorkspaceAuthPlug}
  alias OptimalEngine.Authority.CanonicalJSON
  alias OptimalEngine.Identity.{ACL, Principal}

  @enforce_keys [
    :tenant,
    :org,
    :workspace,
    :project,
    :visibility,
    :actor,
    :owner,
    :classification,
    :permission,
    :id,
    :kind,
    :grants
  ]
  defstruct @enforce_keys

  def from_conn(conn, params, op) do
    key = conn.assigns[:current_api_key]
    ws = conn.assigns[:workspace_id]
    tenant = conn.assigns[:current_tenant]
    visibility = params["visibility"] || "private"
    project = params["project"]
    actor = Actor.of(conn)

    permission =
      cond do
        op == :access -> :manage_access
        conn.method == "GET" -> :read
        true -> :write
      end

    with true <- key != nil || {:error, :key_required},
         true <-
           (is_binary(ws) and params["workspace"] == ws) || {:error, :explicit_workspace_required},
         true <-
           (OptimalEngine.Scope.serves?(ws) and WorkspaceAuthPlug.key_holds?(key, ws) and
              key.tenant_id == tenant) ||
             {:error, :forbidden},
         true <-
           (visibility in ["private", "team"] and valid_project?(op, project)) ||
             {:error, :invalid_scope},
         {:ok, %{tenant_id: ^tenant, status: :active, organization_id: org}} <- Workspace.get(ws),
         {:ok, %{tenant_id: ^tenant, status: :active}} <- Organization.get(org),
         true <- params["organization_id"] in [nil, org] || {:error, :forbidden},
         true <-
           not Enum.any?(
             ~w(labels security_labels classification partition partitions data_class),
             &Map.has_key?(params, &1)
           ) || {:error, :invalid_scope},
         kind = kind(key, tenant),
         true <- kind != :unknown || {:error, :forbidden},
         classification = AuthorityPlug.data_class(ws),
         true <- readable?(conn, key, classification) || {:error, :forbidden} do
      owner = if visibility == "team", do: "", else: actor
      id = CanonicalJSON.hash([tenant, org, ws, project, visibility, owner])

      {:ok,
       %__MODULE__{
         tenant: tenant,
         org: org,
         workspace: ws,
         project: project,
         actor: actor,
         permission: permission,
         visibility: visibility,
         owner: owner,
         classification: classification,
         id: id,
         grants: key.scopes,
         kind: kind
       }}
    else
      {:error, reason}
      when reason in [:key_required, :explicit_workspace_required, :invalid_scope, :forbidden] ->
        {:error, reason}

      _ ->
        {:error, :not_found}
    end
  end

  def uri(s), do: "optimal://#{s.workspace}/library/#{s.project}"

  # Resolve the project ACL inside the same transaction or snapshot used
  # for data. A failed grant lookup must not become an absent ACL.
  def authorize!(%{scope: %{permission: :manage_access} = s}) do
    OptimalEngine.Library.Repository.check(
      s.visibility == "private" and s.kind in [:key, :user] and
        ("admin" in s.grants or "*" in s.grants),
      :forbidden
    )
  end

  def authorize!(%{scope: s} = q) do
    OptimalEngine.Library.Repository.check(permitted?(q, s.permission), :forbidden)
  end

  def permissions(%{scope: s} = q) do
    grants =
      if s.kind == :user,
        do: ~w(write library:manage library:review library:publish),
        else: ["write"]

    if permitted?(q, :write) do
      ["read" | Enum.filter(grants, &("*" in s.grants or &1 in s.grants))]
    else
      ["read"]
    end
  end

  defp permitted?(%{scope: s} = q, permission) do
    alias OptimalEngine.Library.Repository

    entries =
      Repository.rows(
        q,
        "SELECT principal_id,group_id,permission FROM acls WHERE tenant_id=?1 AND resource_uri=?2",
        [s.tenant, uri(s)]
      )

    groups =
      if Enum.any?(entries, fn [_, g, _] -> is_binary(g) end) do
        Repository.rows(q, "SELECT group_id FROM principal_groups WHERE principal_id=?1", [s.actor])
        |> Enum.map(&hd/1)
      else
        []
      end

    # Every governed project requires an explicit grant, even on a personal
    # Engine whose legacy workspace resources allow an absent ACL.
    ACL.allowed_in_snapshot?(entries, s.actor, groups, permission, absent: :deny)
  end

  defp valid_project?(:projects, project), do: is_nil(project)
  defp valid_project?(_, project), do: valid_slug?(project)

  def valid_slug?(s),
    do: is_binary(s) and byte_size(s) in 1..96 and Regex.match?(~r/\A[a-z0-9]+(?:-[a-z0-9]+)*\z/, s)

  defp readable?(conn, key, classification) do
    labels = Reader.scope(conn).labels

    ("*" in key.scopes or "read" in key.scopes) and
      ("*" in labels or classification in labels)
  end

  defp kind(%{principal_id: nil}, _), do: :key

  defp kind(key, tenant) do
    case Principal.get(key.principal_id, tenant) do
      {:ok, %{kind: kind}} -> kind
      _ -> :unknown
    end
  end

  def human!(s, scope) do
    OptimalEngine.Library.Repository.check(
      s.kind == :user and ("*" in s.grants or scope in s.grants),
      :forbidden
    )
  end

  def describe(s),
    do: %{
      "tenant_id" => s.tenant,
      "organization_id" => s.org,
      "workspace_id" => s.workspace,
      "project" => s.project,
      "classification" => s.classification,
      "visibility" => s.visibility
    }
end
