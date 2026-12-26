defmodule OptimalEngine.Conformance.StoreProofTest do
  use ExUnit.Case, async: true

  alias OptimalEngine.Conformance

  describe "the store reality proof" do
    @tag :tmp_dir
    test "a standalone check removes its temporary files and PostgreSQL schema", %{tmp_dir: tmp} do
      marker = Path.expand("proof-paths.json", tmp)

      path =
        write_script("""
        paths = [System.fetch_env!("STORE_PROOF_OUT"), System.get_env("OPTIMAL_POSTGRES_SCHEMA")]
        File.write!(#{inspect(marker)}, Jason.encode!(paths))
        IO.puts(Jason.encode!(%{"stores" => [], "catalog_coverage" => %{"complete" => true}, "summary" => %{"failed" => 0}}))
        """)

      # A CLI process has no running Engine to start the database driver for it.
      expr = """
      [check] = OptimalEngine.Conformance.StoreProof.check(#{inspect(path)})
      {:ok, _} = check.run.(nil, nil)
      """

      {output, status} =
        System.cmd("mix", ["run", "--no-start", "-e", expr], stderr_to_stdout: true)

      assert status == 0, String.slice(output, -500, 500)
      [report, schema] = marker |> File.read!() |> Jason.decode!()
      refute File.exists?(Path.dirname(report))

      if OptimalEngine.Store.selected?(OptimalEngine.Store.Postgres) do
        assert schema =~ ~r/^oe_store_proof_/

        assert {:ok, %Postgrex.Result{rows: []}} =
                 Postgrex.query(
                   OptimalEngine.Store.Postgres.Pool,
                   "SELECT 1 FROM pg_namespace WHERE nspname = $1",
                   [schema]
                 )
      end
    end

    test "a proof script that passes becomes one passing check" do
      path =
        write_script("""
        report = %{
          "stores" => [%{"store" => "relational", "status" => "pass", "evidence" => %{}}],
          "catalog_coverage" => %{"catalog_stores" => ["relational"], "proven_stores" => ["relational"], "complete" => true},
          "summary" => %{"stores" => 1, "passed" => 1, "failed" => 0, "providers" => 2, "providers_adapter_missing" => []}
        }

        File.write!(System.fetch_env!("STORE_PROOF_OUT"), Jason.encode!(report))
        IO.puts(Jason.encode!(report))
        """)

      report =
        Conformance.run(
          url: "http://stub.invalid",
          key: "stub-key",
          transport: OptimalEngine.Conformance.Transport.Stub,
          store_proof: path
        )

      check = Enum.find(report["checks"], &(&1["id"] == "stores.reality_proof"))

      assert check["status"] == "pass"
      assert check["evidence"]["stores"] == %{"relational" => "pass"}
      assert check["evidence"]["catalog_coverage"]["complete"] == true
    end

    # A proof that started with the development configuration would open the
    # HTTP API on port 4200, which a live Engine may be serving, and serve an
    # empty store on it when it is not. The check pins the environment instead.
    test "the proof runs with the API off, in the test environment, on its own store" do
      path =
        write_script("""
        env = System.get_env()
        problems =
          Enum.filter(
            [
              {"MIX_ENV", env["MIX_ENV"] == "test"},
              {"OPTIMAL_API_ENABLED", env["OPTIMAL_API_ENABLED"] == "false"},
              {"OPTIMAL_ENGINE_DB under the temp directory", String.starts_with?(env["OPTIMAL_ENGINE_DB"] || "", System.tmp_dir!())},
              {"OPTIMAL_ENGINE_ROOT under the temp directory", String.starts_with?(env["OPTIMAL_ENGINE_ROOT"] || "", System.tmp_dir!())},
              {"OPTIMAL_BACKUP_DIR set", is_binary(env["OPTIMAL_BACKUP_DIR"])},
              {"STORE_PROOF_OUT set", is_binary(env["STORE_PROOF_OUT"])}
            ],
            fn {_name, ok?} -> not ok? end
          )

        if problems == [] do
          IO.puts(Jason.encode!(%{"stores" => [], "catalog_coverage" => %{"complete" => true}, "summary" => %{"failed" => 0}}))
        else
          IO.puts("environment wrong: " <> inspect(Enum.map(problems, &elem(&1, 0))))
          System.halt(1)
        end
        """)

      report =
        Conformance.run(
          url: "http://stub.invalid",
          transport: OptimalEngine.Conformance.Transport.Stub,
          store_proof: path
        )

      check = Enum.find(report["checks"], &(&1["id"] == "stores.reality_proof"))
      assert check["status"] == "pass", inspect(check["evidence"])
    end

    test "a proof script that fails says which store failed" do
      path =
        write_script("""
        IO.puts(Jason.encode!(%{
          "stores" => [
            %{"store" => "relational", "status" => "pass", "evidence" => %{}},
            %{"store" => "secrets", "status" => "fail", "evidence" => %{"error" => "no credential store"}}
          ],
          "catalog_coverage" => %{"complete" => true},
          "summary" => %{"stores" => 2, "passed" => 1, "failed" => 1}
        }))
        System.halt(1)
        """)

      report =
        Conformance.run(
          url: "http://stub.invalid",
          key: "stub-key",
          transport: OptimalEngine.Conformance.Transport.Stub,
          store_proof: path
        )

      check = Enum.find(report["checks"], &(&1["id"] == "stores.reality_proof"))

      assert check["status"] == "fail"
      assert check["evidence"]["exit_status"] == 1
      assert [%{"store" => "secrets"}] = check["evidence"]["failing"]
    end

    test "a missing proof script is a failing check, not a skipped one" do
      report =
        Conformance.run(
          url: "http://stub.invalid",
          key: "stub-key",
          transport: OptimalEngine.Conformance.Transport.Stub,
          store_proof: "/nonexistent/proof.exs"
        )

      check = Enum.find(report["checks"], &(&1["id"] == "stores.reality_proof"))

      assert check["status"] == "fail"
      assert check["evidence"]["error"] == "no such file"
    end

    test "the check is left out when no proof is named" do
      report =
        Conformance.run(
          url: "http://stub.invalid",
          key: "stub-key",
          transport: OptimalEngine.Conformance.Transport.Stub
        )

      refute Enum.any?(report["checks"], &(&1["id"] == "stores.reality_proof"))
    end
  end

  defp write_script(contents) do
    path =
      Path.join(System.tmp_dir!(), "conformance-proof-#{System.unique_integer([:positive])}.exs")

    File.write!(path, contents)
    on_exit(fn -> File.rm(path) end)
    path
  end
end
