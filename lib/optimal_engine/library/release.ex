defmodule OptimalEngine.Library.Release do
  @moduledoc """
  Manual handoff between independent libraries. A private receipt identifies
  the precise revisions. Only a projection of the selected bytes travels.
  The receiver must confirm both the digest and an independently obtained
  issuer fingerprint. A signature proves origin, it does not encrypt a file.
  """
  alias OptimalEngine.Authority.{CanonicalJSON, Keys, JWS}
  alias OptimalEngine.Library.{Access, Documents, Repository}
  import OptimalEngine.Library.Repository

  @types ~w(playbook report action-item reference)
  @typ "optimal-library-release+jws"
  @format "optimal.library/1"
  @max 1_500_000

  def run(s, op, p) do
    with {:ok, :ok} <- Repository.read(s, fn _ -> Access.human!(s, "library:publish") end),
         {:ok, key} <- signer(s) do
      case op do
        :identity -> Repository.read(s, fn _ -> identity(s, key) end)
        :plan -> Repository.read(s, &plan(&1, p, key))
        :release -> Repository.write(s, "release", p, &publish(&1, p, key))
        :receive -> Repository.write(s, "receive", p, &accept(&1, p, key))
      end
    end
  end

  defp signer(s) do
    case Keys.active(s.tenant, "evidence") do
      {:ok, key} -> {:ok, key}
      _ -> {:error, :signing_key_unavailable}
    end
  end

  defp identity(s, key), do: Map.put(Access.describe(s), "fingerprint", key.kid)

  defp validate_destination(d) do
    check(
      is_map(d) and d["visibility"] == "team" and Access.valid_slug?(d["project"]),
      :invalid_destination
    )

    for k <- ~w(tenant_id organization_id workspace_id fingerprint), do: text(d[k])

    check(
      map_size(d) == 7 and d["classification"] in OptimalEngine.MemoryCore.SecurityLabels.classes(),
      :invalid_destination
    )

    d
  end

  defp select(q, id) do
    rev = Documents.revision(q, id)
    doc = Documents.document(q, rev["document_id"])
    check(doc["type"] in @types, :invalid_type)

    %{
      "title" => doc["title"],
      "type" => doc["type"],
      "content" => rev["content"],
      "digest" => rev["digest"]
    }
  end

  defp plan(q, p, key) do
    check(q.scope.visibility == "private", :forbidden)
    destination = validate_destination(p["destination"])

    check(
      OptimalEngine.Sync.Gate.class_rank(destination["classification"]) >=
        OptimalEngine.Sync.Gate.class_rank(q.scope.classification),
      :forbidden
    )

    ids = p["attachments"] || []

    check(
      is_list(ids) and length(ids) <= 8 and Enum.uniq(ids) == ids and p["revision_id"] not in ids,
      :invalid_selection
    )

    selected = %{
      "format" => @format,
      "document" => select(q, p["revision_id"]),
      "attachments" => Enum.map(ids, &select(q, &1)),
      "destination" => destination,
      "issuer" => key.kid
    }

    check(byte_size(CanonicalJSON.encode(selected)) <= @max, :too_large)
    # The approval commits to exact source IDs as well as content. A random
    # revision ID cannot be substituted even for a byte-identical variation.
    proof = CanonicalJSON.hash([p["revision_id"], ids])
    package = Map.put(selected, "selection_id", proof)
    %{"selection" => package, "digest" => CanonicalJSON.hash(package)}
  end

  defp publish(q, p, key) do
    %{"selection" => selection, "digest" => sha} = plan(q, p, key)
    check(p["approved_digest"] == sha, :conflict)
    check_signer(q, key)
    doc = Documents.revision(q, p["revision_id"])["document_id"]

    approval = %{
      "revision_id" => p["revision_id"],
      "attachments" => p["attachments"] || [],
      "actor" => q.scope.actor,
      "approved_at" => q.at,
      "reason" => text(p["reason"], 2048)
    }

    release =
      case rows(q, "SELECT id FROM library_releases WHERE document_id=?1 AND digest=?2", [doc, sha]) do
        [[id]] ->
          id

        [] ->
          id = id("release")

          envelope = %{
            "token" => JWS.sign(selection, @typ, key.kid, key.private_key),
            "key" => Keys.jwk(key.public_key)
          }

          execute(
            q,
            """
              INSERT INTO library_releases (id,document_id,revision_id,digest,approval,package)
              VALUES(?1,?2,?3,?4,?5,?6)
            """,
            [id, doc, p["revision_id"], sha, Jason.encode!(approval), Jason.encode!(envelope)]
          )

          id
      end

    response = %{"release_id" => release, "digest" => sha, "issuer" => key.kid, "sequence" => q.seq}

    {doc, Map.merge(response, approval) |> Map.put("destination", selection["destination"]),
     response}
  end

  defp check_signer(q, key) do
    check(
      rows(
        q,
        "SELECT kid FROM authority_keys WHERE tenant_id=?1 AND kid=?2 AND purpose='evidence' AND status='active'",
        [q.scope.tenant, key.kid]
      ) == [[key.kid]],
      :forbidden
    )
  end

  def download(q, id) do
    Access.human!(q.scope, "library:publish")

    [package] =
      one(
        q,
        """
          SELECT p.package FROM library_releases p JOIN library_documents d ON d.id=p.document_id
          WHERE d.space_id=?1 AND p.id=?2
        """,
        [q.space, text(id)]
      )

    result = Jason.decode!(package)
    {:ok, pub} = Keys.from_jwk(result["key"])
    key_id = Keys.thumbprint(pub)

    check(
      rows(
        q,
        "SELECT kid FROM authority_keys WHERE tenant_id=?1 AND kid=?2 AND purpose='evidence' AND status<>'revoked'",
        [q.scope.tenant, key_id]
      ) == [[key_id]],
      :forbidden
    )

    result
  end

  defp accept(q, p, key) do
    check(q.scope.visibility == "team", :forbidden)
    check_signer(q, key)
    input = verify(q, p)
    check(input["destination"] == identity(q.scope, key), :forbidden)
    check(input["format"] == @format and map_size(input) == 6, :invalid_selection)
    list = input["attachments"]
    check(is_list(list) and length(list) <= 8, :invalid_selection)
    sha = CanonicalJSON.hash(input)
    check(sha == p["approved_digest"], :conflict)

    receipts =
      [input["document"] | list]
      |> Enum.with_index()
      |> Enum.map(fn {item, i} ->
        check(is_map(item) and item["type"] in @types and map_size(item) == 4, :invalid_type)
        content = text(item["content"], 1_000_000)
        check(digest(content) == item["digest"], :integrity_error)

        meta = %{
          "origin" => "release",
          "issuer" => input["issuer"],
          "release_digest" => sha,
          "position" => i,
          "observed_at" => q.at
        }

        {_, _, receipt} =
          Documents.create(
            q,
            CanonicalJSON.hash(["release", sha, i]),
            text(item["title"]),
            item["type"],
            content,
            meta
          )

        receipt
      end)

    [primary | attachments] = receipts

    result =
      Map.merge(primary, %{
        "attachments" => attachments,
        "release_digest" => sha,
        "issuer" => input["issuer"]
      })

    {primary["id"], Map.take(result, ~w(issuer release_digest revision_id)), result}
  end

  defp verify(q, p) do
    with %{"key" => jwk, "token" => token} when is_binary(token) and byte_size(token) < 2_100_000 <-
           p["envelope"],
         {:ok, pub} when byte_size(pub) == 32 <- Keys.from_jwk(jwk),
         issuer = Keys.thumbprint(pub),
         true <- issuer == p["trusted_issuer"],
         {:ok, parts} <- JWS.parse(token, @typ),
         :ok <- JWS.verify_signature(parts, pub),
         true <- parts.header["kid"] == issuer and parts.claims["issuer"] == issuer,
         [] <-
           rows(
             q,
             "SELECT kid FROM authority_keys WHERE kid=?1 AND status='revoked' AND tenant_id=?2",
             [issuer, q.scope.tenant]
           ) do
      parts.claims
    else
      _ -> fail(:forbidden)
    end
  end
end
