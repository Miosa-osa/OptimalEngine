defmodule OptimalEngine.Backup.Jobs do
  @moduledoc """
  One operator-requested snapshot at a time. Waiting for the snapshot and
  checksum is independent of the HTTP connection. Completed backups survive
  restarts in backup_records. The last ten progress views are transient.
  """
  use GenServer
  alias OptimalEngine.Backup

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)
  def start(target, opts), do: GenServer.call(__MODULE__, {:start, target, opts})
  def get(id), do: GenServer.call(__MODULE__, {:get, id})

  @impl true
  def init(_), do: {:ok, %{running: nil, recent: []}}

  @impl true
  def handle_call({:get, id}, _from, state) do
    {:reply, Enum.find(state.recent, &(&1.id == id)), state}
  end

  def handle_call({:start, target, opts}, _from, %{running: nil} = state) do
    id = "snapshot_" <> Base.url_encode64(:crypto.strong_rand_bytes(16), padding: false)

    view = %{
      id: id,
      status: "running",
      status_url: "/api/backup/jobs/" <> id,
      started_at: DateTime.utc_now()
    }

    task =
      Task.Supervisor.async_nolink(OptimalEngine.Backup.Tasks, fn -> Backup.create(target, opts) end)

    {:reply, {:ok, view},
     %{state | running: {task.ref, target, opts}, recent: [view | Enum.take(state.recent, 9)]}}
  end

  def handle_call({:start, target, opts}, _from, %{running: {_, target, opts}} = state),
    do: {:reply, {:ok, hd(state.recent)}, state}

  def handle_call({:start, _, _}, _from, state), do: {:reply, {:error, :busy}, state}

  @impl true
  def handle_info({ref, result}, %{running: {ref, _, _}} = state) do
    Process.demonitor(ref, [:flush])
    finish(state, result)
  end

  def handle_info({:DOWN, ref, :process, _, _}, %{running: {ref, _, _}} = state),
    do: finish(state, {:error, :task_failed})

  def handle_info(_, state), do: {:noreply, state}

  defp finish(%{recent: [view | rest]} = state, result) do
    fields =
      case result do
        {:ok, info} ->
          data = info |> Map.delete(:target) |> Map.put(:path, info.target)

          %{
            status: if(info.integrity_status == "verified", do: "completed", else: "failed"),
            result: data
          }

        {:error, {:target_exists, _}} ->
          %{status: "failed", error: "target_exists"}

        {:error, reason} when reason in [:empty_snapshot, :enoent] ->
          %{status: "failed", error: "snapshot_unavailable"}

        {:error, _} ->
          %{status: "failed", error: "backup_failed"}
      end

    done = Map.merge(view, fields) |> Map.put(:ended_at, DateTime.utc_now())
    {:noreply, %{state | running: nil, recent: [done | rest]}}
  end
end
