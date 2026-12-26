#!/usr/bin/env python3
"""Review explicit local text sources and apply one approved inventory.

Runs on macOS, Linux and WSL. The authority is an existing scoped user key.
A plan is read-only. It names hashes and targets without copying the text into
the report. Only the bytes reviewed by the current invocation can be sent.
"""

import argparse
import hashlib
import json
import os
import re
import stat
import sys
import time
from pathlib import Path
from urllib import error, parse, request

LIMIT = 1_000_000
BATCH = 128_000_000
SLUG = re.compile("[a-z0-9]+(?:-[a-z0-9]+)*")
HEADING = re.compile(r"^#{1,6}[ \t]+", re.MULTILINE)


def require(ok, problem):
    if not ok:
        raise ValueError(problem)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def identity(value):
    return sha(json.dumps(value, sort_keys=True, separators=(",", ":")).encode())


class NoRedirect(request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        raise ValueError("Refused a redirect from the local Engine")


def retry_delay(result):
    """Only the Engine's pre-dispatch token bucket can be retried automatically."""
    if isinstance(result, dict) and result.get("error") == "rate_limited":
        ms = result.get("retry_after_ms")
        if type(ms) is int and 0 <= ms <= 60_000:
            return (ms + 10) / 1000
    return None


class AccessDenied(ValueError):
    """The caller cannot inspect this scope."""


class Local:
    def __init__(self, port, key):
        require(
            1 <= port <= 65535 and key and key == key.strip(),
            "Invalid port or credential",
        )
        self.url = f"http://127.0.0.1:{port}/api/"
        self.headers = {
            "Authorization": "Bearer " + key,
            "Content-Type": "application/json",
        }
        self.opener = request.build_opener(request.ProxyHandler({}), NoRedirect())

    def _send(self, path, body=None):
        req = request.Request(
            self.url + path,
            headers=self.headers,
            data=None if body is None else json.dumps(body).encode(),
        )
        for attempt in range(5):
            try:
                with self.opener.open(req, timeout=45) as response:
                    return json.load(response)
            except error.HTTPError as exc:
                with exc:
                    if exc.code == 429 and attempt < 4:
                        wait = retry_delay(json.load(exc))
                        if wait is not None:
                            time.sleep(wait)
                            continue
                    if exc.code == 401:
                        raise ValueError(
                            "HTTP 401. Use a current credential issued by this local Engine"
                        ) from None
                    if exc.code == 403:
                        raise AccessDenied(
                            "HTTP 403. Check workspace, project grant and data classification"
                        ) from None
                    raise ValueError(
                        f"Engine refused {path.split('?')[0]} (HTTP {exc.code})"
                    ) from None
            except error.URLError:
                raise ValueError("Local Engine unavailable") from None

    def read(self, path, **params):
        return self._send(path + ("?" + parse.urlencode(params) if params else ""))

    def write(self, path, body):
        return self._send(path, body)


def path_parts(value):
    require(isinstance(value, str) and 0 < len(value) <= 1024, "Missing relative path")
    parts = value.split("/")
    for part in parts:
        require(
            part
            and not part.startswith(".")
            and "\\" not in part
            and ":" not in part
            and part.isprintable(),
            "Use explicit non-hidden relative paths without traversal",
        )
    return parts


def read_source(root, folder, source):
    """Anchor every component in its open parent. Never follow a replacement link."""
    require(
        os.name == "posix" and hasattr(os, "O_NOFOLLOW"),
        "Run the importer on Linux, WSL or macOS",
    )
    parts = path_parts(folder) + path_parts(source)
    name = parts[-1].casefold()
    require(
        name.endswith((".md", ".txt"))
        and not name.endswith((".abstract.md", ".overview.md")),
        "Select an original Markdown or text source",
    )
    flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
    try:
        parent = os.open(root, flags | os.O_DIRECTORY)
        try:
            for part in parts[:-1]:
                child = os.open(part, flags | os.O_DIRECTORY, dir_fd=parent)
                os.close(parent)
                parent = child
            with os.fdopen(os.open(parts[-1], flags, dir_fd=parent), "rb") as stream:
                info = os.fstat(stream.fileno())
                require(
                    stat.S_ISREG(info.st_mode) and info.st_nlink == 1,
                    "Use an ordinary unlinked source file",
                )
                raw = stream.read(LIMIT + 1)
        finally:
            os.close(parent)
    except OSError:
        raise ValueError("A mapped source is missing, linked or inaccessible") from None
    require(
        len(raw) <= LIMIT and b"\0" not in raw and raw.strip(),
        "Empty, binary or oversized source",
    )
    text = raw.decode("utf-8")
    require(text.strip(), "Source has no text")
    # Preserve the Engine's ordinal sections, including a preface if present.
    sections = 0 if HEADING.match(text) else 1
    for _ in HEADING.finditer(text):
        sections += 1
        require(
            sections <= 1024, "Split the document into files of at most 1,024 sections"
        )
    return text, (info.st_dev, info.st_ino)


def fields(row, names):
    require(
        isinstance(row, dict) and set(row) == set(names.split()),
        "Wrong fields for " + names,
    )


def scalar(value, limit=256):
    require(
        isinstance(value, str)
        and value.strip() == value
        and value.isprintable()
        and 0 < len(value.encode()) <= limit,
        "Expected a nonempty identifier or label",
    )
    return value


def pages(client, path, name, scope):
    cursor = None
    seen = set()
    while True:
        page = client.read(
            path, **scope, **({"after": cursor} if cursor is not None else {})
        )
        yield from page[name]
        cursor = page.get("next")
        if cursor is None:
            return
        require(cursor not in seen, "Invalid pagination")
        seen.add(cursor)


def inventory(client, directory, organization):
    """Compare folder names and authorized nodes without opening any file."""
    organization = scalar(organization)
    version = client.read("version")
    require(
        "governed_library_v1" in version.get("capabilities", []),
        "This Engine lacks governed_library_v1. Check the desktop version and loopback port",
    )
    who = client.read("auth/whoami")
    require(
        who.get("authenticated") is True and who.get("principal_id"),
        "Select a named user's credential for this Engine",
    )
    tenant, owner = scalar(who["tenant_id"]), scalar(who["principal_id"])
    grants = who["workspace_scope"]
    require(
        isinstance(grants, list) and grants and set(who["scopes"]) & {"*", "read"},
        "Use a read credential with explicit workspace access",
    )
    require(
        directory.is_dir() and not directory.is_symlink(), "Choose a local directory"
    )
    with os.scandir(directory) as entries:
        folders = {
            f.name
            for f in entries
            if not f.name.startswith(".") and f.is_dir(follow_symlinks=False)
        }
    seen = set()
    rows = []
    offset = 0
    while True:
        page = client.read(
            "workspaces",
            tenant=tenant,
            organization=organization,
            status="active",
            offset=offset,
            limit=100,
        )
        for ws in page["workspaces"]:
            wid = scalar(ws["id"])
            if "*" not in grants and wid not in grants:
                continue
            require(
                ws["organization_id"] == organization
                and ws["tenant_id"] == tenant
                and ws["status"] == "active",
                "Engine returned a different workspace scope",
            )
            require(wid not in seen, "Workspace inventory changed during pagination")
            seen.add(wid)
            rows.append(describe_workspace(client, ws, owner, folders))
        if not page["pagination"]["has_more"]:
            break
        require(page["workspaces"], "Workspace pagination made no progress")
        offset += len(page["workspaces"])
    return {
        "version": version["version"],
        "git_sha": version.get("git_sha"),
        "tenant_id": tenant,
        "organization_id": organization,
        "principal_id": owner,
        "folder_count": len(folders),
        "workspaces": rows,
        "unmatched_folders": sorted(folders - {row["slug"] for row in rows}),
    }


def describe_workspace(client, ws, owner, folders):
    wid = ws["id"]
    projects = []
    for node in client.read("workspace", workspace=wid)["nodes"]:
        if node["status"] != "active" or node["kind"] not in {
            "project",
            "domain",
            "context",
            "product",
            "operation",
            "learning",
        }:
            continue
        name = scalar(node["slug"])
        item = {"project": name, "node_id": node["id"], "kind": node["kind"]}
        projects.append(item)
        if not (len(name) <= 96 and SLUG.fullmatch(name)):
            item["state"] = "check-slug"
            continue
        try:
            status = client.read(
                "library/status",
                workspace=wid,
                project=name,
                visibility="private",
                organization_id=ws["organization_id"],
            )
        except AccessDenied:
            item["state"] = "denied"
            continue
        require(
            status["principal_id"] == owner
            and status["tenant_id"] == ws["tenant_id"]
            and status["organization_id"] == ws["organization_id"]
            and status["workspace_id"] == wid
            and status["project"] == name
            and status["visibility"] == "private",
            "Library identity changed during inventory",
        )
        binding = status["node_id"]
        item.update(
            state="unbound"
            if binding is None
            else "bound"
            if binding == node["id"]
            else "check-node",
            classification=status["classification"],
            documents=status.get("documents"),
            revisions=status.get("revisions"),
            pending=status.get("pending"),
            sync=status["sync"],
            workspace_sync_enabled=status["workspace_sync_enabled"],
        )
    return {
        "workspace": wid,
        "slug": ws["slug"],
        "folder_matches_slug": ws["slug"] in folders,
        "projects": projects,
    }


def scopes(client, spec):
    fields(spec, "version tenant_id organization_id principal_id entries")
    require(
        spec["version"] == 1 and isinstance(spec["entries"], list) and spec["entries"],
        "Use a nonempty v1 inventory",
    )
    tenant = scalar(spec["tenant_id"])
    org = scalar(spec["organization_id"])
    owner = scalar(spec["principal_id"])
    seen = set()
    for item in spec["entries"]:
        fields(item, "workspace slug project node_id folder classification sources")
        workspace = scalar(item["workspace"])
        project = scalar(item["project"], 96)
        require(
            SLUG.fullmatch(project) and (workspace, project) not in seen,
            "Invalid or repeated mapping",
        )
        seen.add((workspace, project))
        target = client.read("workspaces/" + parse.quote(workspace, safe=""))
        require(
            target["id"] == workspace
            and target["slug"] == scalar(item["slug"])
            and target["tenant_id"] == tenant
            and target["organization_id"] == org
            and target["status"] == "active",
            "Workspace identity, organization or state differs from the inventory",
        )
        scope = {
            "workspace": workspace,
            "project": project,
            "visibility": "private",
            "organization_id": org,
        }
        status = client.read("library/status", **scope)
        node = scalar(item["node_id"], 512)
        require(
            status["workspace_id"] == workspace
            and status["project"] == project
            and status["tenant_id"] == tenant
            and status["organization_id"] == org
            and status["visibility"] == "private"
            and status["principal_id"] == owner
            and status["classification"] == item["classification"]
            and status["node_id"] == node,
            "Resolve the owner, classification or project binding before importing",
        )
        require(
            status.get("sync") is False
            and status.get("workspace_sync_enabled") is False,
            "This inventory requires an explicitly local workspace",
        )
        yield item, scope, status


class Inventory:
    def __init__(self, client, report, writes):
        self.client = client
        self.summary = {**report, "digest": identity(report)}
        self.writes = writes

    def apply(self, approved):
        require(
            approved == self.summary["digest"], "Review a fresh plan before applying it"
        )
        receipts = []
        for path, body, checksum in self.writes:
            result = self.client.write(path, body)
            require(
                result["digest"] == checksum,
                "Server receipt did not match the reviewed bytes",
            )
            receipts.append({k: result[k] for k in ("id", "revision_id", "digest")})
        return {"applied": len(receipts), "digest": approved, "receipts": receipts}


def plan(client, root, spec):
    report = {
        k: spec[k] for k in ("version", "tenant_id", "organization_id", "principal_id")
    }
    report["entries"] = []
    writes = []
    seen = set()
    size = 0
    for entry, scope, status in scopes(client, spec):
        require(
            isinstance(entry["sources"], list) and entry["sources"],
            "Every mapping must name its files",
        )
        row = {k: v for k, v in entry.items() if k != "sources"}
        row["sources"] = []
        report["entries"].append(row)
        docs = {
            d["metadata"]["source"]: d
            for d in pages(client, "library/documents", "documents", scope)
            if d["metadata"].get("origin") == "file"
        }
        ids = set()
        for data in entry["sources"]:
            fields(data, "path id title type")
            key = scalar(data["id"], 96)
            require(
                SLUG.fullmatch(key) and key not in ids, "Invalid or repeated source ID"
            )
            ids.add(key)
            title = scalar(data["title"])
            require(
                data["type"]
                in (
                    "note",
                    "source",
                    "conversation",
                    "playbook",
                    "report",
                    "reference",
                    "action-item",
                    "decision",
                ),
                "Unknown document type",
            )
            text, ino = read_source(root, entry["folder"], data["path"])
            require(ino not in seen, "One source was mapped twice")
            seen.add(ino)
            size += len(text.encode())
            require(size <= BATCH, "Split this inventory into smaller batches")
            checksum = sha(text.encode())
            item = {**data, "digest": checksum, "action": "capture"}
            row["sources"].append(item)
            source = "file:" + key
            doc = docs.get(source)
            body = dict(
                scope,
                expected_owner=status["principal_id"],
                expected_node_id=status["node_id"],
                require_local_workspace=True,
                expected_classification=status["classification"],
                content=text,
            )
            if not doc:
                body.update(
                    source=source, origin="file", title=title, type=data["type"]
                )
            else:
                require(
                    doc["type"] == data["type"] and doc["title"] == title,
                    "Resolve conflicting source identity",
                )
                history = pages(
                    client, "library/history/" + doc["id"], "revisions", scope
                )
                head = None
                for revision in history:
                    if revision["branch"] in ("master", "source"):
                        head = revision
                require(head is not None, "No source head")
                item.update(document_id=doc["id"], parent_id=head["revision_id"])
                if head["digest"] == checksum:
                    item["action"] = "unchanged"
                    continue
                require(
                    data["type"] in ("note", "source", "conversation"),
                    "Use a reviewed proposal for changed authored material",
                )
                item["action"] = "source-revisions"
                body.update(
                    parent_id=head["revision_id"], reason="Reviewed source update"
                )
            body["request_id"] = "inventory-" + identity([key, body])
            writes.append(("library/" + item["action"], body, checksum))
    return Inventory(client, report, writes)


def verified_search(client, scope, status, question, mode="lexical"):
    """Resolve evidence under the authorized scope, without following result links."""
    require(mode in ("lexical", "hybrid", "semantic"), "Unknown search mode")
    expected = {
        k: status[k]
        for k in (
            "workspace_id",
            "project",
            "tenant_id",
            "organization_id",
            "classification",
            "visibility",
        )
    }
    matches = client.read("library/search", **scope, q=scalar(question, 512), mode=mode)
    require(
        all(matches.get(k) == v for k, v in expected.items())
        and matches["visibility"] == "private",
        "Unexpected result scope",
    )
    hits = []
    for hit in matches["hits"]:
        rev, number = hit["revision_id"], hit["section"]
        require(
            isinstance(rev, str)
            and re.fullmatch(r"rev_[A-Za-z0-9_-]{1,128}", rev)
            and type(number) is int
            and 1 <= number <= 999999,
            "Invalid evidence address",
        )
        path = "library/revisions/" + rev
        params = {**scope, "section": number}
        opened = client.read(path, **params)
        section = opened["section"]
        require(
            all(opened.get(k) == v for k, v in expected.items())
            and opened["revision_id"] == rev
            and opened["document_id"] == hit["document_id"]
            and opened["digest"] == hit["digest"]
            and section["number"] == number
            and sha(section["text"].encode())
            == section["digest"]
            == hit["section_digest"]
            and hit["quote"]
            and section["text"].startswith(hit["quote"]),
            "The cited revision, source or section changed",
        )
        hits.append({**hit, "url": "/api/" + path + "?" + parse.urlencode(params)})
    return {**matches, "hits": hits, "verified_citations": len(hits)}


def ask(client, spec, question, mode="lexical"):
    return [
        {**scope, **verified_search(client, scope, status, question, mode)}
        for _, scope, status in scopes(client, spec)
    ]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("manifest", type=Path, nargs="?")
    parser.add_argument(
        "--organization", help="Organization ID for a read-only inventory"
    )
    parser.add_argument("--port", type=int, default=4200)
    group = parser.add_mutually_exclusive_group()
    group.add_argument(
        "--inventory",
        type=Path,
        metavar="ROOT",
        help="Match immediate folder names to visible workspaces without opening sources",
    )
    group.add_argument("--apply", metavar="REVIEWED_SHA256")
    group.add_argument("--ask", metavar="QUESTION")
    parser.add_argument("--mode", choices=["lexical", "hybrid", "semantic"])
    args = parser.parse_args()
    if args.mode and args.ask is None:
        parser.error("--mode requires --ask")
    try:
        if args.inventory is None:
            require(
                args.manifest and not args.organization,
                "Supply one manifest or use --inventory ROOT --organization ID",
            )
        else:
            require(
                not args.manifest and args.organization,
                "Inventory requires --organization ID and no manifest",
            )
        key_file = os.environ.get("OPTIMAL_ENGINE_API_KEY_FILE")
        key = (
            Path(key_file).read_text().strip()
            if key_file
            else os.environ.get("OPTIMAL_ENGINE_API_KEY")
        )
        client = Local(args.port, key)
        if args.inventory is not None:
            print(
                json.dumps(
                    inventory(client, args.inventory, args.organization), indent=2
                )
            )
            return 0
        path = args.manifest.resolve(strict=True)
        spec = json.loads(path.read_text(encoding="utf-8"))
        if args.ask is not None:
            result = ask(client, spec, args.ask, args.mode or "lexical")
        else:
            review = plan(client, path.parent, spec)
            result = (
                review.apply(args.apply) if args.apply is not None else review.summary
            )
        print(json.dumps(result, indent=2))
        return 0
    except (OSError, ValueError, KeyError, TypeError) as exc:
        reason = (
            str(exc)
            if type(exc) in (ValueError, AccessDenied)
            else "Check the manifest, credential and response fields"
        )
        print(
            f"Enrollment stopped. {reason}. Recheck the inventory before retrying.",
            file=sys.stderr,
        )
        return 1


if __name__ == "__main__":
    sys.exit(main())
