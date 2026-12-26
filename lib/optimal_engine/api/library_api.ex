defmodule OptimalEngine.API.LibraryAPI do
  @moduledoc false
  import Plug.Conn
  alias OptimalEngine.Library
  alias OptimalEngine.Library.Access

  def handle(conn, op) do
    input = if conn.method == "GET", do: conn.query_params, else: conn.body_params

    with {:ok, scope} <- Access.from_conn(conn, input, op),
         {:ok, result} <- Library.run(scope, op, input) do
      reply(conn, 200, result)
    else
      {:error, reason} when is_atom(reason) ->
        reply(conn, status(reason), %{error: reason})

      {:error, _} ->
        reply(conn, 503, %{error: "storage_unavailable"})
    end
  end

  defp status(:embedding_unavailable), do: 503
  defp status(:key_required), do: 401
  defp status(:not_found), do: 404
  defp status(:forbidden), do: 403

  defp status(reason) when reason in [:conflict, :request_conflict, :source_changed, :ambiguous],
    do: 409

  defp status(reason) when reason in [:integrity_error, :storage_failure, :signing_key_unavailable],
    do: 503

  defp status(_), do: 422

  defp reply(conn, status, body) do
    conn
    |> put_resp_header("cache-control", "private, no-store")
    |> put_resp_content_type("application/json")
    |> send_resp(status, Jason.encode!(body))
  end
end
