<script lang="ts">
  import '../app.css';
  import EngineThemeToggle from '$lib/components/EngineThemeToggle.svelte';
  import { repository, source } from '$lib/source';

  let { children } = $props();
</script>

<a href="#content" class="skip">Skip to content</a>
<header>
  <div class="container bar">
    <a href="/" class="brand">
      <img src="/favicon.svg" alt="" width="27" height="27" />
      Optimal Engine <span>Docs</span>
    </a>
    <nav aria-label="Primary">
      <a href="#guides">Guides</a>
      <a href={source('docs/reference/api.md')}>API</a>
      <a href={source('benchmarks/RESULTS.md')}>Benchmarks</a>
    </nav>
    <a class="repo" href={repository}>GitHub <span aria-hidden="true">↗</span></a>
    <EngineThemeToggle />
  </div>
</header>

<main class="container" id="content">
  {@render children()}
</main>

<footer class="container">
  <a href={source('README.md')}>Engine overview</a>
  <a href={source('docs/README.md')}>All documentation</a>
  <a href={source('CONTRIBUTING.md')}>Contribute</a>
  <a href={source('LICENSE')}>Apache 2.0</a>
</footer>

<style>
  .skip {
    position: fixed;
    top: 0.5rem;
    left: 0.5rem;
    z-index: 2;
    background: var(--bg);
    padding: 0.75rem;
    transform: translateY(-160%);
  }

  .skip:focus { transform: none; }

  header {
    border-bottom: 1px solid var(--border);
  }

  .bar, nav, .brand, footer {
    display: flex;
    align-items: center;
  }

  .bar {
    min-height: 4.4rem;
    gap: 1.25rem;
  }

  nav, footer { gap: 1.6rem; }

  .brand {
    gap: 0.55rem;
    color: var(--text);
    font-size: 1.02rem;
    font-weight: 650;
    letter-spacing: -0.03em;
    margin-right: auto;
  }

  .brand span {
    font-weight: 450;
    color: var(--text-muted);
    margin-left: 0.1rem;
  }

  nav a, footer a, .repo {
    font-size: 0.875rem;
    color: var(--text-muted);
    padding-block: 0.6rem;
  }

  .repo {
    border-left: 1px solid var(--border);
    padding: 0 0 0 1.25rem;
    margin-left: 0.25rem;
  }

  footer {
    border-top: 1px solid var(--border);
    flex-wrap: wrap;
    padding-block: 1.5rem 2.25rem;
    row-gap: 0;
  }

  @media (max-width: 720px) {
    .bar { gap: 0.85rem; }
    nav { display: none; }
    .repo { border: 0; padding: 0; }
  }

  @media (max-width: 375px) {
    .brand span { display: none; }
    footer { column-gap: 1rem; }
  }
</style>
