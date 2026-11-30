import { test } from 'node:test';
import assert from 'node:assert/strict';
import {
  bumpPatch, nextVersion, parseVersion, assertInStep, writeManifestVersion, readManifestVersion,
  moveUnreleased, sectionFor, zipEntries,
} from './bump-lib.mjs';

test('patch bump', () => {
  assert.equal(bumpPatch('0.8.0'), '0.8.1');
  assert.equal(bumpPatch('1.2.9'), '1.2.10');
});

test('rejects a bad version', () => {
  assert.throws(() => parseVersion('0.8'));
});

test('manifest rewrite changes only the ModuleVersion line', () => {
  const text = "@{\r\n    RootModule = 'a.psm1'\r\n    ModuleVersion     = '0.8.0'\r\n    Author = 'x'\r\n}\r\n";
  const out = writeManifestVersion(text, '0.8.1');
  assert.equal(out, text.replace("'0.8.0'", "'0.8.1'"));
  assert.equal(readManifestVersion(out), '0.8.1');
});

test('manifests out of step are refused', () => {
  const ok = { name: 'a', text: "ModuleVersion = '0.8.0'" };
  const bad = { name: 'b', text: "ModuleVersion = '0.7.0'" };
  assert.doesNotThrow(() => assertInStep('0.8.0', [ok]));
  assert.throws(() => assertInStep('0.8.0', [ok, bad]), /b has 0.7.0/);
});

test('changelog: moves Unreleased, no earlier versions', () => {
  const out = moveUnreleased('# Changelog\n\n## Unreleased\n\n- a: one\n- a: two\n', '0.8.1', '2026-11-14');
  assert.equal(out, '# Changelog\n\n## Unreleased\n\n## 0.8.1 - 2026-11-14\n\n- a: one\n- a: two\n');
});

test('changelog: keeps earlier versions below', () => {
  const out = moveUnreleased('# Changelog\n\n## Unreleased\n\n- new\n\n## 0.8.0 - 2026-01-01\n\n- old\n', '0.8.1', '2026-11-14');
  assert.match(out, /## Unreleased\n\n## 0\.8\.1 - 2026-11-14\n\n- new\n\n## 0\.8\.0 - 2026-01-01\n\n- old/);
});

test('changelog: empty Unreleased gets a maintenance line', () => {
  const out = moveUnreleased('# Changelog\n\n## Unreleased\n\n', '0.8.1', '2026-11-14');
  assert.match(out, /## 0\.8\.1 - 2026-11-14\n\n- Maintenance release\./);
});

test('changelog: Windows line endings are kept', () => {
  const out = moveUnreleased('# Changelog\r\n\r\n## Unreleased\r\n\r\n- a\r\n', '0.8.1', '2026-11-14');
  assert.ok(out.includes('\r\n'));
  assert.ok(!/[^\r]\n/.test(out));
});

test('sectionFor returns one version notes', () => {
  const text = '# Changelog\n\n## Unreleased\n\n## 0.8.1 - 2026-11-14\n\n- new\n\n## 0.8.0 - x\n\n- old\n';
  assert.equal(sectionFor(text, '0.8.1'), '- new');
  assert.equal(sectionFor(text, '9.9.9'), null);
});

test('zip entries list modules plus installers, no tests or docs', () => {
  const list = zipEntries(['psfdx', 'psfdx-shared']);
  assert.deepEqual(list.slice(0, 2), ['psfdx', 'psfdx-shared']);
  assert.ok(list.includes('install.ps1') && list.includes('CHANGELOG.md'));
  assert.ok(!list.some((e) => /docs|prompts|\.github|tests/.test(e)));
});

test('next version: an ordinary merge raises the third part', () => {
  assert.equal(nextVersion('0.8.76', '0.8.76'), '0.8.77');
  assert.equal(nextVersion('0.8.76', ''), '0.8.77');
  assert.equal(nextVersion('0.8.76', undefined), '0.8.77');
});

test('next version: a merge that raised VERSION is released as written', () => {
  assert.equal(nextVersion('1.0.0', '0.8.76'), '1.0.0');
  assert.equal(nextVersion('0.9.0', '0.8.76'), '0.9.0');
  assert.equal(nextVersion('0.8.80', '0.8.76'), '0.8.80');
});

test('next version: VERSION going down is refused', () => {
  assert.throws(() => nextVersion('0.8.0', '0.8.76'), /went down from 0\.8\.76 to 0\.8\.0/);
  assert.throws(() => nextVersion('1.0.0', 'garbage'), /three numeric parts/);
});

test('bump.mjs releases a raised VERSION as written and moves the changelog', async () => {
  const { mkdtempSync, writeFileSync, readFileSync, mkdirSync } = await import('node:fs');
  const { tmpdir } = await import('node:os');
  const { join, dirname } = await import('node:path');
  const { execFileSync } = await import('node:child_process');
  const { fileURLToPath } = await import('node:url');
  const script = join(dirname(fileURLToPath(import.meta.url)), 'bump.mjs');
  const run = (previous) => {
    const dir = mkdtempSync(join(tmpdir(), 'psfdx-bump-'));
    writeFileSync(join(dir, 'VERSION'), '1.0.0\n');
    mkdirSync(join(dir, 'psfdx'));
    writeFileSync(join(dir, 'psfdx', 'psfdx.psd1'), "@{\n    ModuleVersion = '1.0.0'\n}\n");
    writeFileSync(join(dir, 'CHANGELOG.md'), '# Changelog\n\n## Unreleased\n\n- psfdx: one\n');
    const args = [script, '--date', '2026-12-01'];
    if (previous !== undefined) args.push('--previous', previous);
    const out = execFileSync(process.execPath, args, { cwd: dir, encoding: 'utf8' }).trim();
    return { out, dir, read: (p) => readFileSync(join(dir, p), 'utf8') };
  };
  const major = run('0.8.76');
  assert.equal(major.out, '1.0.0');
  assert.equal(major.read('VERSION'), '1.0.0\n');
  assert.match(major.read('psfdx/psfdx.psd1'), /ModuleVersion = '1\.0\.0'/);
  assert.match(major.read('CHANGELOG.md'), /## Unreleased\n\n## 1\.0\.0 - 2026-12-01\n\n- psfdx: one/);
  assert.equal(run('1.0.0').out, '1.0.1');
  assert.equal(run().out, '1.0.1');
});
