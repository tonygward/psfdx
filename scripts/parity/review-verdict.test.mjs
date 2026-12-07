import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readVerdict } from './review-verdict.mjs';

test('only an explicit pass passes', () => {
  assert.equal(readVerdict('{"verdict":"pass","findings":[]}').pass, true);
  for (const text of ['', 'pass', '{}', 'null', '{"verdict":"PASS"}', '{"verdict":"fail","findings":["x"]}', '{"findings":[]}']) {
    assert.equal(readVerdict(text).pass, false, text);
  }
});

test('a refusal always says something', () => {
  assert.deepEqual(readVerdict('{"verdict":"fail","findings":["psfdx-logs: blocked"]}').findings, ['psfdx-logs: blocked']);
  assert.equal(readVerdict('{"verdict":"fail"}').findings.length, 1);
});
