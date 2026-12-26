defmodule OptimalEngine.Sync.SealQueue do
  @moduledoc """
  Admit local sealers in arrival order. A loop that immediately asks to seal
  again must wait behind a pending peer apply. The caller retains ownership
  of the database work and its telemetry.
  """
  use GenServer

  def start_link(_opts), do: GenServer.start_link(__MODULE__, :ok, name: __MODULE__)

  def run(fun) do
    case Process.whereis(__MODULE__) do
      # Startup and offline callers also take the ledger's existing lock.
      nil ->
        fun.()

      pid ->
        :ok = GenServer.call(pid, :enter, :infinity)

        try do
          fun.()
        after
          GenServer.cast(pid, {:leave, self()})
        end
    end
  end

  @impl true
  def init(:ok), do: {:ok, %{owner: nil, waiting: :queue.new()}}

  @impl true
  def handle_call(:enter, from, state) do
    {:noreply, admit(%{state | waiting: :queue.in(from, state.waiting)})}
  end

  @impl true
  def handle_cast({:leave, pid}, %{owner: {pid, ref}} = state) do
    Process.demonitor(ref, [:flush])
    {:noreply, admit(%{state | owner: nil})}
  end

  @impl true
  def handle_info({:DOWN, ref, :process, pid, _}, %{owner: {pid, ref}} = state) do
    {:noreply, admit(%{state | owner: nil})}
  end

  defp admit(%{owner: nil} = state) do
    case :queue.out(state.waiting) do
      {:empty, _} ->
        state

      {{:value, {pid, _} = from}, waiting} ->
        # Monitoring a dead waiter delivers DOWN immediately.
        ref = Process.monitor(pid)
        GenServer.reply(from, :ok)
        %{state | owner: {pid, ref}, waiting: waiting}
    end
  end

  defp admit(state), do: state
end
