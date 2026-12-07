// Reads the reviewer's verdict.json. Only an explicit pass passes: anything missing or malformed is a refusal.
// Usage: node review-verdict.mjs <taskDirectory>   (prints the findings; exit 0 pass, 1 refused)
import fs from 'node:fs';
import path from 'node:path';
import { pathToFileURL } from 'node:url';

export function readVerdict(text) {
  let value;
  try { value = JSON.parse(String(text).replace(/^﻿/, '')); } catch { return { pass: false, findings: ['The reviewer wrote no readable verdict.'] }; }
  const findings = Array.isArray(value?.findings) ? value.findings.slice(0, 20).map(f => String(f).slice(0, 2000)) : [];
  if (value?.verdict === 'pass') return { pass: true, findings };
  return { pass: false, findings: findings.length ? findings : ['The reviewer did not pass the change and gave no reason.'] };
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  let text = '';
  try { text = fs.readFileSync(path.join(process.argv[2], 'verdict.json'), 'utf8'); } catch { /* no verdict is a refusal */ }
  const result = readVerdict(text);
  console.log(result.pass ? 'The independent review passed.' : 'The independent review refused the change:');
  for (const finding of result.findings) console.log(`- ${finding}`);
  process.exit(result.pass ? 0 : 1);
}
