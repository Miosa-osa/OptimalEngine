defmodule OptimalEngine.Memory.Surfacer do
  @moduledoc """
  Proactive memory surfacing — Phase 15.

  When something interesting happens in a workspace (a wiki page is
  curated, a new signal lands, a cluster shifts), the Surfacer matches
  the event against active subscriptions and pushes envelopes to any
  connected stream listeners (SSE clients in the desktop UI).

  Architecture:

  - Holds a process map of `subscription_id => %{listener_pid => monitor_ref}`.
  - Public API: `subscribe/2` (a stream connects), `unsubscribe/2`,
    `notify_wiki_updated/3`, `notify_memory_added/3`.
  - On event, iterates active subscriptions, computes a relevance score,
    and (if above threshold + outside cooldown) pushes a structured
    surface message to listeners + records the event row.

  Listener message shape:

      {:surface, %{
         subscription_id: "sub:…",
         trigger:         :wiki_updated | :memory_added,
         envelope:        %{slug: …, kind: :wiki_page | :memory, audience: …},
         category:        :recent_actions | …,
         score:           0.85,
         pushed_at:       "2026-04-29T20:30:00Z"
       }}
  """

  use GenServer
  require Logger

  alias OptimalEngine.Auth.ApiKey
  alias OptimalEngine.ReadScope
  alias OptimalEngine.Memory.Subscription
  alias OptimalEngine.Memory.Webhook
  alias OptimalEngine.Store

  @threshold 0.5
  # Avoid pushing the same (subscription, slug) pair within this window.
  @cooldown_seconds 3600

  # ── Client API ──────────────────────────────────────────────────────────

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @doc "Register a listener PID for a subscription's push stream."
  @spec subscribe(String.t(), pid()) :: :ok
  def subscribe(subscription_id, pid) when is_binary(subscription_id) and is_pid(pid) do
    GenServer.cast(__MODULE__, {:subscribe, subscription_id, pid})
  end

  @spec unsubscribe(String.t(), pid()) :: :ok
  def unsubscribe(subscription_id, pid) when is_binary(subscription_id) and is_pid(pid) do
    GenServer.cast(__MODULE__, {:unsubscribe, subscription_id, pid})
  end

  @doc """
  Triggered by the wiki curator (or by the API for testing) when a
  wiki page lands. Drives the surfacing fan-out.
  """
  @spec notify_wiki_updated(String.t(), String.t(), keyword()) :: :ok
  def notify_wiki_updated(workspace_id, slug, opts \\ []) do
    GenServer.cast(
      __MODULE__,
      {:event, :wiki_updated, workspace_id, slug,
       %{
         tenant_id: Keyword.get(opts, :tenant_id, "default"),
         audience: Keyword.get(opts, :audience, "default"),
         body_preview: Keyword.get(opts, :body_preview, ""),
         entities: Keyword.get(opts, :entities, [])
       }}
    )
  end

  @doc """
  Records a contradiction-surfacing event and fans it out to active subscribers.

  `workspace_id` — the workspace where the contradiction was detected.
  `page_slug`    — the wiki page slug where the contradiction was found.
  `contradictions` — list of `%{type: :entity_attr_clash, entity:, attr:, claims: [...]}`
                     maps as returned by `Integrity.check_contradictions/2`.

  Records a `surfacing_events` row with `category = 'contradictions'` and
  pushes a `{:surface, ...}` message to every connected listener for active
  subscriptions in this workspace.
  """
  @spec notify_contradiction(String.t(), String.t(), list(), keyword()) :: :ok
  def notify_contradiction(workspace_id, page_slug, contradictions, opts \\ [])
      when is_binary(workspace_id) and is_binary(page_slug) and is_list(contradictions) do
    GenServer.cast(
      __MODULE__,
      {:event, :contradiction_detected, workspace_id, page_slug,
       %{
         tenant_id: Keyword.get(opts, :tenant_id, "default"),
         audience: Keyword.get(opts, :audience, "default"),
         body_preview: "contradict",
         entities: Enum.map(contradictions, & &1.entity),
         contradictions: contradictions
       }}
    )
  end

  @doc """
  Triggered when a new versioned memory is created via
  `OptimalEngine.Memory.Versioned.create/1`. Fans out to active
  subscriptions in `workspace_id`.

  `memory_id` becomes the envelope slug so subscribers can correlate the
  push back to the specific memory row.
  """
  @spec notify_memory_added(String.t(), String.t(), map()) :: :ok
  def notify_memory_added(workspace_id, memory_id, meta \\ %{})
      when is_binary(workspace_id) and is_binary(memory_id) do
    GenServer.cast(
      __MODULE__,
      {:event, :memory_added, workspace_id, memory_id,
       %{
         tenant_id: Map.get(meta, :tenant_id, "default"),
         audience: Map.get(meta, :audience, "default"),
         body_preview: "",
         entities: []
       }}
    )
  end

  @doc "Trigger a synthetic surface event by subscription_id (test helper)."
  @spec test_push(String.t(), String.t(), String.t()) :: :ok
  def test_push(subscription_id, slug, tenant_id \\ "default") do
    GenServer.cast(__MODULE__, {:test_push, tenant_id, subscription_id, slug})
  end

  @doc "Returns current listener counts per subscription."
  @spec listener_stats() :: %{optional(String.t()) => non_neg_integer()}
  def listener_stats do
    GenServer.call(__MODULE__, :listener_stats)
  end

  # ── Server callbacks ────────────────────────────────────────────────────

  @impl true
  def init(_opts) do
    Logger.info("[Surfacer] online — proactive memory push")

    {:ok,
     %{listeners: %{}, last_push: %{}, sweep_at: System.monotonic_time(:second) + @cooldown_seconds}}
  end

  @impl true
  def handle_cast({:subscribe, sub_id, pid}, state) do
    group =
      Map.get(state.listeners, sub_id, %{}) |> Map.put_new_lazy(pid, fn -> Process.monitor(pid) end)

    {:noreply, put_group(state, sub_id, group)}
  end

  @impl true
  def handle_cast({:unsubscribe, sub_id, pid}, state) do
    {ref, group} = Map.pop(Map.get(state.listeners, sub_id, %{}), pid)
    if ref, do: Process.demonitor(ref, [:flush])
    {:noreply, put_group(state, sub_id, group)}
  end

  @impl true
  def handle_cast({:event, trigger, workspace_id, slug, meta}, state) do
    category = detect_category(slug, meta)
    time = System.monotonic_time(:second)
    state = expire_cooldowns(state, time)

    new_state =
      Subscription.active_in(meta.tenant_id, workspace_id)
      |> Enum.filter(
        &(category in &1.categories and (meta.audience == "default" or &1.scope == :audience))
      )
      |> Enum.reduce(state, fn sub, acc ->
        score = score(sub, slug, meta)

        cond do
          score < @threshold ->
            acc

          Map.get(acc.last_push, {sub.id, slug}, time) > time or
              not visible?(sub, trigger, slug, meta) ->
            acc

          true ->
            push(sub, trigger, slug, meta, category, score, acc.listeners)
            %{acc | last_push: Map.put(acc.last_push, {sub.id, slug}, time + @cooldown_seconds)}
        end
      end)

    {:noreply, new_state}
  end

  @impl true
  def handle_cast({:test_push, tenant_id, sub_id, slug}, state) do
    case Subscription.get(tenant_id, sub_id) do
      {:ok, %{status: :active} = sub} ->
        push(
          sub,
          :test_push,
          slug,
          %{audience: "default"},
          detect_category(slug, %{}),
          1.0,
          state.listeners
        )

      _ ->
        :ok
    end

    {:noreply, state}
  end

  @impl true
  def handle_call(:listener_stats, _from, state) do
    stats = state.listeners |> Map.new(fn {k, v} -> {k, map_size(v)} end)
    {:reply, stats, state}
  end

  @impl true
  def handle_info({:DOWN, ref, :process, pid, _reason}, state) do
    updated =
      Enum.reduce(state.listeners, state, fn {id, group}, acc ->
        if group[pid] == ref, do: put_group(acc, id, Map.delete(group, pid)), else: acc
      end)

    {:noreply, updated}
  end

  def handle_info(_msg, state), do: {:noreply, state}

  # ── Scoring ─────────────────────────────────────────────────────────────

  defp put_group(state, id, group) do
    listeners =
      if map_size(group) == 0,
        do: Map.delete(state.listeners, id),
        else: Map.put(state.listeners, id, group)

    %{state | listeners: listeners}
  end

  defp visible?(%{principal_id: "api_key:" <> id} = sub, trigger, slug, meta) do
    with {:ok, key} <- ApiKey.subscription_reader(sub.tenant_id, sub.workspace_id, id) do
      reader = ReadScope.for_key(key)

      if trigger == :memory_added do
        ReadScope.visible?(
          reader,
          sub.workspace_id,
          "memories",
          slug,
          "optimal://memory/#{sub.workspace_id}/#{slug}"
        )
      else
        case OptimalEngine.Wiki.Store.latest(sub.tenant_id, slug, meta.audience, sub.workspace_id) do
          {:ok, page} -> ReadScope.readable_page?(reader, page)
          _ -> false
        end
      end
    else
      _ -> false
    end
  end

  # A subscription created locally by the operator has no remote reader.
  defp visible?(_local, _trigger, _slug, _meta), do: true

  defp score(%Subscription{scope: :workspace}, _slug, _meta), do: 1.0

  defp score(%Subscription{scope: :node, scope_value: node_slug}, slug, meta) do
    cond do
      node_slug == nil -> 0.0
      String.contains?(slug, node_slug) -> 1.0
      Enum.any?(meta[:entities] || [], &String.contains?(slug <> &1, node_slug)) -> 0.7
      true -> 0.0
    end
  end

  defp score(%Subscription{scope: :topic, scope_value: topic}, slug, meta) do
    topic = topic || ""
    body = meta[:body_preview] || ""

    cond do
      topic == "" ->
        0.0

      String.contains?(slug, String.downcase(topic)) ->
        1.0

      String.contains?(String.downcase(body), String.downcase(topic)) ->
        0.7

      Enum.any?(
        meta[:entities] || [],
        &String.contains?(String.downcase(&1), String.downcase(topic))
      ) ->
        0.6

      true ->
        0.0
    end
  end

  defp score(%Subscription{scope: :audience, scope_value: aud}, _slug, meta) do
    if (meta[:audience] || "default") == aud, do: 1.0, else: 0.0
  end

  # ── Push + record ───────────────────────────────────────────────────────

  defp push(sub, trigger, slug, meta, category, score, listeners) do
    payload = %{
      subscription_id: sub.id,
      workspace_id: sub.workspace_id,
      trigger: trigger,
      envelope: %{
        slug: slug,
        kind: kind_of(trigger),
        audience: meta[:audience] || "default"
      },
      category: category,
      score: score,
      pushed_at: now()
    }

    record_event(sub, payload, Map.take(meta, [:audience, :entities, :contradictions]))
    for {pid, _} <- Map.get(listeners, sub.id, %{}), do: send(pid, {:surface, payload})

    # Webhook delivery — fire-and-forget; must never block or crash the Surfacer
    with webhook_url when is_binary(webhook_url) and webhook_url != "" <-
           get_in(sub.metadata, ["webhook_url"]) do
      Task.start(fn -> Webhook.deliver(payload, sub.metadata) end)
    end

    :ok
  end

  defp record_event(sub, payload, meta) do
    Store.raw_query(
      """
      INSERT INTO surfacing_events
        (tenant_id, workspace_id, subscription_id, trigger, envelope_slug,
         envelope_kind, category, score, metadata)
      VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)
      """,
      [
        sub.tenant_id,
        sub.workspace_id,
        sub.id,
        Atom.to_string(payload.trigger),
        payload.envelope.slug,
        Atom.to_string(payload.envelope.kind),
        Atom.to_string(payload.category),
        payload.score,
        Jason.encode!(meta)
      ]
    )
  end

  defp kind_of(:wiki_updated), do: :wiki_page
  defp kind_of(:memory_added), do: :memory
  defp kind_of(:test_push), do: :wiki_page
  defp kind_of(:contradiction_detected), do: :wiki_page
  defp kind_of(_), do: :other

  # Tiny heuristic — categorize the surface based on slug + metadata.
  # Real classifier comes later; this maps the slug to one of the 14
  # enterprise-relevant categories from Engramme's taxonomy.
  defp detect_category(slug, meta) do
    s = String.downcase(slug || "")
    body = String.downcase(meta[:body_preview] || "")

    cond do
      # Contradiction events take priority — set explicitly by notify_contradiction/3.
      String.contains?(body, "contradict") or Map.has_key?(meta, :contradictions) ->
        :contradictions

      String.contains?(s, "decision") or String.contains?(body, "decision") ->
        :recent_actions

      String.contains?(s, "pricing") ->
        :recent_actions

      String.contains?(s, "schedule") or String.contains?(s, "deadline") ->
        :schedules

      String.contains?(s, "owner") or String.contains?(s, "responsibility") ->
        :ownership

      String.contains?(s, "todo") or String.contains?(s, "action-items") ->
        :open_tasks

      String.contains?(s, "spec") or String.contains?(s, "rfc") ->
        :professional_knowledge

      String.contains?(s, "playbook") or String.contains?(s, "how-to") ->
        :procedures

      String.contains?(s, "contact") or String.contains?(s, "people") ->
        :contacts

      true ->
        :unassigned
    end
  end

  defp expire_cooldowns(%{sweep_at: deadline} = state, time) when time >= deadline do
    pending = Map.reject(state.last_push, fn {_, until} -> until <= time end)
    %{state | last_push: pending, sweep_at: time + @cooldown_seconds}
  end

  defp expire_cooldowns(state, _time), do: state

  defp now, do: DateTime.utc_now() |> DateTime.to_iso8601()
end
