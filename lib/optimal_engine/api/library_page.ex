defmodule OptimalEngine.API.LibraryPage do
  @moduledoc """
  Loopback only. These three static files contain no credentials or user
  data. Requests for library data always take the complete API pipeline.
  """
  @behaviour Plug
  import Plug.Conn

  @assets %{
    "/library" => {"index.html", "text/html"},
    "/library/" => {"index.html", "text/html"},
    "/library/app.css" => {"app.css", "text/css"},
    "/library/app.js" => {"app.js", "text/javascript"}
  }
  @policy "default-src 'none'; base-uri 'none'; frame-ancestors 'none'; form-action 'none'; connect-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:"

  @impl true
  def init(opts), do: opts
  @impl true
  def call(%{method: "GET", request_path: path, remote_ip: ip, host: host} = conn, _)
      when is_map_key(@assets, path) and ip in [{127, 0, 0, 1}, {0, 0, 0, 0, 0, 0, 0, 1}] and
             host in ["127.0.0.1", "localhost", "::1", "[::1]"] do
    {file, mime} = Map.fetch!(@assets, path)

    conn =
      conn
      |> delete_resp_header("access-control-allow-origin")
      |> put_resp_header("content-security-policy", @policy)
      |> put_resp_header("cache-control", "no-store")
      |> put_resp_header("x-content-type-options", "nosniff")
      |> put_resp_header("cross-origin-resource-policy", "same-origin")
      |> put_resp_header("referrer-policy", "no-referrer")
      |> put_resp_header("x-frame-options", "DENY")
      |> put_resp_header("x-robots-tag", "noindex, nofollow")

    if conn.query_string == "" do
      asset = Application.app_dir(:optimal_engine, "priv/static/library/" <> file)
      conn |> put_resp_content_type(mime) |> send_file(200, asset) |> halt()
    else
      conn |> send_resp(400, "Open /library without parameters.") |> halt()
    end
  end

  def call(conn, _), do: conn
end
