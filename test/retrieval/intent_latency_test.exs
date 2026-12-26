defmodule OptimalEngine.Retrieval.IntentLatencyTest do
  use ExUnit.Case, async: false

  alias OptimalEngine.Embed.Ollama
  alias OptimalEngine.Retrieval.IntentAnalyzer

  defmodule Provider do
    @behaviour Plug
    import Plug.Conn

    @impl true
    def init(opts), do: opts

    @impl true
    def call(conn, opts) do
      send(opts[:owner], {:called, conn.request_path, self()})

      if conn.request_path == opts[:block] do
        receive do
          :release -> :ok
        after
          4_000 -> :ok
        end
      end

      reply =
        case conn.request_path do
          "/api/tags" -> %{"models" => [%{"name" => "test"}]}
          "/api/generate" -> %{"response" => Jason.encode!(%{"expanded_query" => "expanded"})}
        end

      conn |> put_resp_content_type("application/json") |> send_resp(200, Jason.encode!(reply))
    end
  end

  setup context do
    old = Application.fetch_env!(:optimal_engine, :ollama)
    ref = make_ref()
    opts = [owner: self(), block: context[:block]]
    {:ok, _} = Plug.Cowboy.http(Provider, opts, ip: {127, 0, 0, 1}, port: 0, ref: ref)
    host = "http://127.0.0.1:#{:ranch.get_port(ref)}"

    on_exit(fn ->
      Application.put_env(:optimal_engine, :ollama, old)
      Plug.Cowboy.shutdown(ref)
    end)

    Application.put_env(:optimal_engine, :ollama, Keyword.merge(old, host: host, timeout_ms: 8_000))
  end

  test "a responsive model still supplies the expansion" do
    assert {:ok, %{expanded_query: "expanded"}} = IntentAnalyzer.analyze("delivery")
    assert_received {:called, "/api/generate", _}
  end

  @tag block: "/api/tags"
  test "a slow availability check falls back without generating" do
    assert_fallback_for_blocked("/api/tags")
    refute_received {:called, "/api/generate", _}
  end

  @tag block: "/api/generate"
  test "a slow generation also falls back" do
    assert_fallback_for_blocked("/api/generate")
  end

  @tag block: "/api/tags"
  test "a short probe failure does not suppress a subsequent ordinary probe" do
    caller =
      Task.async(fn ->
        refute Ollama.available?(timeout_ms: 100)
        Ollama.available?()
      end)

    assert_receive {:called, "/api/tags", _}, 2_000
    assert_receive {:called, "/api/tags", provider}, 2_000
    send(provider, :release)
    assert Task.await(caller)
  end

  defp assert_fallback_for_blocked(path) do
    caller = Task.async(fn -> IntentAnalyzer.analyze("delivery") end)
    assert_receive {:called, ^path, _}, 2_000
    assert {:ok, {:ok, %{expanded_query: "delivery"}}} = Task.yield(caller, 2_000)
  end
end
