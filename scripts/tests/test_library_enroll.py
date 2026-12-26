import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock

from scripts import library_enroll as lib


class Enrollment(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.folder = self.root / "notes"
        self.folder.mkdir()
        self.source = self.folder / "hello.md"
        self.source.write_bytes(b"# Desk\r\nPrivate unprinted text.\r\n")
        self.item = {
            "path": "hello.md",
            "id": "desk-log",
            "title": "Dispatch",
            "type": "note",
        }
        self.mapping = {
            "workspace": "default:ops",
            "slug": "ops",
            "project": "dispatch",
            "node_id": "node:dispatch",
            "folder": "notes",
            "classification": "internal",
            "sources": [self.item],
        }
        self.manifest = {
            "version": 1,
            "tenant_id": "default",
            "organization_id": "default",
            "principal_id": "user:owner",
            "entries": [self.mapping],
        }
        self.status = {
            "tenant_id": "default",
            "organization_id": "default",
            "principal_id": "user:owner",
            "classification": "internal",
            "node_id": "node:dispatch",
            "visibility": "private",
            "workspace_id": "default:ops",
            "project": "dispatch",
            "workspace_sync_enabled": False,
            "sync": False,
        }
        self.client = Mock()
        self.client.read.side_effect = self.response

    def response(self, path, **kwargs):
        if path == "workspaces/default%3Aops":
            return {
                "id": "default:ops",
                "slug": "ops",
                "status": "active",
                "organization_id": "default",
                "tenant_id": "default",
            }
        if path == "library/status":
            return self.status
        if path == "library/documents":
            return {"documents": []}
        raise AssertionError(path)

    def discovery(self, path, **params):
        if path == "version":
            return {"capabilities": ["governed_library_v1"], "version": "0.6.0"}
        if path == "auth/whoami":
            return {
                "authenticated": True,
                "tenant_id": "default",
                "principal_id": "user:owner",
                "workspace_scope": ["default:ops"],
                "scopes": ["read"],
            }
        if path == "workspaces":
            if params.get("offset", 0) == 0:
                return {
                    "workspaces": [
                        {
                            "id": "default:unavailable",
                            "tenant_id": "default",
                            "organization_id": "default",
                            "slug": "unavailable",
                            "status": "active",
                        }
                    ],
                    "pagination": {"has_more": True},
                }
            return {
                "workspaces": [self.response("workspaces/default%3Aops")],
                "pagination": {"has_more": False},
            }
        if path == "workspace":
            self.assertEqual(params["workspace"], "default:ops")
            return {
                "nodes": [
                    {
                        "id": "node:dispatch",
                        "slug": "dispatch",
                        "kind": "operation",
                        "status": "active",
                    },
                    {
                        "id": "person:1",
                        "slug": "person",
                        "kind": "person",
                        "status": "active",
                    },
                    {
                        "id": "node:archived",
                        "slug": "old",
                        "kind": "project",
                        "status": "archived",
                    },
                ]
            }
        return self.response(path, **params)

    def test_inventory_reconciles_scoped_folders_and_bindings_without_opening_sources(
        self,
    ):
        self.client.read.side_effect = self.discovery
        (self.root / "ops").mkdir()
        (self.root / "ignored").symlink_to(self.root / "ops")
        (self.root / ".private").mkdir()
        report = lib.inventory(self.client, self.root, "default")
        self.assertEqual(report["folder_count"], 2)
        self.assertEqual(report["unmatched_folders"], ["notes"])
        self.assertEqual(len(report["workspaces"]), 1)
        self.assertEqual(report["workspaces"][0]["projects"][0]["state"], "bound")
        self.assertNotIn("hello.md", json.dumps(report))
        self.assertNotIn("unavailable", json.dumps(report))
        self.assertNotIn("person:1", json.dumps(report))
        self.assertNotIn("archived", json.dumps(report))
        self.client.write.assert_not_called()
        self.status["node_id"] = None
        report = lib.inventory(self.client, self.root, "default")
        self.assertEqual(report["workspaces"][0]["projects"][0]["state"], "unbound")

    def test_inventory_rejects_wrong_engine_or_owner(self):
        for path, response, reason in [
            ("version", {"version": "0.5.0"}, "governed_library_v1"),
            ("auth/whoami", {"authenticated": False}, "credential"),
        ]:
            self.client.read.side_effect = (
                lambda p, answer=response, route=path, **kwargs: (
                    answer if p == route else self.discovery(p, **kwargs)
                )
            )
            with self.assertRaisesRegex(ValueError, reason):
                lib.inventory(self.client, self.root, "default")
        self.status["principal_id"] = "user:another"
        self.client.read.side_effect = self.discovery
        with self.assertRaisesRegex(ValueError, "identity"):
            lib.inventory(self.client, self.root, "default")
        self.client.write.assert_not_called()

    def test_inventory_distinguishes_denied_access_from_an_empty_shelf(self):
        def visible(path, **kwargs):
            if path == "library/status":
                raise lib.AccessDenied("restricted")
            return self.discovery(path, **kwargs)

        self.client.read.side_effect = visible
        report = lib.inventory(self.client, self.root, "default")
        item = report["workspaces"][0]["projects"][0]
        self.assertEqual(item["state"], "denied")
        self.assertNotIn("documents", item)
        self.client.write.assert_not_called()

    def test_local_retries_only_an_explicit_engine_rate_limit(self):
        import io
        from unittest.mock import patch
        from urllib.error import HTTPError

        def throttled():
            return HTTPError(
                "http://127.0.0.1",
                429,
                "slow",
                {},
                io.BytesIO(b'{"error":"rate_limited","retry_after_ms":204}'),
            )

        api = lib.Local(14390, "synthetic")
        api.opener = Mock()
        api.opener.open.side_effect = [throttled(), io.BytesIO(b'{"ok":true}')]
        with patch("time.sleep") as pause:
            self.assertTrue(api.write("library/capture", {"request_id": "one"})["ok"])
            self.assertTrue(0.204 <= pause.call_args.args[0] <= 1.0)
        self.assertIs(
            api.opener.open.call_args_list[0].args[0],
            api.opener.open.call_args_list[1].args[0],
        )
        api.opener.open.side_effect = (throttled() for _ in range(10))
        with patch("time.sleep") as pause, self.assertRaisesRegex(ValueError, "429"):
            api.read("library/status")
        self.assertLessEqual(pause.call_count, 4)
        api.opener.open.side_effect = HTTPError(
            "http://127.0.0.1", 401, "expired", {}, io.BytesIO(b"")
        )
        with self.assertRaisesRegex(ValueError, "401"), patch("time.sleep") as pause:
            api.read("library/status")
        pause.assert_not_called()

    def test_benchmark_counts_backpressure_in_the_measured_request(self):
        import io
        from unittest.mock import patch
        from urllib.error import HTTPError

        from benchmarks.scripts.library_benchmark import Client

        client = Client(14390, "synthetic")
        client.opener = Mock()
        client.opener.open.side_effect = [
            HTTPError(
                "http://127.0.0.1",
                429,
                "slow",
                {},
                io.BytesIO(b'{"error":"rate_limited","retry_after_ms":204}'),
            ),
            HTTPError("http://127.0.0.1", 200, "ok", {}, io.BytesIO(b'{"ok":true}')),
        ]
        with patch("time.sleep") as pause:
            self.assertTrue(client.call("library/status")[0]["ok"])
        self.assertEqual(client.rate_retries, 1)
        self.assertEqual(pause.call_count, 1)

    def scan(self):
        return lib.plan(self.client, self.root, self.manifest)

    def test_ask_checks_every_citation_against_scope_and_section_bytes(self):
        text = self.source.read_bytes().decode()
        hit = {
            "revision_id": "rev_123",
            "document_id": "doc_123",
            "digest": lib.sha(text.encode()),
            "section": 1,
            "section_digest": lib.sha(text.encode()),
            "quote": text[:8],
            "url": "https://invalid.example/path",
        }
        opened = {
            **self.status,
            "revision_id": "rev_123",
            "document_id": "doc_123",
            "digest": hit["digest"],
            "section": {"number": 1, "text": text, "digest": hit["section_digest"]},
        }

        def reply(path, **params):
            if path == "library/search":
                self.assertEqual(params["mode"], "hybrid")
                return {
                    **self.status,
                    "hits": [hit],
                    "mode": "lexical",
                    "fallback": "disabled",
                }
            if path == "library/revisions/rev_123":
                self.assertEqual(params["section"], 1)
                self.assertEqual(params["workspace"], "default:ops")
                return opened
            return self.response(path, **params)

        self.client.read.side_effect = reply
        results = lib.ask(self.client, self.manifest, "Desk", mode="hybrid")
        self.assertEqual(results[0]["verified_citations"], 1)
        self.assertEqual(results[0]["fallback"], "disabled")
        self.assertTrue(
            results[0]["hits"][0]["url"].startswith("/api/library/revisions/rev_123?")
        )
        for change in [
            {"document_id": "doc_changed"},
            {"digest": "other"},
            {"workspace_id": "other"},
            {"classification": "restricted"},
            {"section": {**opened["section"], "number": 2}},
            {"section": {**opened["section"], "text": text.rstrip()}},
        ]:
            with self.subTest(change), self.assertRaises(ValueError):
                original = opened.copy()
                try:
                    opened.update(change)
                    lib.ask(self.client, self.manifest, "Desk", mode="hybrid")
                finally:
                    opened.update(original)
        self.client.write.assert_not_called()

    def test_read_only_plan_is_bound_to_bytes_owner_and_target(self):
        first = self.scan()
        self.client.write.assert_not_called()
        self.assertNotIn("Private unprinted", json.dumps(first.summary))
        self.assertEqual(first.summary, self.scan().summary)
        self.source.write_text("changed")
        with self.assertRaises(ValueError):
            self.scan().apply(first.summary["digest"])
        self.client.write.assert_not_called()
        for name, value in [
            ("principal_id", "user:another"),
            ("organization_id", "elsewhere"),
            ("workspace_sync_enabled", True),
            ("node_id", "wrong"),
        ]:
            prev = self.status[name]
            self.status[name] = value
            with self.assertRaises(ValueError):
                self.scan()
            self.status[name] = prev

    def test_plan_checks_the_section_budget_before_any_write(self):
        for header in ["# Heading\n", "######\tHeading\r\n"]:
            self.source.write_text(header * 1024)
            self.scan()
            self.source.write_text("Preface\n" + header * 1024)
            with self.assertRaisesRegex(ValueError, "1,024 sections"):
                self.scan()
            self.source.write_text(header * 1025)
            with self.assertRaisesRegex(ValueError, "1,024 sections"):
                self.scan()
        self.client.write.assert_not_called()

    def test_crlf_is_preserved_and_unchanged_file_is_a_noop(self):
        first = self.scan()
        self.client.write.return_value = {
            "id": "doc_1",
            "revision_id": "rev_1",
            "digest": lib.sha(self.source.read_bytes()),
        }
        first.apply(first.summary["digest"])
        path, body = self.client.write.call_args.args
        self.assertEqual(path, "library/capture")
        self.assertEqual(body["content"].encode(), self.source.read_bytes())
        self.assertTrue(body["require_local_workspace"])
        self.assertNotIn(str(self.folder), str(body))

        def with_existing(path, **kwargs):
            if path == "library/documents":
                return {
                    "documents": [
                        {
                            "metadata": {"source": body["source"], "origin": "file"},
                            "type": "note",
                            "id": "doc_1",
                            "title": "Dispatch",
                        }
                    ]
                }
            if path == "library/history/doc_1":
                return {
                    "revisions": [
                        {
                            "branch": "master",
                            "revision_id": "rev_1",
                            "digest": lib.sha(self.source.read_bytes()),
                        }
                    ]
                }
            return self.response(path, **kwargs)

        self.client.read.side_effect = with_existing
        other = self.folder / "renamed.md"
        self.source.rename(other)
        self.source = other
        self.item["path"] = "renamed.md"
        second = self.scan()
        self.assertEqual(
            second.summary["entries"][0]["sources"][0]["action"], "unchanged"
        )
        second.apply(second.summary["digest"])
        self.assertEqual(self.client.write.call_count, 1)

    def test_denies_ambiguous_duplicate_and_nontext_inputs(self):
        self.manifest["entries"].append(dict(self.mapping))
        with self.assertRaises(ValueError):
            self.scan()
        self.manifest["entries"].pop()
        (self.folder / "alias.md").symlink_to(self.source)
        (self.folder / "hidden").symlink_to(self.folder)
        for path in [
            "../hello.md",
            ".private.md",
            "alias.md",
            "hidden/hello.md",
            "/var/notes.md",
            "hello.pdf",
            "hello.md:stream",
            "../notes/hello.md",
            "file.overview.md",
        ]:
            self.item["path"] = path
            with self.assertRaises(ValueError, msg=path):
                self.scan()
        self.client.write.assert_not_called()

    def test_empty_and_duplicate_ids_never_reach_a_write(self):
        self.mapping["sources"] = []
        with self.assertRaises(ValueError):
            self.scan()
        self.mapping["sources"] = [self.item, self.item]
        with self.assertRaises(ValueError):
            self.scan()
        self.client.write.assert_not_called()
