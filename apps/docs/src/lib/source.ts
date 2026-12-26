export const repository = 'https://github.com/Miosa-osa/OptimalEngine';
const revision = import.meta.env.VITE_DOCS_REF || 'main';

if (revision !== 'main' && !/^[0-9a-f]{40}$/.test(revision)) {
  throw new Error('Build the docs with VITE_DOCS_REF set to main or a full commit SHA.');
}

export function source(path: string) {
  return `${repository}/blob/${revision}/${path}`;
}
