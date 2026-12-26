defmodule OptimalEngine.API.Reader do
  @moduledoc """
  The `OptimalEngine.ReadScope` of an HTTP request.

  A keyed caller reads with the grants in its verified key's metadata
  (`allowed_security_labels`, `allowed_partitions`), exactly where governed
  retrieval takes them from, and never from the request. A key with none
  reads only what carries no label and no partition. An anonymous local
  caller is the trusted operator: no scope, no filtering.

  The routes that dump rows (exports, conflicts) pass `ceiling: true`: besides
  its grants, a key without a `"*"` label grant is shown nothing above the
  Engine's own ceiling for what it hands out, `config :optimal_engine,
  :sync_serve_max_class` (default `confidential`), as a replication peer is.
  """

  alias OptimalEngine.Auth.ApiKey
  alias OptimalEngine.ReadScope
  alias OptimalEngine.Sync
  alias OptimalEngine.Sync.Gate

  @spec scope(Plug.Conn.t(), keyword()) :: ReadScope.t() | nil
  def scope(conn, opts \\ []) do
    case conn.assigns[:current_api_key] do
      %ApiKey{} = key ->
        ceiling = if opts[:ceiling], do: Gate.class_rank(Sync.serve_max_class())
        ReadScope.for_key(key, ceiling)

      _anonymous ->
        nil
    end
  end
end
