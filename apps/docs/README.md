# Optimal Engine docs site

The home page shows how three interfaces use the same record with different permissions, links to a runnable example and offers a local citation check and a directory of guides.
The [Markdown documentation](../../docs/README.md) is the source for those guides.
The site serves pre-rendered HTML and filters the directory in the browser.
It needs no Engine, API key or database.

## Work locally

From the repository root, use Node.js and npm.

```bash
cd apps/docs
npm ci --ignore-scripts
npm run dev
```

Open [the local page](http://localhost:1422).
Stop the dev server before starting a preview on that port.

## Build and check a revision

From `apps/docs`, build after the commit exists on GitHub.

```bash
npm run check
VITE_DOCS_REF="$(git rev-parse HEAD)" npm run build
test -s build/index.html
npm run preview
```

The default link target is `main`.
For a pull request or release preview, use its full 40-character Git commit ID to keep all guide links on the same revision.
Unpublished changes to the Markdown files are only visible in your checkout.

Check the opening example with JavaScript disabled.
With JavaScript enabled, filter by `change agent`, open the playbook guide and confirm the URL contains the expected revision.
Use the copy button to compare the terminal command with the [local check](../../GETTING_STARTED.md#run-the-local-check).
Check both themes on phone and desktop widths.

## Serve with Caddy

From the repository root, build the [docs image](../../deploy/Dockerfile.docs) with the site directory as the build context.

```bash
docker build -f deploy/Dockerfile.docs \
  --build-arg VITE_DOCS_REF="$(git rev-parse HEAD)" \
  -t optimal-docs:local apps/docs
docker run --rm -p 127.0.0.1:1422:80 optimal-docs:local
```

The [Caddy configuration](Caddyfile) serves `index.html` at `/` and returns HTTP 404 for missing paths.
Only versioned files under `/_app/immutable/` receive a long cache lifetime.
The page and version manifest revalidate on each visit.

## Update the directory

Edit the guide in [docs](../../docs/README.md) first.
Keep titles, paths and filter terms in [the directory](src/routes/+page.svelte) aligned with it.
The [link helper](src/lib/source.ts) builds GitHub URLs from the selected revision.
