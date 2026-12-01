defmodule OptimalEngine.Background do
  @moduledoc """
  One pass of a background timer, run so that nothing it hits can take the timer down.

  A timer that calls the store while the store is busy gets an exit back (the call timed out), not an exception,
  so a `rescue` alone does not catch it. The timer then crashes, its supervisor restarts it, and enough restarts in
  a short window stop the whole application while the VM keeps running (on 2026-12-01 the connector scheduler and
  the reindex worker did exactly that during a long reindex transaction). `guard/3` logs either kind of failure
  and returns the fallback, so the timer simply tries again on its next tick.
  """

  require Logger

  @doc "Runs `fun`; on an exception or an exit logs one line under `label` and returns `fallback`."
  @spec guard(String.t(), term(), (-> term())) :: term()
  def guard(label, fallback, fun) when is_binary(label) and is_function(fun, 0) do
    fun.()
  rescue
    error ->
      Logger.warning("[#{label}] pass failed: #{Exception.message(error)}")
      fallback
  catch
    :exit, reason ->
      Logger.warning("[#{label}] pass skipped, a call did not answer: #{inspect(reason, limit: 5)}")
      fallback
  end
end
