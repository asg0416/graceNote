import { readdir, readFile } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import path from 'node:path';

// A successful Next build can still omit every utility when source discovery fails.
const root = fileURLToPath(new URL('../.next/static/', import.meta.url));
async function styles(directory) {
  const entries = await readdir(directory, { withFileTypes: true });
  return (await Promise.all(entries.map(async (entry) => {
    const file = path.join(directory, entry.name);
    return entry.isDirectory() ? styles(file) : entry.name.endsWith('.css') ? [file] : [];
  }))).flat();
}
const files = await styles(root);
const css = (await Promise.all(files.map((file) => readFile(file, 'utf8')))).join('\n');
const checks = {
  layout: /\.flex\s*\{[^}]*display:\s*flex/.test(css),
  logoWidth: /\.w-11\s*\{[^}]*width:/.test(css),
  logoHeight: /\.h-11\s*\{[^}]*height:/.test(css),
  grid: /\.grid\s*\{[^}]*display:\s*grid/.test(css),
  responsive: /@media\s*\([^)]*width[^)]*\)/.test(css),
  brand: css.includes('--groo-'),
};
console.log(JSON.stringify({ cssFiles: files.length, checks }, null, 2));
if (Object.values(checks).some((passed) => !passed)) process.exitCode = 1;
