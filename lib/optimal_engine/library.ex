defmodule OptimalEngine.Library do
  @moduledoc """
  Scoped library operations shared by API clients and the Change Agent.
  All storage reads run in a consistent snapshot. Writes use one ordered ledger.
  """
  alias OptimalEngine.Library.{Documents, Repository, ChangeAgent, History, Graph, Taxonomy, Search}

  alias OptimalEngine.Library.Release

  def run(scope, op, p) when op in [:identity, :plan, :release, :receive],
    do: Release.run(scope, op, p)

  def run(scope, {:download, id}, _), do: Repository.read(scope, &Release.download(&1, id))
  def run(scope, :term, p), do: Repository.write(scope, "term", p, &Taxonomy.define(&1, p))
  def run(scope, :terms, p), do: Repository.read(scope, &Taxonomy.get(&1, p))
  def run(scope, :fact, p), do: Repository.write(scope, "fact", p, &Graph.assert_fact(&1, p))
  def run(scope, :retract, p), do: Repository.write(scope, "retract", p, &Graph.retract(&1, p))
  def run(scope, :graph, p), do: Repository.read(scope, &Graph.get(&1, p))

  def run(scope, :access, p),
    do: Repository.write(scope, "access", p, &Repository.set_access(&1, p))

  def run(scope, :bind, p), do: Repository.write(scope, "bind", p, &Repository.bind(&1, p))
  def run(scope, :projects, p), do: Repository.projects(scope, p["after"] || "")
  def run(scope, :status, _p), do: Repository.read(scope, &Search.status/1)
  def run(scope, :embed, p), do: OptimalEngine.Library.Semantic.index(scope, p)
  def run(scope, :search, p), do: Search.search(scope, p)
  def run(scope, :reindex, p), do: Repository.write(scope, "reindex", p, &Search.rebuild(&1, p))

  def run(scope, :proposals, p), do: Repository.read(scope, &ChangeAgent.list(&1, p))

  def run(scope, :propose, p),
    do: Repository.write(scope, "propose", p, &ChangeAgent.propose(&1, p))

  def run(scope, :review, p), do: Repository.write(scope, "review", p, &ChangeAgent.review(&1, p))

  def run(scope, :reference, p),
    do: Repository.write(scope, "reference", p, &ChangeAgent.reference(&1, p))

  def run(scope, {:preview, id}, _p), do: Repository.read(scope, &ChangeAgent.preview(&1, id))
  def run(scope, {:history, id}, p), do: Repository.read(scope, &History.show(&1, id, p))

  def run(scope, :update_source, p),
    do: Repository.write(scope, "source-revision", p, &Documents.update_source(&1, p))

  def run(scope, :erase, p) do
    with {:ok, _} = ok <- Repository.write(scope, "erase", p, &Repository.erase(&1, p)),
         :ok <- OptimalEngine.Store.FullText.refresh(["library_fts"]) do
      ok
    end
  end

  def run(scope, :capture, p), do: Repository.write(scope, "capture", p, &Documents.capture(&1, p))
  def run(scope, :documents, p), do: Repository.read(scope, &Documents.browse(&1, p))

  def run(scope, {:revision, id}, p),
    do: Repository.read(scope, &Documents.open(&1, id, p["section"]))
end
