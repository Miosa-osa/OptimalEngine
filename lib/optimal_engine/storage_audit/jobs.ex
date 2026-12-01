defmodule OptimalEngine.StorageAudit.Jobs do
  @moduledoc """
  The storage audit (`OptimalEngine.StorageAudit.run/0`) as a job with a
  status URL.

  The audit reads the whole store. On a store of several GB the integrity
  check alone takes minutes, longer than an HTTP client or the server's idle
  timeout waits, and the client was left with an empty reply. A job runs the
  audit in a process of its own and keeps its result:

      POST /api/stores/audit/jobs      202, the job, `Location` its status URL
      GET  /api/stores/audit/jobs/:id  the job; `result` once it is done
      GET  /api/stores/audit           the audit as before when it finishes
                                       within `wait` seconds (default 60),
                                       else 202 with the job

  One audit runs at a time: a start while one runs returns that one
  (`"already_running"`). The last ten jobs are kept in memory. A restart
  forgets them: an audit only reads, and is run again.

  A job's `status` is `running`, `completed` (the audit ran; `result.ok` says
  whether every check passed) or `failed` (the audit process stopped before it
  answered; `error` says how).
  """

  use GenServer

  alias OptimalEngine.StorageAudit

  @keep 10

  @typedoc "A job as the API shows it."
  @type view :: %{
          job_id: String.t(),
          kind: String.t(),
          status: String.t(),
          started_at: String.t(),
          finished_at: String.t() | nil,
          status_url: String.t(),
          result: map() | nil,
          error: String.t() | nil
        }

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc """
  Starts an audit, or returns the one running: `{:ok, view, :started}` or
  `{:ok, view, :running}`.
  """
  @spec start() :: {:ok, view(), :started | :running}
  def start, do: GenServer.call(__MODULE__, :start)

  @doc "A job by id."
  @spec get(String.t()) :: {:ok, view()} | {:error, :not_found}
  def get(id) when is_binary(id), do: GenServer.call(__MODULE__, {:get, id})

  @doc """
  The job once it is done, or as it is after `timeout_ms` when it is still
  running.
  """
  @spec await(String.t(), non_neg_integer()) :: {:ok, view()} | {:error, :not_found}
  def await(id, timeout_ms) when is_binary(id) and is_integer(timeout_ms) and timeout_ms >= 0,
    do: GenServer.call(__MODULE__, {:await, id, timeout_ms}, timeout_ms + 5_000)

  @doc "The status URL of a job."
  @spec status_url(String.t()) :: String.t()
  def status_url(id), do: "/api/stores/audit/jobs/" <> id

  # ── server ──────────────────────────────────────────────────────────────

  @impl true
  def init(_opts), do: {:ok, %{jobs: %{}, order: [], running: nil, waiters: %{}}}

  @impl true
  def handle_call(:start, _from, %{running: id} = state) when is_binary(id),
    do: {:reply, {:ok, view(state.jobs[id]), :running}, state}

  def handle_call(:start, _from, state) do
    id = "audit_" <> Base.url_encode64(:crypto.strong_rand_bytes(9), padding: false)
    server = self()
    # `config :optimal_engine, :storage_audit_run` (a zero-arity function)
    # stands in for the audit in tests.
    run = Application.get_env(:optimal_engine, :storage_audit_run, &StorageAudit.run/0)

    # A process of its own, monitored and not linked: an audit that crashes
    # fails its job, never this process.
    {pid, _ref} = spawn_monitor(fn -> send(server, {:finished, id, run.()}) end)

    job = %{
      id: id,
      pid: pid,
      status: "running",
      started_at: now(),
      finished_at: nil,
      result: nil,
      error: nil
    }

    state = %{state | jobs: Map.put(state.jobs, id, job), order: [id | state.order], running: id}
    {:reply, {:ok, view(job), :started}, prune(state)}
  end

  def handle_call({:get, id}, _from, state) do
    case Map.fetch(state.jobs, id) do
      {:ok, job} -> {:reply, {:ok, view(job)}, state}
      :error -> {:reply, {:error, :not_found}, state}
    end
  end

  def handle_call({:await, id, timeout_ms}, from, state) do
    case Map.fetch(state.jobs, id) do
      {:ok, %{status: "running"}} ->
        Process.send_after(self(), {:await_timeout, id, from}, timeout_ms)
        {:noreply, %{state | waiters: Map.update(state.waiters, id, [from], &[from | &1])}}

      {:ok, job} ->
        {:reply, {:ok, view(job)}, state}

      :error ->
        {:reply, {:error, :not_found}, state}
    end
  end

  @impl true
  def handle_info({:finished, id, result}, state) do
    {:noreply, finish(state, id, %{status: "completed", result: result})}
  end

  # A normal exit follows the result; any other exit is an audit that stopped
  # before it answered.
  def handle_info({:DOWN, _ref, :process, pid, reason}, state) do
    case Enum.find(Map.values(state.jobs), &(&1.pid == pid and &1.status == "running")) do
      nil ->
        {:noreply, state}

      job ->
        error = "the audit stopped: " <> String.slice(Exception.format_exit(reason), 0, 500)
        {:noreply, finish(state, job.id, %{status: "failed", error: error})}
    end
  end

  def handle_info({:await_timeout, id, from}, state) do
    waiting = Map.get(state.waiters, id, [])

    if from in waiting do
      GenServer.reply(from, {:ok, view(state.jobs[id])})
      {:noreply, %{state | waiters: Map.put(state.waiters, id, List.delete(waiting, from))}}
    else
      {:noreply, state}
    end
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp finish(state, id, outcome) do
    case Map.fetch(state.jobs, id) do
      {:ok, %{status: "running"} = job} ->
        job = Map.merge(job, Map.put(outcome, :finished_at, now()))
        {waiting, waiters} = Map.pop(state.waiters, id, [])
        Enum.each(waiting, &GenServer.reply(&1, {:ok, view(job)}))
        running = if state.running == id, do: nil, else: state.running
        %{state | jobs: Map.put(state.jobs, id, job), waiters: waiters, running: running}

      _ ->
        state
    end
  end

  # The newest jobs. A job starts only when none runs, so the running one is
  # the newest and always kept.
  defp prune(state) do
    {kept, dropped} = Enum.split(state.order, @keep)
    %{state | order: kept, jobs: Map.drop(state.jobs, dropped)}
  end

  defp view(job) do
    %{
      job_id: job.id,
      kind: "storage_audit",
      status: job.status,
      started_at: job.started_at,
      finished_at: job.finished_at,
      status_url: status_url(job.id),
      result: job.result,
      error: job.error
    }
  end

  defp now, do: DateTime.utc_now() |> DateTime.to_iso8601()
end
