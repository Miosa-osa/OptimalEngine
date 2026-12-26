import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { z } from "zod";
import { engine } from "../client.js";
import { engineFailure, jsonResult } from "./result.js";

const scope = {
  workspace: z.string().min(1).describe("Exact workspace ID from the library inventory."),
  project: z.string().regex(/^[a-z0-9]+(-[a-z0-9]+)*$/),
  visibility: z.enum(["private", "team"]).default("private"),
};
const revision = z.string().regex(/^rev_[a-zA-Z0-9_-]+$/);
const documentId = z.string().regex(/^doc_[a-zA-Z0-9_-]+$/);
const section = z.number().int().positive().max(1024);
const asOf = z.number().int().nonnegative().optional();

async function result(work: Promise<unknown>) {
  try {
    return jsonResult(await work);
  } catch (err) {
    engineFailure(err);
  }
}

/** Agents can prepare an edit. Selecting, reviewing and transferring stay with people. */
export function registerLibrary(server: McpServer): void {
  server.tool("library_projects", "Find the project slugs this key can read in a workspace. Pass next as after for another page.",
    {workspace: scope.workspace, visibility: scope.visibility, after: scope.project.optional()},
    async (p) => result(engine.library("projects",p)));
  server.tool("library_list", "Browse the library in one project. Follow the next cursor until it is null.",
    {...scope, type: z.string().optional(), after: z.string().optional()},
    async (p) => result(engine.library("documents",p)));
  server.tool("library_search", "Find quoted sections of selected references. Cite the returned revision and section. Include history only on request.",
    {...scope, q: z.string().min(1).max(512), mode: z.enum(["lexical", "hybrid", "semantic"]).optional(), history: z.boolean().default(false)},
    async (p) => result(engine.library("search",p)));
  server.tool("library_open", "Open a specific revision or cited section, even when the reference moved.",
    {...scope, revision_id: revision, section: section.optional()},
    async ({revision_id,...p}) => result(engine.library("revisions/"+revision_id,p)));
  server.tool("library_history", "Trace a document through its recorded changes. Supply a sequence to inspect an earlier selection.",
    {...scope, document_id: documentId, as_of_sequence: asOf, after: asOf},
    async ({document_id,...p}) => result(engine.library("history/"+document_id,p)));
  server.tool("library_graph", "Inspect relationship types, a term's evidence or the provenance of a document.",
    {...scope, id:z.string().regex(/^(doc|term)_[a-zA-Z0-9_-]+$/).optional(), as_of_sequence:asOf, after:asOf},
    async (p) => result(engine.library("graph",p)));
  server.tool("library_terms", "Look up a label or list the project's vocabulary. The term ID identifies a specific version.",
    {...scope, label:z.string().optional(), after:z.string().optional()},
    async (p) => result(engine.library("terms",p)));
  server.tool("library_propose", "Prepare an evidence-linked variation for human review. Reuse the request ID only for an identical retry. This never approves or publishes.",
    {...scope, request_id:z.string().min(1).max(128), parent_id:revision, expected_reference:revision,
      branch:z.string().min(1).max(96), reason:z.string().min(1).max(2048),trigger:z.string().min(1).max(96),
      content:z.string().min(1),evidence:z.array(z.object({revision_id:revision,section})).min(1).max(32)},
    async (p)=> result(engine.proposeLibraryChange(p)));
}
