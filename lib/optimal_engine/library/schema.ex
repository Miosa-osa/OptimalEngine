defmodule OptimalEngine.Library.Schema do
  @moduledoc false

  # Local-only tables. A space belongs to one registered workspace, project
  # and principal (or the explicitly published team shelf). No workspace
  # transfer or replication stream may copy its underlying records.
  def migration do
    {95, "governed library: local documents, pinned evidence and reviewed releases",
     [
       {"library_spaces",
        """
        CREATE TABLE library_spaces (
          id TEXT PRIMARY KEY,
          tenant_id TEXT NOT NULL REFERENCES tenants(id),
          organization_id TEXT NOT NULL REFERENCES organizations(id),
          workspace_id TEXT NOT NULL REFERENCES workspaces(id) ON DELETE CASCADE,
          project TEXT NOT NULL,
          node_id TEXT,
          owner TEXT NOT NULL,
          classification TEXT NOT NULL,
          visibility TEXT NOT NULL CHECK (visibility IN ('private','team')),
          sequence INTEGER NOT NULL DEFAULT 0,
          UNIQUE(workspace_id, organization_id, project, visibility, owner)
        )
        """},
       {"library_documents",
        """
        CREATE TABLE library_documents (
          id TEXT PRIMARY KEY, space_id TEXT NOT NULL REFERENCES library_spaces(id) ON DELETE CASCADE,
          source_key TEXT NOT NULL, title TEXT NOT NULL, kind TEXT NOT NULL,
          master_id TEXT NOT NULL, reference_id TEXT NOT NULL, metadata TEXT NOT NULL,
          created_at TEXT NOT NULL, UNIQUE(space_id,source_key)
        )
        """},
       {"library_revisions",
        """
        CREATE TABLE library_revisions (
          id TEXT PRIMARY KEY, document_id TEXT NOT NULL REFERENCES library_documents(id) ON DELETE CASCADE,
          parent_id TEXT, branch TEXT NOT NULL, branch_key TEXT NOT NULL, seq INTEGER NOT NULL,
          content TEXT NOT NULL, digest TEXT NOT NULL, evidence TEXT NOT NULL,
          actor TEXT NOT NULL, recorded_at TEXT NOT NULL, effective_at TEXT NOT NULL,
          indexed INTEGER NOT NULL DEFAULT 0, UNIQUE(document_id,seq)
        )
        """},
       {"idx_library_branch",
        "CREATE INDEX idx_library_branch ON library_revisions(document_id,branch_key,seq)"},
       {"library_events",
        """
        CREATE TABLE library_events (
          id TEXT PRIMARY KEY, space_id TEXT NOT NULL REFERENCES library_spaces(id) ON DELETE CASCADE,
          seq INTEGER NOT NULL, actor TEXT NOT NULL, request_id TEXT NOT NULL,
          operation TEXT NOT NULL, fingerprint TEXT NOT NULL, document_id TEXT,
          details TEXT NOT NULL, response TEXT NOT NULL, recorded_at TEXT NOT NULL,
          UNIQUE(space_id,seq), UNIQUE(space_id,actor,request_id)
        )
        """},
       {"idx_library_history",
        "CREATE INDEX idx_library_history ON library_events(space_id,document_id,seq)"},
       {"library_proposals",
        """
        CREATE TABLE library_proposals (
          id TEXT PRIMARY KEY, document_id TEXT NOT NULL REFERENCES library_documents(id) ON DELETE CASCADE,
          actor TEXT NOT NULL, payload TEXT NOT NULL, status TEXT NOT NULL,
          digest TEXT NOT NULL, created_at TEXT NOT NULL
        )
        """},
       {"idx_library_review",
        "CREATE INDEX idx_library_review ON library_proposals(document_id,status)"},
       {"library_terms",
        """
        CREATE TABLE library_terms (
          id TEXT PRIMARY KEY, space_id TEXT NOT NULL REFERENCES library_spaces(id) ON DELETE CASCADE,
          term_key TEXT NOT NULL, version INTEGER NOT NULL, definition TEXT NOT NULL,
          UNIQUE(space_id,term_key,version)
        )
        """},
       {"library_labels",
        """
        CREATE TABLE library_labels (
          space_id TEXT NOT NULL REFERENCES library_spaces(id) ON DELETE CASCADE,
          normalized TEXT NOT NULL, term_key TEXT NOT NULL,
          PRIMARY KEY(space_id,normalized)
        )
        """},
       {"library_facts",
        """
        CREATE TABLE library_facts (
          id TEXT PRIMARY KEY, space_id TEXT NOT NULL REFERENCES library_spaces(id) ON DELETE CASCADE,
          subject TEXT NOT NULL REFERENCES library_terms(id) ON DELETE CASCADE,
          predicate TEXT NOT NULL, object_id TEXT NOT NULL REFERENCES library_terms(id) ON DELETE CASCADE,
          revision_id TEXT NOT NULL REFERENCES library_revisions(id) ON DELETE CASCADE,
          section_no INTEGER NOT NULL, section_digest TEXT NOT NULL,
          asserted INTEGER NOT NULL, retracted INTEGER, effective_at TEXT NOT NULL,
          UNIQUE(space_id,asserted)
        )
        """},
       {"idx_library_object",
        "CREATE INDEX idx_library_object ON library_facts(space_id,object_id,asserted)"},
       {"idx_library_subject",
        "CREATE INDEX idx_library_subject ON library_facts(space_id,subject,asserted)"},
       {"library_sections",
        """
        CREATE TABLE library_sections (
          ordinal INTEGER PRIMARY KEY, id TEXT UNIQUE NOT NULL, revision_id TEXT NOT NULL REFERENCES library_revisions(id) ON DELETE CASCADE,
          section_no INTEGER NOT NULL, title TEXT NOT NULL, content TEXT NOT NULL,
          UNIQUE(revision_id,section_no)
        )
        """},
       {"library_fts", "CREATE VIRTUAL TABLE library_fts USING fts5(title, content)"},
       {"library_fts_add",
        """
        CREATE TRIGGER library_fts_add AFTER INSERT ON library_sections BEGIN
          INSERT INTO library_fts(rowid,title,content) VALUES (new.rowid,new.title,new.content);
        END
        """},
       {"library_fts_drop",
        """
        CREATE TRIGGER library_fts_drop AFTER DELETE ON library_sections BEGIN
          DELETE FROM library_fts WHERE rowid=old.rowid;
        END
        """},
       {"library_releases",
        """
        CREATE TABLE library_releases (
          id TEXT PRIMARY KEY, document_id TEXT NOT NULL REFERENCES library_documents(id) ON DELETE CASCADE,
          revision_id TEXT NOT NULL, digest TEXT NOT NULL, approval TEXT NOT NULL, package TEXT NOT NULL,
          UNIQUE(document_id,digest)
        )
        """}
     ]}
  end

  def semantic_migration do
    {96, "library: optional local section vectors",
     [
       {"library_embeddings",
        """
        CREATE TABLE library_embeddings (
          section_id TEXT NOT NULL REFERENCES library_sections(id) ON DELETE CASCADE,
          model TEXT NOT NULL, section_digest TEXT NOT NULL, embedding TEXT NOT NULL,
          PRIMARY KEY(section_id,model)
        )
        """}
     ]}
  end
end
