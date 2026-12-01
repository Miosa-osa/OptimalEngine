defmodule OptimalEngine.API.StorageAuditJobsTest do
  @moduledoc """
  The storage audit runs as a job with a status URL.

  `GET /api/stores/audit` ran the whole audit inside the request. On a store
  of several GB that took longer than the server's idle timeout, and the
  client got an empty reply after more than two minutes (OE-003, 2026-11-30).
  `POST /api/stores/audit/jobs` starts the audit and answers 202 at once with
  its status URL; the old route answers as before when the audit finishes
  within `wait` seconds, and 202 with the job when it does not.
  """

  use ExUnit.Case, async: false

  import ExUnit.CaptureLog
  import OptimalEngine.TestSupport.RetrievalFixtures, only: [get: 1, post: 2]

  alias OptimalEngine.StorageAudit.Jobs

  setup do
    previous = Application.get_env(:optimal_engine, :storage_audit_run)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:optimal_engine, :storage_audit_run, previous),
        else: Application.delete_env(:optimal_engine, :storage_audit_run)
    end)

    :ok
  end

  # An audit that runs until the test lets it answer (or ten seconds pass).
  defp held_audit do
    test_pid = self()

    Application.put_env(:optimal_engine, :storage_audit_run, fn ->
      send(test_pid, {:audit_running, self()})

      receive do
        :answer -> %{ok: true, checks: [], failures: 0}
      after
        10_000 -> %{ok: false, checks: [], failures: 1}
      end
    end)
  end

  defp body(conn), do: Jason.decode!(conn.resp_body)
  defp location(conn), do: conn |> Plug.Conn.get_resp_header("location") |> List.first()

  test "a started audit answers 202 with its status URL, and the URL has the result" do
    conn = post("/api/stores/audit/jobs", %{})
    assert conn.status == 202
    started = body(conn)
    assert started["kind"] == "storage_audit"
    assert started["state"] == "queued"
    assert location(conn) == "/api/stores/audit/jobs/" <> started["job_id"]
    assert started["status_url"] == location(conn)

    assert {:ok, %{status: "completed"}} = Jobs.await(started["job_id"], 120_000)

    done = get(location(conn))
    assert done.status == 200
    job = body(done)
    assert job["status"] == "completed"
    assert is_binary(job["finished_at"])
    assert is_boolean(job["result"]["ok"])
    names = Enum.map(job["result"]["checks"], & &1["name"])
    assert "sqlite_integrity" in names
    assert "foreign_keys" in names
    assert "vector_integrity" in names
  end

  test "a start while an audit runs returns that audit, and the old route does not wait past wait" do
    held_audit()

    first = post("/api/stores/audit/jobs", %{})
    assert first.status == 202
    assert_receive {:audit_running, audit}, 5_000
    id = body(first)["job_id"]

    again = post("/api/stores/audit/jobs", %{})
    assert again.status == 202
    assert body(again)["job_id"] == id
    assert body(again)["state"] == "already_running"

    # The old route joins the running audit and answers 202 with it at once.
    pending = get("/api/stores/audit?wait=0")
    assert pending.status == 202
    assert body(pending)["job_id"] == id
    assert body(pending)["status"] == "running"
    assert location(pending) == "/api/stores/audit/jobs/" <> id

    send(audit, :answer)
    assert {:ok, %{status: "completed", result: %{ok: true}}} = Jobs.await(id, 5_000)
    assert body(get("/api/stores/audit/jobs/" <> id))["status"] == "completed"
  end

  test "the old route answers the audit as before when it finishes within wait" do
    Application.put_env(:optimal_engine, :storage_audit_run, fn ->
      %{ok: false, checks: [%{name: "fts_parity", ok: false}], failures: 1}
    end)

    conn = get("/api/stores/audit?wait=5")
    assert conn.status == 503
    assert %{"ok" => false, "failures" => 1, "checks" => [%{"name" => "fts_parity"}]} = body(conn)
  end

  test "an audit that stops before it answers fails its job" do
    Application.put_env(:optimal_engine, :storage_audit_run, fn -> raise "audit broke" end)

    capture_log(fn ->
      {:ok, job, :started} = Jobs.start()
      send(self(), {:job, Jobs.await(job.job_id, 5_000)})
    end)

    assert_received {:job, {:ok, %{status: "failed", error: error}}}
    assert error =~ "the audit stopped"
    assert error =~ "audit broke"
  end

  test "an unknown job is 404" do
    conn = get("/api/stores/audit/jobs/audit_nosuchjob")
    assert conn.status == 404
    assert body(conn) == %{"error" => "job_not_found"}
  end
end
