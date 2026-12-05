// Runs Claude over the weekly CLI sync task with the same locked-down arguments Matrix uses: file tools only, confined to the repository
// and the task folder, no shell, no web, no MCP, no settings and no GitHub token. Usage: node run-sync-agent.mjs <taskDirectory>
import { spawnSync } from 'node:child_process';
import { agentArguments, parseAgent } from '../../tools/matrix/agent.mjs';

const task = process.argv[2];
if (!task) { console.error('Usage: run-sync-agent.mjs <taskDirectory>'); process.exit(2); }
const args = agentArguments({ maximumTurns: 150, maximumBudgetUsd: 15 }, { addDirectory: task });
const env = { PATH: process.env.PATH, HOME: process.env.HOME, CLAUDE_CODE_OAUTH_TOKEN: process.env.CLAUDE_CODE_OAUTH_TOKEN };
const input = `Read the file ${task}/instructions.md and carry it out.`;
const run = spawnSync('claude', args, { input, env, encoding: 'utf8', timeout: 45 * 60000, maxBuffer: 20 * 1024 * 1024, stdio: ['pipe', 'pipe', 'inherit'] });
if (run.error) { console.error(`Claude did not run: ${run.error.message}`); process.exit(1); }
try {
  const result = parseAgent(run.stdout);
  console.log(`Claude finished: ${result.turns} turns, about $${result.estimatedCostUsd.toFixed(2)}`);
} catch (error) {
  // Only the result's own status fields, never the model's text.
  let subtype = 'unknown';
  try { subtype = String(JSON.parse(run.stdout).subtype).slice(0, 60); } catch { /* not JSON */ }
  console.error(`${error.message} (exit ${run.status}, ${subtype})`);
  process.exit(1);
}
