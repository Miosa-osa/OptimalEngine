<script lang="ts">
  let { code, filename }: { code: string; filename: string } = $props();
  let message = $state('Copy');
  let block: HTMLElement;

  async function copy() {
    try {
      await navigator.clipboard.writeText(code);
      message = 'Copied';
    } catch {
      const range = document.createRange();
      range.selectNodeContents(block);
      const selection = window.getSelection();
      selection?.removeAllRanges();
      selection?.addRange(range);
      message = 'Copy selection';
    }
    setTimeout(() => (message = 'Copy'), 2200);
  }
</script>

<div class="commands">
  <div class="toolbar">
    <span>{filename}</span>
    <button onclick={copy} aria-live="polite">{message}</button>
  </div>
  <pre><code bind:this={block}>{code}</code></pre>
</div>

<style>
  .commands {
    min-width: 0;
    background: var(--bg-elevated);
    border-radius: var(--r-md);
    border: 1px solid var(--border);
  }

  .toolbar {
    display: flex;
    align-items: center;
    justify-content: space-between;
    border-bottom: 1px solid var(--border);
    padding: 0.4rem 0.7rem 0.4rem 1.15rem;
    font-size: 0.82rem;
    color: var(--text-muted);
  }

  button {
    color: var(--accent);
    background: transparent;
    border: 0;
    border-radius: var(--r-sm);
    font-weight: 560;
    padding: 0.45rem 0.65rem;
  }

  button:hover { background: var(--bg-hover); }

  pre {
    border: 0;
    border-radius: 0 0 var(--r-md) var(--r-md);
    white-space: pre-wrap;
    overflow-wrap: anywhere;
    line-height: 1.75;
  }
</style>
