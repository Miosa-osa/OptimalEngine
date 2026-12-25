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

    def scan(self):
        return lib.plan(self.client, self.root, self.manifest)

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
