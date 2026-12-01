defmodule OptimalEngine.Pipeline.EntityFilter do
  @moduledoc """
  Filters extracted entity candidates and infers real entity types.

  Rejects common English stop words, sentence starters, generic document
  headings, numbers, and non-name artifacts so they never pollute the
  `entities` table, entity summaries, or `shared_entity` graph edges.

  Infers entity types (`"person"`, `"organization"`, `"product"`, `"project"`,
  `"domain"`, `"concept"`) from known topology/canonical kinds when available
  and deterministic naming cues otherwise, avoiding a blind `"person"` default.
  """

  @stopwords MapSet.new(~w(
    a an the and but or nor for yet so
    this that these those here there where when while what which who whom whose why how
    all any both each either every few many more most much neither none no not only
    other another same some such own very just also even still then than too now
    in on at to of by from into onto with without within about above after again
    against around before behind below beneath beside between beyond during except
    inside near outside over since through throughout toward towards under underneath
    until upon via across along among
    because although though however therefore furthermore moreover meanwhile otherwise
    instead anyway actually basically probably maybe perhaps really already always
    never often sometimes usually
    today tomorrow yesterday
    i me my mine myself you your yours yourself yourselves he him his himself
    she her hers herself it its itself we us our ours ourselves they them their theirs themselves
    one ones two three four five six seven eight nine ten
    someone somebody something everyone everybody everything anyone anybody anything
    nothing nobody nowhere
    first second third fourth fifth last next new old good great best better
    big small high low long short full open free real true false right left
    main key core top bottom
    said says say told tell asked ask replied added noted mentioned wrote write
    made make build built building create created update updated change changed
    check checked run running start started stop stopped done ready
    need needs needed want wants wanted use used using get got getting
    take took taking give gave given come came going went gone
    see saw seen know knew known think thought look looked looking
    work worked working keep kept let put set try tried call called
    move moved send sent show shown find found help helped
    can could will would shall should may might must
    be am is are was were been being do does did doing have has had having
    yes yeah yep nope okay ok sure well please thanks thank hello hey hi bye
    todo fixme note notes summary overview context content details detail
    section chapter part step steps phase stage item items list table
    file files folder path link links source sources status date time
    week month year day days hour hours minute minutes
    monday tuesday wednesday thursday friday saturday sunday
    january february march april june july august september october november december
    inbox team general default untitled capture signal draft final version
    review plan brief spec report log task tasks action actions
    decision decisions question questions answer answers issue issues
    problem problems solution solutions goal goals objective objectives
    result results example examples option options info data test tests
    code error errors warning warnings debug
  ))

  @org_tokens MapSet.new(~w(
    llc inc corp corporation ltd limited company co agency labs lab studio studios
    group partners capital ventures holdings foundation institute university
    college bank media consulting solutions systems technologies tech software
    hq department dept association committee council board collective
  ))

  @product_tokens MapSet.new(~w(
    os api sdk cli app engine platform cloud portal suite hub kit db ai mcp
    bot crm erp saas desktop mobile web server client gateway router store
  ))

  @project_tokens MapSet.new(~w(
    project launch campaign sprint initiative migration redesign rollout
    roadmap funnel audit onboarding kickoff
  ))

  @role_email_prefixes MapSet.new(~w(
    support billing info team sales admin hello noreply no-reply contact
    notifications alerts security ops help hello
  ))

  @doc """
  Returns `true` when `name` is a valid entity candidate (not blank, not too
  short, not a stop word, number, URL, or markdown artifact).
  """
  @spec valid_entity?(term()) :: boolean()
  def valid_entity?(name) when is_binary(name) do
    trimmed = String.trim(name)

    cond do
      String.length(trimmed) < 3 ->
        false

      String.length(trimmed) > 120 ->
        false

      url?(trimmed) ->
        false

      not Regex.match?(~r/[[:alpha:]]/u, trimmed) ->
        false

      MapSet.member?(@stopwords, String.downcase(trimmed)) ->
        false

      true ->
        words = tokenize(trimmed)
        words != [] and not Enum.all?(words, &stopword_or_short?/1)
    end
  end

  def valid_entity?(_), do: false

  @doc """
  Filters a list of entity strings, trimming whitespace, dropping invalid/stop-word
  entries, and deduplicating case-insensitively while preserving the first spelling.
  """
  @spec filter([term()]) :: [String.t()]
  def filter(entities) when is_list(entities) do
    entities
    |> Enum.reduce({[], MapSet.new()}, fn raw, {acc, seen} ->
      if is_binary(raw) do
        trimmed = String.trim(raw)
        key = String.downcase(trimmed)

        if valid_entity?(trimmed) and not MapSet.member?(seen, key) do
          {[trimmed | acc], MapSet.put(seen, key)}
        else
          {acc, seen}
        end
      else
        {acc, seen}
      end
    end)
    |> elem(0)
    |> Enum.reverse()
  end

  def filter(_), do: []

  @doc """
  Infers an entity's type (`"person"`, `"organization"`, `"product"`,
  `"project"`, `"domain"`, or `"concept"`).

  When `known_types` (a map of lowercased name/slug -> kind) contains the
  entity, its declared kind wins. Otherwise deterministic cues classify
  emails, organizations, products, projects, and multi-word human names,
  falling back to `"concept"` instead of blindly assuming `"person"`.
  """
  @spec infer_type(String.t(), map()) :: String.t()
  def infer_type(name, known_types \\ %{}) when is_binary(name) do
    trimmed = String.trim(name)
    lower = String.downcase(trimmed)

    case Map.get(known_types, lower) do
      kind when is_binary(kind) and kind != "" ->
        normalize_kind(kind)

      _ ->
        infer_from_name(trimmed, lower)
    end
  end

  @doc """
  Normalizes topology/canonical node kinds to canonical entity types.
  """
  @spec normalize_kind(String.t()) :: String.t()
  def normalize_kind(kind) when is_binary(kind) do
    case kind |> String.trim() |> String.downcase() do
      k when k in ~w(person people individual contact) -> "person"
      k when k in ~w(organization org entity company client vendor partner) -> "organization"
      k when k in ~w(product tool software platform service) -> "product"
      k when k in ~w(project initiative campaign) -> "project"
      k when k in ~w(domain operation area department) -> "domain"
      "" -> "concept"
      other -> other
    end
  end

  def normalize_kind(_), do: "concept"

  # ---------------------------------------------------------------------------
  # Private helpers
  # ---------------------------------------------------------------------------

  defp infer_from_name(trimmed, lower) do
    tokens = tokenize(trimmed)

    cond do
      String.contains?(trimmed, "@") ->
        infer_email_type(lower)

      Enum.any?(tokens, &MapSet.member?(@org_tokens, &1)) ->
        "organization"

      Enum.any?(tokens, &MapSet.member?(@project_tokens, &1)) ->
        "project"

      camel_case_product?(trimmed) or acronym_product?(trimmed) or
          Enum.any?(tokens, &MapSet.member?(@product_tokens, &1)) ->
        "product"

      looks_like_person_name?(trimmed, tokens) ->
        "person"

      true ->
        "concept"
    end
  end

  defp infer_email_type(lower) do
    local = lower |> String.split("@", parts: 2) |> List.first("")
    if MapSet.member?(@role_email_prefixes, local), do: "organization", else: "person"
  end

  defp camel_case_product?(name) do
    not String.contains?(name, " ") and
      Regex.match?(~r/[a-z][A-Z]/, name)
  end

  defp acronym_product?(name) do
    not String.contains?(name, " ") and
      Regex.match?(~r/\A[A-Z]{2,8}\z/, name)
  end

  defp looks_like_person_name?(trimmed, tokens) do
    words = String.split(trimmed, ~r/\s+/, trim: true)

    length(words) in 2..3 and
      Enum.all?(words, &Regex.match?(~r/\A[A-Z][a-z'’-]+\z/u, &1)) and
      not Enum.any?(tokens, &MapSet.member?(@stopwords, &1))
  end

  defp url?(str) do
    lower = String.downcase(str)

    String.starts_with?(lower, "http://") or
      String.starts_with?(lower, "https://") or
      String.starts_with?(lower, "www.")
  end

  defp tokenize(str) do
    str
    |> String.downcase()
    |> String.split(~r/[^[:alnum:]@]+/u, trim: true)
  end

  defp stopword_or_short?(word) do
    String.length(word) < 2 or MapSet.member?(@stopwords, word) or Regex.match?(~r/\A\d+\z/, word)
  end
end
