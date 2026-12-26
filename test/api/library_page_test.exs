defmodule OptimalEngine.API.LibraryPageTest do
  use ExUnit.Case, async: false
  import Plug.Test
  import Plug.Conn
  alias OptimalEngine.API.Router

  defp request(path, opts \\ []) do
    conn = conn(:get, path)
    conn = %{conn | host: opts[:host] || "127.0.0.1", remote_ip: opts[:address] || {127, 0, 0, 1}}
    Router.call(conn, Router.init([]))
  end

  test "loopback serves a static, same-origin shell and still requires a key for library data" do
    old = Application.get_env(:optimal_engine, :auth, [])
    on_exit(fn -> Application.put_env(:optimal_engine, :auth, old) end)
    Application.put_env(:optimal_engine, :auth, Keyword.put(old, :auth_required, true))
    page = request("/library")
    assert page.status == 200
    assert page.resp_body =~ "Optimal Engine"
    assert page.resp_body =~ "/library/app.js"
    assert page.resp_body =~ "Find projects"
    assert [policy] = get_resp_header(page, "content-security-policy")

    for item <- [
          "default-src 'none'",
          "connect-src 'self'",
          "frame-ancestors 'none'",
          "form-action 'none'"
        ] do
      assert policy =~ item
    end

    assert get_resp_header(page, "cache-control") == ["no-store"]
    assert request("/library/app.js").status == 200
    assert request("/library/app.css", host: "localhost").status == 200
    assert request("/library", address: {192, 0, 2, 1}).status == 401
    assert request("/library", host: "unknown.example").status == 401
    assert request("/library/app.js/other").status == 401
    assert request("/library?key=invalid").status == 400
    assert request("/api/library/projects?workspace=default").status == 401
    assert request("/api/library/status?workspace=default&project=ops").status == 401
  end

  test "capabilities reflect the verified subject and workspace grants" do
    {:ok, ws} =
      OptimalEngine.Workspace.create(%{
        name: "Library page",
        slug: "lib-page-#{System.unique_integer([:positive])}"
      })

    reader = "user:#{ws.slug}"

    {:ok, _} =
      OptimalEngine.Identity.Principal.upsert(%{id: reader, kind: :user, display_name: "Reader"})

    :ok =
      OptimalEngine.Identity.ACL.grant(%{
        resource_uri: "optimal://#{ws.id}/library/ops",
        permission: :read,
        principal_id: reader,
        tenant_id: ws.tenant_id
      })

    {:ok, %{key: key}} =
      OptimalEngine.Auth.ApiKey.mint(%{
        name: "Page reader",
        principal_id: reader,
        scopes: ["read"],
        workspace_scope: [ws.id],
        tenant_id: ws.tenant_id,
        metadata: %{"allowed_security_labels" => ["internal"]}
      })

    c =
      conn(:get, "/api/library/status?workspace=#{ws.id}&project=ops")
      |> put_req_header("authorization", "Bearer " <> key)

    response = Router.call(c, Router.init([]))
    assert response.status == 200
    assert Jason.decode!(response.resp_body)["permissions"] == ["read"]
  end
end
