// The tab holds one authenticated project. Nothing here uses storage, an
// external script, a browser speech service or a URL containing credentials.
"use strict";

const page = document.querySelector("#page");
const notice = document.querySelector("#notice");
const toolbar = document.querySelector("#toolbar");
const publishable = ["playbook", "report", "action-item", "reference"];
let token,
  scope,
  state,
  view,
  busy = false;

function el(tag, cls, ...children) {
  const item = document.createElement(tag);
  if (cls) item.className = cls;
  for (const child of children.flat(Infinity)) {
    if (child != null && child !== false) item.append(child);
  }
  return item;
}
const title = (text) => el("h2", "", text);
const sub = (text) => el("h3", "", text);
const text = (...parts) => el("p", "", ...parts);
const small = (...parts) => el("small", "", ...parts);
const pill = (value) => el("span", "pill", value);
const meta = (...parts) => el("span", "meta", ...parts);
const bold = (value) => el("strong", "", value);
const row = (...items) => el("div", "row", ...items);
const line = (...items) => el("div", "line", ...items);
const stack = (...items) => el("div", "stack", ...items);
const actions = (...items) => el("div", "actions", ...items);
const panel = (...items) => el("section", "panel stack", ...items);
const list = (items) => el("div", "list", ...items);
const more = (name, ...items) => el("details", "", el("summary", "", name), stack(...items));
const label = (name, input, note) => el("label", "", name, input, note && small(note));
const pair = (tuples) =>
  el("dl", "", ...tuples.map(([k, v]) => [el("dt", "", k), el("dd", "", v ?? "None")]));
const when = (date) => new Date(date).toLocaleString();
const newId = () => crypto.randomUUID();
const can = (grant) => state.permissions.includes(grant);
const privateView = () => scope.visibility === "private";
const currentDate = () => new Date().toISOString().slice(0, 10);
const revTitle = (r) => r.branch + " · #" + r.sequence;

function field(name, options = {}) {
  const control = el(options.multiline ? "textarea" : "input", options.className);
  control.name = name;
  control.required = options.optional !== true;
  control.autocomplete = "off";
  control.spellcheck = false;
  for (const key of ["type", "value", "min", "max", "placeholder", "pattern", "maxLength", "accept"]) {
    if (options[key] != null) control[key] = options[key];
  }
  return control;
}

function select(name, choices, selected) {
  const control = el("select");
  control.name = name;
  control.required = true;
  for (const choice of choices) {
    const [value, text] = Array.isArray(choice) ? choice : [choice, choice];
    const option = el("option", "", text);
    option.value = value;
    option.selected = value === selected;
    control.append(option);
  }
  return control;
}

function alertUser(message = "", failure = false) {
  notice.className = failure ? "error" : "";
  notice.textContent = message;
}

const messages = {
  401: "The key is missing, expired or invalid. Open the library with a current workspace key.",
  403: "Access denied. Check your account, project permission, workspace and data classification.",
  404: "That workspace or record is unavailable in this project.",
  409: "Another change came first. Reopen the record to check the latest version.",
  429: "The Engine is busy. Please wait a moment and try again.",
  503: "This operation is temporarily unavailable. Check the Engine before retrying.",
};

async function run(fn, control) {
  if (busy) return;
  busy = true;
  page.setAttribute("aria-busy", "true");
  if (control) control.disabled = true;
  alertUser();
  try {
    await fn();
  } catch (e) {
    alertUser(
      e instanceof TypeError
        ? "Could not finish the request. Check your local Engine and connection."
        : e.message,
      true
    );
  } finally {
    if (control) control.disabled = false;
    busy = false;
    page.removeAttribute("aria-busy");
  }
}

function button(name, fn, cls = "") {
  const btn = el("button", cls, name);
  btn.type = "button";
  btn.addEventListener("click", () => run(fn, btn));
  return btn;
}
const link = (name, fn) => button(name, fn, "link");

function form(name, fields, submit, cls = "") {
  const btn = el("button", "primary", name);
  btn.type = "submit";
  const node = el("form", cls, ...fields, btn);
  node.autocomplete = "off";
  node.method = "post";
  // A transport failure can be retried without duplicating the write.
  let prior, key;
  node.addEventListener("submit", (event) => {
    event.preventDefault();
    const data = Object.fromEntries(new FormData(node));
    const signature = JSON.stringify(data);
    if (prior !== signature) {
      key = newId();
      prior = signature;
    }
    run(() => submit(data, key), btn);
  });
  return node;
}

async function api(path, fields = {}, method = "GET", credential = token) {
  const data = { ...fields, ...scope };
  const options = {
    method,
    headers: { Authorization: "Bearer " + credential },
    cache: "no-store",
    redirect: "error",
    credentials: "omit",
    referrerPolicy: "no-referrer",
  };
  let url = "/api/library/" + path;
  if (method === "GET") url += "?" + new URLSearchParams(data);
  else {
    options.headers["Content-Type"] = "application/json";
    options.body = JSON.stringify(data);
  }
  const response = await fetch(url, options);
  const result = await response.json();
  if (!response.ok) {
    if (result.error === "too_many_sections") {
      throw new Error("Split this document into files of up to 1,024 sections each.");
    }
    const code = String(result.error || response.status).replaceAll("_", " ");
    throw new Error(
      (messages[response.status] || "Check the information you entered.") + " (" + code + ")"
    );
  }
  return result;
}

const write = (path, data, key = newId()) => api(path, { ...data, request_id: key }, "POST");

async function pages(path, name, fields = {}) {
  const results = [];
  let after;
  do {
    const response = await api(path, { ...fields, ...(after ? { after } : {}) });
    results.push(...response[name]);
    after = response.next;
  } while (after);
  return results;
}

async function refresh() {
  state = await api("status");
}

function show(section, ...children) {
  const nav = el("nav");
  nav.setAttribute("aria-label", "Project");
  const routes = [
    ["Documents", home],
    ["Changes", queue],
    ["Vocabulary", vocabulary],
    ["Access & indexing", overview],
  ];
  if (can("library:publish") && !privateView()) routes.push(["Receive", receive]);
  for (const [name, fn] of routes) {
    const b = button(name, fn);
    if (name === section) b.setAttribute("aria-current", "page");
    nav.append(b);
  }
  view = el("div", "stack", ...children);
  page.replaceChildren(
    stack(
      line(
        el("span", "eyebrow", state.organization_id + " / " + state.workspace_id),
        pill(privateView() ? "Private library" : "Team library")
      ),
      line(
        el("h1", "", scope.project),
        privateView() && can("write") && button("New document", create, "primary")
      )
    ),
    nav,
    view
  );
  window.scrollTo(0, 0);
}

function clearSession() {
  token = scope = state = view = null;
  document.querySelector("#login")?.reset();
  toolbar.replaceChildren();
  page.replaceChildren();
  notice.replaceChildren();
}
window.addEventListener("pagehide", clearSession);
window.addEventListener("pageshow", (event) => {
  if (event.persisted) location.reload();
});

function setupProjects(login) {
  const { workspace, visibility, token: key } = login.elements;
  const input = login.elements.project;
  const find = login.querySelector("#find-projects");
  let next, generation = 0;

  function resetProjects() {
    generation++;
    next = null;
    if (login.elements.project !== input) {
      login.elements.project.replaceWith(input);
      input.value = "";
    }
    find.textContent = "Find projects";
    alertUser();
  }

  for (const control of [workspace, visibility, key]) control.addEventListener("input", resetProjects);

  find.addEventListener("click", () => {
    if (login.elements.project !== input && !next) {
      resetProjects();
      input.focus();
      return;
    }
    if (!workspace.reportValidity() || !key.reportValidity()) return;
    run(async () => {
      const attempt = generation;
      const params = { workspace: workspace.value.trim(), visibility: visibility.value };
      if (next) params.after = next;
      const result = await api("projects", params, "GET", key.value.trim());
      if (attempt !== generation || !login.isConnected) return;
      if (!next) {
        if (!result.projects.length) {
          alertUser("No projects available. Ask your workspace administrator for a project grant.");
          return;
        }
        const picker = select("project", [["", "Choose a project"]], "");
        picker.id = input.id;
        input.replaceWith(picker);
      }
      const picker = login.elements.project;
      for (const slug of result.projects) picker.append(new Option(slug, slug));
      next = result.next;
      find.textContent = next ? "Load more projects" : "Enter a slug instead";
      picker.focus();
    }, find);
  });
}

setupProjects(document.querySelector("#login"));

document.querySelector("#login").addEventListener("submit", (event) => {
  event.preventDefault();
  const login = event.currentTarget;
  const values = new FormData(login);
  run(async () => {
    token = values.get("token").trim();
    login.elements.token.value = "";
    scope = {
      workspace: values.get("workspace").trim(),
      project: values.get("project").trim(),
      visibility: values.get("visibility"),
    };
    try {
      await refresh();
      await home();
      toolbar.append(
        meta(state.principal_id),
        button("Close library", () => {
          clearSession();
          location.reload();
        })
      );
    } catch (error) {
      scope = token = state = null;
      throw error;
    }
  }, event.submitter);
});

function overview() {
  const sem = state.semantic;
  show(
    "Access & indexing",
    el(
      "div",
      "dual",
      panel(
        title("Scope"),
        pair([
          ["Tenant", state.tenant_id],
          ["Organization", state.organization_id],
          ["Workspace", state.workspace_id],
          ["Project", scope.project],
          ["Node", state.node_id || "Unbound"],
          ["Node type", state.node_kind || "Unbound"],
          ["Owner", privateView() ? state.principal_id : "Team"],
          ["Class", state.classification],
          ["Rights", state.permissions.join(", ")],
        ])
      ),
      panel(
        title("Local index"),
        pair([
          ["Documents", state.documents],
          ["Revisions", state.revisions],
          ["Awaiting review", state.proposals],
          ["Text backlog", state.pending],
          ["Local model", sem.enabled ? sem.model : "Disabled"],
          ["Current sections", sem.indexed + " of " + sem.sections + " embedded"],
          ["Library sync", "Off"],
          ["Workspace sync", state.workspace_sync_enabled ? "On" : "Off"],
        ]),
        text(
          "The library stays on this Engine. A signed release is the only way to send an approved copy from here."
        ),
        button("Refresh", async () => {
          await refresh();
          overview();
        })
      )
    )
  );
}

async function home() {
  const docs = await pages("documents", "documents");
  docs.sort((a, b) => b.created_at.localeCompare(a.created_at));
  const q = field("q", { placeholder: "Search this project", maxLength: 512 });
  const modes = [["lexical", "Words & aliases"]];
  if (state.semantic.enabled) modes.push(["semantic", "Meaning"], ["hybrid", "Both"]);
  const results = stack();
  const search = form(
    "Search",
    [label("Ask a question or find a passage", q), label("Match by", select("mode", modes))],
    async (params) => {
      const r = await api("search", params);
      results.replaceChildren(
        line(sub(r.hits.length + " matching passages"), link("All documents", home)),
        small(
          r.fallback
            ? "Showing text matches. Local model status: " + r.fallback.replaceAll("_", " ")
            : r.mode + " · current references"
        ),
        list(
          r.hits.map((hit) =>
            button(
              [
                bold(hit.title),
                text(hit.quote),
                meta(hit.branch + " / section " + hit.section + " / " + hit.revision_id),
              ],
              () => openRevision(hit.revision_id, hit),
              "item"
            )
          )
        )
      );
    },
    "search"
  );
  results.append(
    line(sub("Documents"), meta(String(docs.length))),
    docs.length
      ? list(
          docs.map((d) =>
            button(
              [
                line(pill(d.type), small(when(d.created_at))),
                bold(d.title),
                small(d.master_id === d.reference_id ? "Original is current" : "A variation is current"),
              ],
              () => openRevision(d.reference_id),
              "item"
            )
          )
        )
      : el(
          "div",
          "empty",
          text(
            privateView()
              ? "No documents yet. Add a note or enroll a reviewed folder."
              : "No published copies yet."
          )
        )
  );
  show("Documents", search, results);
}

function create() {
  const body = field("content", {
    multiline: true,
    className: "long",
    maxLength: 1000000,
    placeholder: "Write here, paste Markdown or use your device’s dictation.",
  });
  const source = "notes/" + currentDate() + "/" + newId();
  const submit = async (data, request) => {
    const result = await write("capture", { ...data, source }, request);
    await refresh();
    await openRevision(result.revision_id);
    alertUser("Saved the original in your private library.");
  };
  show(
    "Documents",
    link("Back to documents", home),
    panel(
      title("Capture an original"),
      form(
        "Save original",
        [
          label("Title", field("title", { maxLength: 256 })),
          row(
            label("Type", select("type", ["note", "conversation", "source", "decision", ...publishable])),
            label(
              "Source",
              select("origin", [
                ["manual", "Written note"],
                ["voice", "Dictated transcript"],
              ])
            )
          ),
          label(
            "Text",
            body,
            "Headings create numbered sections. Dictation uses your device’s controls. This page receives text only."
          ),
        ],
        submit
      )
    )
  );
}

async function timeline(id) {
  const path = "history/" + id;
  const snapshot = await api(path);
  let page = snapshot;
  while (page.next) {
    page = await api(path, { after: page.next, as_of_sequence: snapshot.as_of_sequence });
    snapshot.events.push(...page.events);
    snapshot.revisions.push(...page.revisions);
  }
  return snapshot;
}

function eventView(item) {
  const d = item.details;
  const info = [
    ["By", item.actor],
    ["Recorded", when(item.recorded_at)],
    ["Effective", d.effective_at && when(d.effective_at)],
    ["Trigger", d.trigger],
    ["Reason", d.reason],
    ["Outcome", d.result || d.status],
    ["Reviewer note", d.review_note],
    ["Previous", d.previous_id || d.parent_id],
    ["Revision", d.revision_id || d.reference_id],
    ["Before", d.before_digest],
    ["After", d.after_digest],
    ["Run", d.run?.id],
    ["Agent", d.run?.agent],
  ];
  const restore =
    d.release_id &&
    can("library:publish") &&
    link("Download signed copy", () => fetchRelease(d.release_id));
  return more(
    "#" + item.sequence + " · " + item.operation + " · " + when(item.recorded_at),
    pair(info.filter(([, v]) => v)),
    restore
  );
}

async function openRevision(id, hit) {
  const rev = await api("revisions/" + id);
  const doc = rev.document;
  const history = await timeline(doc.id);
  const current = history.reference_id === id;
  const master = history.master_id === id;
  let passage;
  if (hit) {
    const pinned = await api("revisions/" + id, { section: hit.section });
    if ((hit.digest && pinned.digest !== hit.digest) || pinned.section.digest !== hit.section_digest) {
      throw new Error("The section no longer matches the citation.");
    }
    passage = panel(
      line(sub("Cited section " + hit.section), pill("Verified")),
      pre(pinned.section.text),
      meta(pinned.section.digest)
    );
  }
  const action = actions(
    can("write") && button("Propose a change", () => propose(rev, history), "primary"),
    !current && can("library:review") && button("Make current", () => choose(rev, history)),
    can("library:publish") &&
      privateView() &&
      publishable.includes(doc.type) &&
      button("Prepare release", () => prepare(rev)),
    can("library:manage") &&
      state.semantic.enabled &&
      button("Index meaning", async () => {
        let after = 0;
        do {
          const result = await write("embed", { revision_id: id, after_section: after });
          after = result.next;
        } while (after);
        await refresh();
        await openRevision(id);
        alertUser("Local semantic index updated for this revision.");
      })
  );
  const versions = list(
    [...history.revisions]
      .reverse()
      .map((r) =>
        button(
          [
            bold(revTitle(r)),
            small(when(r.recorded_at)),
            line(
              r.revision_id === doc.master_id && pill("Original"),
              r.revision_id === history.reference_id && pill("Current")
            ),
          ],
          () => openRevision(r.revision_id),
          "item"
        )
      )
  );
  const sources = (rev.evidence.evidence || []).map((e) =>
    link("View source · " + e.revision_id + " / §" + e.section, () => openRevision(e.revision_id, e))
  );
  const address = more(
    "Address & provenance",
    pair(
      [
        ["Document", doc.id],
        ["Revision", id],
        ["Parent", rev.parent_id],
        ["Digest", rev.digest],
        ["Recorded", when(rev.recorded_at)],
        ["Effective", when(rev.effective_at)],
        ["Author", rev.actor],
        ["Source", doc.metadata.source || doc.metadata.origin],
        ["Issuer", doc.metadata.issuer],
      ].filter(([, v]) => v)
    ),
    ...sources
  );
  show(
    "Documents",
    link("Back to documents", home),
    el(
      "div",
      "grid",
      stack(
        passage,
        panel(
          line(pill(doc.type), meta(revTitle(rev))),
          title(doc.title),
          small(
            (master ? "Original" : rev.branch === "source" ? "Source update" : "Variation") +
              (current ? " · Current reference" : " · Historical copy") +
              " · " +
              when(rev.effective_at)
          ),
          action,
          el("hr"),
          el("article", "reading", rev.content),
          address
        ),
        panel(title("Change history"), ...history.events.reverse().map(eventView))
      ),
      stack(line(sub("Versions"), meta(history.revisions.length + " saved")), versions)
    )
  );
}

function choose(rev, history) {
  show(
    "Documents",
    link("Back to revision", () => openRevision(rev.revision_id)),
    panel(
      title("Change the current reference"),
      text(rev.document.title),
      pair([
        ["From", history.reference_id],
        ["To", rev.revision_id],
      ]),
      pre(rev.content),
      form(
        "Confirm reference",
        [label("Reason", field("reason", { maxLength: 2048 }))],
        async (data, key) => {
          await write(
            "reference",
            { ...data, expected_reference: history.reference_id, revision_id: rev.revision_id },
            key
          );
          await refresh();
          await openRevision(rev.revision_id);
          alertUser("Current reference changed. The original and earlier citations are intact.");
        }
      )
    )
  );
}
const pre = (content) => el("pre", "", content);

async function evidenceFields(preferred) {
  const docs = await pages("documents", "documents");
  if (!docs.length) throw new Error("Capture a source before citing it.");
  const d = select(
    "evidence_document",
    docs.map((item) => [item.id, item.title]),
    preferred?.document_id
  );
  const rev = select("evidence_revision", []);
  const section = field("evidence_section", { type: "number", min: 1, max: 1024, value: 1 });
  const excerpt = el("small", "");
  let generation = 0;
  const load = async () => {
    const request = ++generation;
    excerpt.textContent = "";
    rev.replaceChildren();
    const key = d.value;
    const history = await timeline(key);
    if (request !== generation || key !== d.value) return;
    const ctrl = select(
      "revision",
      history.revisions.map((r) => [r.revision_id, revTitle(r)]),
      key === preferred?.document_id ? preferred.revision_id : history.reference_id
    );
    rev.replaceChildren(...ctrl.childNodes);
    section.value = 1;
    excerpt.textContent = "";
  };
  await load();
  d.addEventListener("change", () => load().catch((e) => alertUser(e.message, true)));
  for (const node of [rev, section])
    node.addEventListener("input", () => {
      if (rev.value) generation++;
      excerpt.textContent = "";
    });
  return stack(
    label("Source document", d),
    row(label("Exact revision", rev), label("Section", section)),
    link("Check cited passage", async () => {
      if (!rev.value || !section.reportValidity()) return;
      const request = generation;
      const read = await api("revisions/" + rev.value, { section: section.value });
      if (request === generation) excerpt.textContent = read.section.text;
    }),
    excerpt
  );
}
const evidence = (data) => ({
  revision_id: data.evidence_revision,
  section: Number(data.evidence_section),
});

async function propose(rev, history) {
  const source = await evidenceFields(rev);
  const body = field("content", { multiline: true, value: rev.content, className: "long" });
  const branch = field("branch", {
    maxLength: 96,
    placeholder: "e.g. Weekend coverage",
    value: ["master", "source"].includes(rev.branch) ? "" : rev.branch,
  });
  show(
    "Changes",
    link("Back to revision", () => openRevision(rev.revision_id)),
    panel(
      title("Propose a variation"),
      text(
        "Change Agent will pin the parent and evidence for review. The current reference stays in place."
      ),
      meta(rev.document.title + " / " + revTitle(rev)),
      form(
        "Review proposal",
        [
          label("Variation name", branch),
          label("Proposed text", body),
          row(
            label("What triggered the change?", field("trigger", { maxLength: 96 })),
            label("Why is it needed?", field("reason", { maxLength: 2048 }))
          ),
          sub("Supporting evidence"),
          source,
        ],
        async (data, key) => {
          const created = await write(
            "proposals",
            {
              parent_id: rev.revision_id,
              expected_reference: history.reference_id,
              branch: data.branch,
              content: data.content,
              reason: data.reason,
              trigger: data.trigger,
              evidence: [evidence(data)],
            },
            key
          );
          await refresh();
          await preview(created.proposal_id);
        }
      )
    )
  );
}

async function queue(status = "pending") {
  const proposals = await pages("proposals", "proposals", { status });
  const tabs = el("div", "tabs");
  for (const s of ["pending", "approved", "rejected"]) {
    const b = button(s[0].toUpperCase() + s.slice(1), () => queue(s));
    b.setAttribute("aria-pressed", String(s === status));
    tabs.append(b);
  }
  show(
    "Changes",
    line(title("Change Agent"), tabs),
    proposals.length
      ? list(
          proposals.map((p) =>
            button(
              [bold(p.title), small(p.actor + " · " + when(p.created_at)), meta(p.proposal_id)],
              () => preview(p.proposal_id),
              "item"
            )
          )
        )
      : el("div", "empty", text("No " + status + " proposals."))
  );
}

async function preview(id) {
  const p = await api("proposals/" + id);
  const change = p.diff[0];
  const decisions = can("library:review") && p.status === "pending";
  const note = field("note", { optional: true, maxLength: 2048 });
  const decide = async (decision) => {
    const result = await write("review", {
      proposal_id: id,
      digest: p.digest,
      decision,
      ...(note.value ? { note: note.value } : {}),
    });
    await refresh();
    if (result.revision_id) {
      await openRevision(result.revision_id);
      alertUser("Variation approved. Choose Make current to move the reference.");
    } else {
      await queue();
      alertUser("Proposal rejected. No revision was added.");
    }
  };
  const stale = p.reference_id !== p.expected_reference;
  show(
    "Changes",
    link("Back to changes", queue),
    panel(
      line(title(p.branch), pill(p.status)),
      text(p.reason),
      pair([
        ["Trigger", p.trigger],
        ["Proposed by", p.run.delegated_by],
        ["Agent", p.run.agent],
        ["Starts at", "Line " + change.from_line],
      ]),
      el(
        "div",
        "dual",
        stack(sub("Before"), el("pre", "remove", change.before.join("\n"))),
        stack(sub("Proposed"), el("pre", "add", change.after.join("\n")))
      ),
      more("Full proposed text", pre(p.content), meta(p.digest)),
      sub("Pinned evidence"),
      ...p.evidence.map((e) =>
        stack(
          pre(e.text),
          link("Open source · §" + e.section, () => openRevision(e.revision_id, e))
        )
      ),
      stale && text("The current reference changed. Check it before preparing a new proposal."),
      decisions && label("Review note (optional)", note),
      decisions &&
        actions(
          !stale && button("Approve variation", () => decide("approve"), "primary"),
          button("Reject proposal", () => decide("reject"))
        )
    )
  );
}

async function vocabulary() {
  const graph = await api("graph");
  const terms = await pages("terms", "terms");
  const termList = terms.length
    ? list(
        terms.map((t) =>
          button(
            [
              line(bold(t.label), pill(t.type)),
              text(t.definition),
              small("v" + t.version + (t.aliases.length ? " · " + t.aliases.join(", ") : "")),
            ],
            () => termView(t),
            "item"
          )
        )
      )
    : text("This project has no defined terms.");
  const types = Object.entries(graph.relationships).map(([predicate, types]) =>
    more(
      predicate,
      pair([
        ["From", types.subject.join(", ")],
        ["To", types.object.join(", ")],
      ])
    )
  );
  show(
    "Vocabulary",
    line(
      title("Project vocabulary"),
      can("library:manage") && button("Define a term", () => defineTerm(graph.types))
    ),
    el(
      "div",
      "grid",
      termList,
      panel(
        sub("Allowed relationships"),
        text("Each fact requires a source passage. A rule determines which kinds of terms it can connect."),
        ...types
      )
    )
  );
}

function defineTerm(types, old) {
  show(
    "Vocabulary",
    link("Back to vocabulary", vocabulary),
    panel(
      title(old ? "Revise definition" : "Define a term"),
      form(
        "Save definition",
        [
          row(
            label("Preferred label", field("label", { value: old?.label, maxLength: 128 })),
            label("Type", select("type", types))
          ),
          old
            ? meta("Permanent key · " + old.key)
            : label(
                "Permanent key",
                field("key", {
                  pattern: "[a-z0-9]+(-[a-z0-9]+)*",
                  maxLength: 96,
                  placeholder: "client-onboarding",
                })
              ),
          label(
            "Aliases",
            field("aliases", { value: old?.aliases.join(", "), optional: true }),
            "Separate alternate names with commas. Previous labels stay reserved for this term."
          ),
          label(
            "Definition",
            field("definition", { multiline: true, value: old?.definition, maxLength: 2048 })
          ),
        ],
        async (data, key) => {
          const term = await write(
            "terms",
            {
              ...data,
              key: old?.key || data.key,
              expected_version: old?.version || 0,
              aliases: data.aliases
                .split(",")
                .map((s) => s.trim())
                .filter(Boolean),
            },
            key
          );
          await termView(term);
        }
      )
    )
  );
}

async function termView(term) {
  const graph = await api("graph", { id: term.id });
  const origin = graph.nodes.find((t) => t.id === term.id);
  const edges = [];
  let part = graph;
  for (;;) {
    for (const edge of part.edges) {
      const from = part.nodes.find((t) => t.id === edge.subject);
      const to = part.nodes.find((t) => t.id === edge.object);
      edges.push(
        panel(
          line(
            link(from.label, () => termView(from)),
            pill(edge.predicate),
            link(to.label, () => termView(to))
          ),
          small("Effective " + when(edge.effective_at)),
          link("Verify source · §" + edge.evidence.section, () =>
            openRevision(edge.evidence.revision_id, edge.evidence)
          ),
          can("library:manage") &&
            more(
              "Retract this fact",
              form(
                "Confirm retraction",
                [label("Reason", field("reason", { maxLength: 2048 }))],
                async (data, key) => {
                  await write("retract", { id: edge.id, reason: data.reason }, key);
                  await termView(origin);
                }
              )
            )
        )
      );
    }
    if (!part.next) break;
    part = await api("graph", { id: term.id, as_of_sequence: graph.as_of_sequence, after: part.next });
  }
  const latest = await api("terms", { key: origin.key });
  const jump = async (version) => termView(await api("terms", { key: origin.key, version }));
  show(
    "Vocabulary",
    link("Back to vocabulary", vocabulary),
    panel(
      line(title(origin.label), pill(origin.type)),
      text(origin.definition),
      meta(origin.key + " · v" + origin.version),
      actions(
        origin.version > 1 && link("Previous definition", () => jump(origin.version - 1)),
        latest.version !== origin.version && link("Latest definition", () => termView(latest)),
        latest.id === origin.id &&
          can("library:manage") &&
          button("Revise definition", () => defineTerm([origin.type], origin)),
        can("library:manage") && button("Record fact", () => recordFact(origin), "primary")
      )
    ),
    sub("Connections at sequence " + graph.as_of_sequence),
    edges.length ? edges : text("No active relationships for this version.")
  );
}

async function recordFact(from) {
  const graph = await api("graph");
  const terms = await pages("terms", "terms");
  const options = Object.entries(graph.relationships).flatMap(([rel, rule]) =>
    !rule.subject.includes(from.type)
      ? []
      : terms
          .filter((t) => rule.object.includes(t.type) && t.key !== from.key)
          .map((t) => [rel + " " + t.id, rel + " → " + t.label + " · v" + t.version])
  );
  if (!options.length)
    throw new Error(
      "Define a compatible second term first. The vocabulary lists the allowed relationships."
    );
  const source = await evidenceFields();
  show(
    "Vocabulary",
    link("Back to term", () => termView(from)),
    panel(
      title("Record a relationship"),
      sub(from.label),
      form(
        "Record fact",
        [label("Relation and target", select("relation", options)), source],
        async (data, key) => {
          const [predicate, object] = data.relation.split(" ");
          await write("facts", { subject: from.id, predicate, object, evidence: evidence(data) }, key);
          await termView(from);
        }
      )
    )
  );
}

function parseJson(str) {
  try {
    return JSON.parse(str);
  } catch {
    throw new Error("That file or identity is not valid JSON.");
  }
}

async function prepare(rev) {
  const docs = (await pages("documents", "documents")).filter(
    (d) => d.id !== rev.document.id && publishable.includes(d.type)
  );
  const options = docs.map((d) =>
    el(
      "label",
      "check",
      field("attachments", { type: "checkbox", optional: true, value: d.reference_id }),
      d.title + " · " + d.reference_id
    )
  );
  const attachmentList = el("div", "list", ...options);
  const build = async (data) => {
    const destination = parseJson(data.destination);
    const attachments = Array.from(attachmentList.querySelectorAll(":checked"), (box) => box.value);
    if (attachments.length > 8) throw new Error("Choose at most eight attachments.");
    const selected = { destination, attachments, revision_id: rev.revision_id };
    const plan = await write("release-plan", selected);
    const selection = plan.selection;
    show(
      "Documents",
      link("Back to selection", () => prepare(rev)),
      panel(
        title("Review the exact copy"),
        text("Anyone with this file can read it. Use a secure transfer method."),
        pair([
          ["Organization", destination.organization_id],
          ["Workspace", destination.workspace_id],
          ["Project", destination.project],
          ["Recipient key", destination.fingerprint],
        ]),
        ...[selection.document, ...selection.attachments].map((item) =>
          stack(sub(item.title), pill(item.type), pre(item.content), meta(item.digest))
        ),
        form(
          "Approve and sign copy",
          [label("Reason for sharing", field("reason", { maxLength: 2048 }))],
          async (data, key) => {
            const sent = await write(
              "release",
              { ...selected, approved_digest: plan.digest, reason: data.reason },
              key
            );
            show(
              "Documents",
              link("Back to revision", () => openRevision(rev.revision_id)),
              panel(
                title("Signed copy ready"),
                text(
                  "No file has been sent. Provide the fingerprint and digest over a separate, trusted channel."
                ),
                pair([
                  ["Sender fingerprint", sent.issuer],
                  ["Approved digest", sent.digest],
                ]),
                button("Download signed copy", () => fetchRelease(sent.release_id), "primary")
              )
            );
          }
        )
      )
    );
  };
  show(
    "Documents",
    link("Back to revision", () => openRevision(rev.revision_id)),
    panel(
      title("Prepare a release"),
      text(rev.document.title),
      meta(rev.revision_id),
      form(
        "Review exact copy",
        [
          label(
            "Team identity",
            field("destination", { multiline: true }),
            "Copy the identity from Receive in the intended team project."
          ),
          docs.length && docs.length > 0
            ? more(
                "Choose attachments (up to 8)",
                text("Only the checked reference revisions travel with the document."),
                attachmentList
              )
            : null,
        ],
        build
      )
    )
  );
}

async function fetchRelease(id) {
  const envelope = await api("releases/" + id);
  const file = new Blob([JSON.stringify(envelope)], { type: "application/json" });
  const address = URL.createObjectURL(file);
  const a = el("a");
  a.href = address;
  a.download = id + ".json";
  a.click();
  setTimeout(() => URL.revokeObjectURL(address), 1500);
}

async function receive() {
  const identity = await write("identity", {});
  show(
    "Receive",
    panel(
      title("Team identity"),
      text("Give this identity to the publisher so the release is bound to this exact project."),
      pre(JSON.stringify(identity, null, 2))
    ),
    panel(
      title("Receive a signed copy"),
      text(
        "Verify the sender fingerprint and approval digest separately before importing. Private drafts and source paths stay on the sender’s Engine."
      ),
      form(
        "Verify and import",
        [
          label("Release file", field("file", { type: "file", accept: ".json" })),
          label("Trusted sender fingerprint", field("trusted_issuer")),
          label("Approved digest", field("approved_digest")),
        ],
        async (data, key) => {
          if (data.file.size > 3000000) throw new Error("Release file too large.");
          const envelope = parseJson(await data.file.text());
          const receipt = await write(
            "receive",
            {
              envelope,
              trusted_issuer: data.trusted_issuer.trim(),
              approved_digest: data.approved_digest.trim(),
            },
            key
          );
          await refresh();
          await openRevision(receipt.revision_id);
          const count = receipt.attachments.length;
          const extra = count ? " with " + count + (count === 1 ? " attachment" : " attachments") : "";
          alertUser(
            "Verified the signature, destination and content. Imported the approved copy" + extra + "."
          );
        }
      )
    )
  );
}
