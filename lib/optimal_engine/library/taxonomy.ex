defmodule OptimalEngine.Library.Taxonomy do
  @moduledoc """
  Local controlled vocabulary. Keys never change type and a name cannot be
  silently reassigned. A fact references a specific version of a term.
  """
  import OptimalEngine.Library.Repository
  alias OptimalEngine.Library.Access
  alias OptimalEngine.EntityRegistry

  @types ~w(team organization role person system process policy topic project asset)
  def types, do: @types

  def define(q, p) do
    Access.human!(q.scope, "library:manage")
    key = p["key"]
    check(Access.valid_slug?(key) and p["type"] in @types, :invalid_type)
    aliases = p["aliases"] || []
    check(is_list(aliases) and length(aliases) <= 24, :invalid_alias)
    labels = Enum.map([p["label"] | aliases], &String.trim(text(&1, 128)))
    normalized = Enum.map(labels, &normalize/1)
    check(Enum.uniq(normalized) == normalized, :ambiguous)

    current =
      case latest(q, key) do
        nil ->
          0

        old ->
          check(old["type"] == p["type"], :invalid_type)
          old["version"]
      end

    check(p["expected_version"] == current, :conflict)

    for label <- normalized do
      execute(
        q,
        "INSERT INTO library_labels(space_id,normalized,term_key) VALUES(?1,?2,?3) ON CONFLICT(space_id,normalized) DO NOTHING",
        [q.space, label, key]
      )

      check(lookup(q, label) == key, :ambiguous)
    end

    term = %{
      "id" => id("term"),
      "key" => key,
      "label" => hd(labels),
      "aliases" => tl(labels),
      "type" => p["type"],
      "definition" => text(p["definition"], 2048),
      "version" => current + 1,
      "sequence" => q.seq,
      "recorded_at" => q.at
    }

    execute(
      q,
      "INSERT INTO library_terms(id,space_id,term_key,version,definition) VALUES(?1,?2,?3,?4,?5)",
      [term["id"], q.space, key, current + 1, Jason.encode!(term)]
    )

    {nil, Map.take(term, ~w(id version key)), term}
  end

  defp normalize(label), do: text(EntityRegistry.normalize(label), 256)

  defp lookup(q, label) do
    case rows(q, "SELECT term_key FROM library_labels WHERE space_id=?1 AND normalized=?2", [
           q.space,
           label
         ]) do
      [[key]] -> key
      [] -> nil
    end
  end

  defp latest(q, key) do
    case rows(
           q,
           "SELECT definition FROM library_terms WHERE space_id=?1 AND term_key=?2 ORDER BY version DESC LIMIT 1",
           [q.space, key]
         ) do
      [] -> nil
      [[json]] -> Jason.decode!(json)
    end
  end

  def by_id(q, id) do
    [json] =
      one(q, "SELECT definition FROM library_terms WHERE space_id=?1 AND id=?2", [q.space, text(id)])

    Jason.decode!(json)
  end

  def get(q, %{"key" => key, "version" => v}) do
    check(is_binary(v) and Regex.match?(~r/\A[1-9][0-9]{0,8}\z/, v), :invalid_version)

    [json] =
      one(
        q,
        "SELECT definition FROM library_terms WHERE space_id=?1 AND term_key=?2 AND version=?3",
        [q.space, text(key), String.to_integer(v)]
      )

    Jason.decode!(json)
  end

  def get(q, %{"key" => key}), do: latest(q, text(key)) || fail(:not_found)

  def get(q, %{"label" => label}) do
    key = lookup(q, normalize(text(label))) || fail(:not_found)
    latest(q, key)
  end

  def get(q, p) do
    cursor = p["after"] || ""
    check(is_binary(cursor), :invalid_cursor)

    terms =
      rows(
        q,
        """
          SELECT t.definition FROM library_terms t WHERE t.space_id=?1 AND t.term_key>?2 AND
          t.version=(SELECT MAX(v.version) FROM library_terms v WHERE v.space_id=t.space_id AND v.term_key=t.term_key)
          ORDER BY t.term_key LIMIT 51
        """,
        [q.space, cursor]
      )
      |> Enum.map(fn [item] -> Jason.decode!(item) end)

    page = Enum.take(terms, 50)

    %{
      "terms" => page,
      "types" => @types,
      "next" => if(length(terms) > 50, do: List.last(page)["key"])
    }
  end

  def expand(q, tokens) do
    candidates =
      for i <- 0..(length(tokens) - 1),
          n <- 1..min(6, length(tokens) - i),
          do: Enum.slice(tokens, i, n) |> Enum.join(" ")

    labels = Enum.uniq(candidates)
    params = Enum.map_join(2..(length(labels) + 1), ",", &"?#{&1}")

    keys =
      rows(
        q,
        "SELECT DISTINCT term_key FROM library_labels WHERE space_id=?1 AND normalized IN (#{params}) ORDER BY term_key LIMIT 8",
        [q.space | labels]
      )

    Enum.flat_map(keys, fn [key] ->
      term = latest(q, key)
      [term["label"] | term["aliases"]]
    end)
    |> Enum.map(&normalize/1)
    |> Enum.uniq()
    |> Enum.take(48)
  end
end
