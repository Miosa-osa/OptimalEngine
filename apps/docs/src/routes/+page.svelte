<script lang="ts">
  import CodeBlock from '$lib/components/CodeBlock.svelte';
  import { source } from '$lib/source';

  const check = 'proof_dir=$(mktemp -d)\nDATA="${proof_dir:?}" PORT=4211 \\\n  scripts/proof-engine-only.sh';

  const groups = [
    {
      title: 'Get started',
      links: [
        ['Build tools and setup', 'GETTING_STARTED.md', 'local compile elixir otp mix prerequisites install'],
        ['Run from source or Docker', 'docs/guides/quickstart.md', 'quickstart authenticated backup'],
        ['Create a workspace', 'docs/guides/first-workspace-story.md', 'first project import'],
        ['Import files and conversations', 'docs/guides/integrations-and-imports.md', 'source integration'],
      ],
    },
    {
      title: 'Organize knowledge',
      links: [
        ['Project libraries', 'docs/guides/governed-library.md', 'library access project grants approval private team transfer permissions'],
        ['Review a playbook change', 'docs/guides/library-walkthrough.md', 'library history change agent graph citation taxonomy ontology playbook review'],
        ['Names and aliases', 'docs/guides/naming-and-aliases.md', 'organization tenant scope workspace naming conventions'],
        ['Search and retrieval', 'docs/reference/search-architecture.md', 'context memory rag embeddings lexical vector hybrid'],
      ],
    },
    {
      title: 'Build and integrate',
      links: [
        ['HTTP API reference', 'docs/reference/api.md', 'routes endpoints REST'],
        ['CLI and MCP tools', 'docs/guides/cli.md', 'client agent command line'],
        ['One delivery, three interfaces', 'docs/guides/multiple-organizations.md#one-delivery-three-interfaces', 'web mobile app assistant data layer grants permissions dashboard driver workspace multi tenant organizations governance'],
        ['App data API', 'docs/guides/app-data-api.md', 'application database schema collections transactions files change feed'],
        ['Authentication and permissions', 'docs/guides/interfaces-and-publishing.md#api-grants-and-identity', 'keys api key security access grants scopes labels'],
      ],
    },
    {
      title: 'Explore the architecture',
      links: [
        ['Engine structure', 'docs/architecture/ENGINE-STRUCTURE.md', 'system topology hierarchy organizations tenants workspaces storage'],
        ['Storage and projections', 'docs/architecture/STORAGE-AND-PROJECTION-MAP.md', 'SQLite database graph RocksDB ETS PostgreSQL files'],
        ['Signal theory', 'docs/concepts/signal-theory.md', 'classification intake'],
        ['Claims and reviewed facts', 'docs/guides/reconstructive-memory-and-optimality.md', 'memory evidence'],
      ],
    },
    {
      title: 'Operate an Engine',
      links: [
        ['Deployment and recovery', 'docs/guides/installation-and-deployment.md', 'backups audit install restore recovery self-hosted'],
        ['Managed Engine', 'docs/guides/miosa-managed-engine.md', 'miosa cloud'],
        ['Workspace portability', 'docs/guides/scope-and-portability.md', 'migration scope transfer'],
        ['Versions and releases', 'docs/guides/versioning-and-releases.md', 'MIOSA CI upgrade'],
      ],
    },
    {
      title: 'Verify a build',
      links: [
        ['Local development', 'docs/guides/getting-started.md', 'setup make dev'],
        ['Benchmark results', 'benchmarks/RESULTS.md', 'performance recall latency locomo accuracy evidence'],
        ['Run benchmarks', 'benchmarks/README.md', 'measure tests harness'],
        ['Document authority', 'docs/guides/agent-control-plane.md', 'control plane agents'],
      ],
    },
  ];

  let query = $state('');
  const words = $derived(query.trim().toLowerCase().split(/\s+/));
  const visible = $derived(groups.map(({ title, links }) => ({
    title,
    links: links.filter(([name, , terms]) => {
      const text = [title, name, terms].join(' ').toLowerCase();
      return words.every(word => text.includes(word));
    }),
  })).filter(group => group.links.length));
  const count = $derived(visible.reduce((n, group) => n + group.links.length, 0));
</script>

<svelte:head>
  <title>Optimal Engine docs | A governed data layer for your apps</title>
</svelte:head>

<section class="hero" aria-labelledby="intro">
  <div>
    <h1 id="intro">One data layer for every interface.</h1>
    <p>Build a dashboard, a mobile app or an AI assistant on the same source of truth. Optimal Engine checks what each caller can read and change across your organizations. Run it on MIOSA or host it yourself.</p>
    <div class="actions">
      <a class="primary" href={source('docs/guides/quickstart.md')}>Read the quickstart <span aria-hidden="true">→</span></a>
      <a href="#guides">Browse guides <span aria-hidden="true">↓</span></a>
    </div>
  </div>

  <figure>
    <figcaption>Northline Freight · Example</figcaption>
    <h2>Delivery D42 <span>Delivered</span></h2>
    <dl>
      <div>
        <dt>Driver app</dt>
        <dd>Sam marks D42 as delivered on a phone.</dd>
      </div>
      <div>
        <dt>Dispatch dashboard</dt>
        <dd>Dispatch sees D42 alongside the team’s other deliveries.</dd>
      </div>
      <div>
        <dt>AI assistant</dt>
        <dd>The assistant can confirm delivery but can’t edit the record.</dd>
      </div>
    </dl>
    <a href={source('docs/guides/multiple-organizations.md#check-the-boundary-yourself')}>Run the permission checks <span aria-hidden="true">↗</span></a>
  </figure>
</section>

<section class="verify" aria-labelledby="check">
  <div>
    <h2 id="check">Check your first citation</h2>
    <p>The sample note says the supplier’s contract review is still open. Run this check from a fresh checkout to verify the citation against the original text. The script stops the temporary server when it finishes.</p>
    <a href={source('GETTING_STARTED.md')}>Build tools and setup <span aria-hidden="true">↗</span></a>
  </div>
  <div class="terminal">
    <CodeBlock code={check} filename="Terminal · repository root" />
    <p>Look for <code>PASS engine-only quickstart</code></p>
  </div>
</section>

<section id="guides" aria-labelledby="guide-heading">
  <div class="tools">
    <h2 id="guide-heading">Guides by task</h2>
    <input id="guide-filter" type="search" aria-label="Filter guides" aria-controls="results" placeholder="Filter guides by topic" bind:value={query} />
  </div>
  <span class="result-count" aria-live="polite">{query ? count + (count === 1 ? ' result' : ' results') : ''}</span>
  <div id="results">
    {#each visible as group (group.title)}
      <div class="group">
        <h3>{group.title}</h3>
        <ul>
          {#each group.links as [name, path] (path)}
            <li><a href={source(path)}>{name} <span aria-hidden="true">↗</span></a></li>
          {/each}
        </ul>
      </div>
    {:else}
      <p>No matching guides. <button onclick={() => (query = '')}>Clear filter</button></p>
    {/each}
  </div>
</section>

<style>
  .hero, .verify {
    display: grid;
    align-items: center;
    grid-template-columns: 1fr 1fr;
    gap: clamp(2rem, 6vw, 5rem);
    border-bottom: 1px solid var(--border);
  }

  .hero { padding-block: clamp(3rem, 6.5vw, 6rem); }
  h1 { text-wrap: balance; font-size: clamp(2.55rem, 5vw, 4.4rem); letter-spacing: -0.045em; line-height: 1.02; }
  h2 { font-size: clamp(1.6rem, 2.4vw, 2rem); }
  h1 + p { margin: 1.3rem 0 1.75rem; max-width: 46ch; font-size: 1.075rem; }
  .actions { display: flex; flex-wrap: wrap; gap: 1rem 1.5rem; align-items: center; }
  .actions a, .verify a { font-weight: 560; font-size: 0.94rem; }
  a span { margin-left: 0.3rem; }

  .primary {
    padding: 0.7rem 1.1rem;
    border-radius: 0.6rem;
    background: var(--accent);
    color: var(--ink);
  }

  .primary:hover { background: var(--accent-hover); text-decoration: none; }

  figure {
    padding: clamp(1.15rem, 3vw, 2rem);
    border-radius: 1.2rem;
    border: 1px solid var(--border);
    background: linear-gradient(130deg, var(--bg-glass), transparent 85%), var(--bg-elevated);
    box-shadow: 0 1.5rem 2.5rem -1.5rem #050e231a;
  }

  figcaption { color: var(--text-muted); font-size: 0.85rem; }
  figure h2 { display: flex; flex-wrap: wrap; align-items: center; gap: 0.4rem 0.9rem; margin-top: 0.45rem; }
  figure h2 span {
    color: var(--success);
    background: color-mix(in srgb, var(--success) 11%, transparent);
    border-radius: 1rem;
    letter-spacing: normal;
    font-size: 0.85rem;
    padding: 0.35rem 0.7rem;
  }

  dl { margin: 1.2rem 0 1rem; border-top: 1px solid var(--border); }
  dl div { padding: 0.7rem 0; border-bottom: 1px solid var(--border); font-size: 0.945rem; }
  dt, figure a { font-weight: 560; }
  dd { margin: 0.1rem 0 0; color: var(--text-muted); }
  figure a { font-size: 0.94rem; }

  .verify { padding-block: clamp(2.5rem, 5vw, 4.5rem); }
  .verify h2 + p { margin: 0.85rem 0; max-width: 46ch; }
  .terminal { min-width: 0; }
  .terminal p { margin-top: 0.75rem; font-size: 0.84rem; }
  .terminal code { color: var(--success); }

  #guides { padding-block: clamp(2.5rem, 5vw, 4.5rem); }
  .tools { display: flex; flex-wrap: wrap; justify-content: space-between; align-items: center; gap: 1rem; }
  input {
    padding: 0.65rem 0.9rem;
    background: var(--bg-elevated);
    border: 1px solid var(--border);
    border-radius: var(--r-md);
    width: min(100%, 18rem);
    font-size: 1rem;
  }

  input::placeholder { color: var(--text-muted); }
  .result-count { position: absolute; width: 1px; height: 1px; overflow: hidden; }
  #results { display: grid; grid-template-columns: repeat(3, minmax(0, 1fr)); gap: 2rem 2.5rem; margin-top: 2rem; }
  #results > p { grid-column: 1 / -1; }
  button { background: none; border: none; color: var(--accent); text-decoration: underline; }
  h3 { margin-bottom: 0.65rem; font-size: 1.07rem; }
  ul { list-style: none; padding: 0; }
  li { border-bottom: 1px solid var(--border); }
  li a { display: flex; justify-content: space-between; padding-block: 0.62rem; color: var(--text-muted); font-size: 0.93rem; }
  li a:hover, li a:focus-visible { color: var(--accent); }
  li span { color: var(--accent); }

  @media (max-width: 970px) {
    #results { grid-template-columns: repeat(2, minmax(0, 1fr)); }
    .hero { gap: 1.4rem; }
  }

  @media (max-width: 785px) {
    .hero, .verify { grid-template-columns: minmax(0, 1fr); gap: 2rem; }
    h1 { font-size: clamp(2.5rem, 8vw, 4rem); }
    .hero { padding-block: 2.75rem; }
  }

  @media (max-width: 580px) {
    #results { grid-template-columns: 1fr; }
    input { width: 100%; }
    .actions { gap: 0.8rem; }
    .actions a { font-size: 0.87rem; }
  }
</style>
