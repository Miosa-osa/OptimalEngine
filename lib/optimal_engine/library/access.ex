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
    :id,
    :kind,
    :grants
  ]
  defstruct @enforce_keys

  def from_conn(conn, params) do
    key = conn.assigns[:current_api_key]
    ws = conn.assigns[:workspace_id]
    tenant = conn.assigns[:current_tenant]
    visibility = params["visibility"] || "private"
    project = params["project"]
    actor = Actor.of(conn)
    permission = if conn.method == "GET", do: :read, else: :write

    with true <- key != nil || {:error, :key_required},
         true <-
           (is_binary(ws) and params["workspace"] == ws) || {:error, :explicit_workspace_required},
         true <-
           (OptimalEngine.Scope.serves?(ws) and WorkspaceAuthPlug.key_holds?(key, ws) and
              key.tenant_id == tenant) ||
             {:error, :forbidden},
         true <-
           (visibility in ["private", "team"] and valid_slug?(project)) || {:error, :invalid_scope},
         {:ok, %{tenant_id: ^tenant, status: :active, organization_id: org}} <- Workspace.get(ws),
         {:ok, %{tenant_id: ^tenant, status: :active}} <- Organization.get(org),
         true <- params["organization_id"] in [nil, org] || {:error, :forbidden},
         true <-
           not Enum.any?(
             ~w(labels security_labels classification partition partitions data_class),
             &Map.has_key?(params, &1)
           ) || {:error, :invalid_scope},
         true <- kind(key, tenant) != :unknown || {:error, :forbidden},
         true <- readable?(conn, key, ws) || {:error, :forbidden},
         true <-
           ACL.can?(actor, "optimal://#{ws}/library/#{project}", permission,
             tenant_id: tenant,
             absent: ACL.absent_policy()
           ) || {:error, :forbidden} do
      owner = if visibility == "team", do: "", else: actor
      id = CanonicalJSON.hash([tenant, org, ws, project, visibility, owner])

      {:ok,
       %__MODULE__{
         tenant: tenant,
         org: org,
         workspace: ws,
         project: project,
         actor: actor,
         visibility: visibility,
         owner: owner,
         classification: AuthorityPlug.data_class(ws),
         id: id,
         grants: key.scopes,
         kind: kind(key, tenant)
       }}
    else
      {:error, reason}
      when reason in [:key_required, :explicit_workspace_required, :invalid_scope, :forbidden] ->
        {:error, reason}

      _ ->
        {:error, :not_found}
    end
  end

  def valid_slug?(s),
    do: is_binary(s) and byte_size(s) in 1..96 and Regex.match?(~r/\A[a-z0-9]+(?:-[a-z0-9]+)*\z/, s)

  defp readable?(conn, key, ws) do
    labels = Reader.scope(conn).labels

    ("*" in key.scopes or "read" in key.scopes) and
      ("*" in labels or AuthorityPlug.data_class(ws) in labels)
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
