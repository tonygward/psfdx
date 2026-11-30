// Usage: node scripts/release/bump.mjs [--date YYYY-MM-DD] [--previous X.Y.Z]
// Sets the release version in VERSION, every manifest and CHANGELOG.md. Prints the new version.
// --previous is VERSION before the merge. When the merge raised VERSION itself (a [minor] or [major] pull request),
// that version is released as written; otherwise the third part goes up by one.
import { readFileSync, writeFileSync, readdirSync, existsSync } from 'node:fs';
import { join } from 'node:path';
import {
  parseVersion, nextVersion, assertInStep, writeManifestVersion, moveUnreleased,
} from './bump-lib.mjs';

const root = process.cwd();
const argument = (name) => {
  const index = process.argv.indexOf(name);
  return index > -1 ? process.argv[index + 1] : undefined;
};
const date = argument('--date') || new Date().toISOString().slice(0, 10);
const previous = argument('--previous');

const versionText = readFileSync(join(root, 'VERSION'), 'utf8');
const current = parseVersion(versionText);
const manifests = readdirSync(root, { withFileTypes: true })
  .filter((d) => d.isDirectory() && d.name.startsWith('psfdx'))
  .map((d) => join(root, d.name, `${d.name}.psd1`))
  .filter((p) => existsSync(p))
  .map((p) => ({ name: p, text: readFileSync(p, 'utf8') }));

assertInStep(current, manifests);
const next = nextVersion(current, previous);

writeFileSync(join(root, 'VERSION'), next + (versionText.includes('\r\n') ? '\r\n' : '\n'));
for (const m of manifests) writeFileSync(m.name, writeManifestVersion(m.text, next));
const changelogPath = join(root, 'CHANGELOG.md');
writeFileSync(changelogPath, moveUnreleased(readFileSync(changelogPath, 'utf8'), next, date));
console.log(next);
