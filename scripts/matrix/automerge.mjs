// Pure decision logic for merging and archiving Matrix pull requests. No network, no git.
// The workflows fetch the facts with `gh` and call these functions from main (never from PR code).
import path from 'node:path';

export const BUILD_RUN = 'CI - Pester tests';
export const CORE_RUN = 'CI - Matrix orchestration tests';
export const REQUIRED_JOBS = [
  'Changes',
  'Pester (ubuntu, pwsh)',
  'Pester (windows, pwsh)',
  'Pester (windows, powershell 5.1)',
];
export const CORE_STATEMENT = 'Matrix core change: owner-approved lane';
export const ARCHIVE_STATEMENT = 'Housekeeping: archive merged prompt';
export const OWNER_STATEMENT = 'Owner change: infrastructure auto-merge lane';
// Followed by the commit the weekly CLI sync reviewed.
export const SYNC_STATEMENT = 'Salesforce CLI sync: reviewed commit';
export const CLI_RUN = 'CI - Salesforce CLI compatibility';

export const TASK_BRANCH = /^matrix\/(?:PSF|AUTO)-\d+(?:-[a-z0-9]+)*$/;
export const CORE_BRANCH = /^matrix\/core\/[a-z0-9]+(?:-[a-z0-9]+)*$/;
export const ARCHIVE_BRANCH = /^housekeeping\/archive-(?:PSF|AUTO)-\d+$/;
export const OWNER_BRANCH = /^(?:infra|docs)\/[a-z0-9][a-z0-9._-]*$/;
export const SYNC_BRANCH = /^sync\/cli-\d+\.\d+\.\d+$/;

function safePath(file) {
  if (typeof file !== 'string' || !file || /[\\\x00-\x1f]/.test(file)) return false;
  return !file.split('/').some(part => part === '..' || part === '.' || part.startsWith('.'));
}

// Files a task pull request may change: the product modules, prompts, images, README, CHANGELOG and the module list.
// Everything that is infrastructure needs a person: workflows, scripts, installers, VERSION, docs/ (the policy) and the
// root tests/ (repository rules). Module tests sit inside the module folders, so tasks can still add them.
export function inScope(file) {
  if (!safePath(file)) return false;
  return /^psfdx[^/]*\//.test(file)
    || /^(?:prompts|images)\//.test(file)
    || ['README.md', 'CHANGELOG.md', 'modules.ps1'].includes(file);
}

// Matrix core lane: Matrix's own controller code, its tests and container configuration.
// The gate, workflows, scripts, the Dockerfile, the egress allow-list and docs/ (including the execution policy) are never in any lane.
export function inCoreScope(file) {
  if (!safePath(file)) return false;
  if (/\.(exe|dll|cmd|bat|ps1|sh|cmake)$/i.test(file)) return false;
  return /^tools\/matrix\/(?:tests\/)?[A-Za-z0-9._-]+\.(?:mjs|json|md)$/.test(file)
    || /^tools\/matrix-linux\/(?:worker\.config\.json|README\.md)$/.test(file);
}

// Owner lane: infrastructure and documentation opened by the repository owner's own account.
// It never covers the product (what users install and what releases), the gate and its identities, the execution
// policy, the release and publish machinery, or the workflows that hold the publishing or merge credentials.
// Those stay with a person.
const OWNER_PROTECTED = [
  /^\.github\/workflows\/(?:cd-|gate-|claude)/,
  /^\.github\/workflows\/ci-matrix-gate\.yml$/,
  /^scripts\/(?:matrix|release)\//,
  /^tools\/matrix-linux\/(?!README\.md$|worker\.config\.json$)/,
  /^docs\/execution-policy\.md$/,
];
export function inOwnerScope(file) {
  if (typeof file !== 'string' || !safePath(file.replace(/^\.github\//, 'github/'))) return false;
  if (OWNER_PROTECTED.some(rule => rule.test(file))) return false;
  return /^\.github\/workflows\/ci-[a-z0-9-]+\.yml$/.test(file)
    || /^(?:docs|tests|scripts|tools|images|prompts)\//.test(file)
    || ['README.md', 'CHANGELOG.md'].includes(file);
}

// Sync lane: what the weekly Salesforce CLI sync writes (the same list as Test-CliSyncPath in scripts/parity/CliSync.ps1).
// Never psfdx-shared, modules.ps1, installers, VERSION or any infrastructure.
export function inSyncScope(file) {
  if (!safePath(file) || file.startsWith('psfdx-shared/')) return false;
  return /^psfdx[a-z-]*\//.test(file)
    || ['CHANGELOG.md', 'README.md', 'tests/cli-compatibility.json', 'docs/cli-parity-mapping.json', 'docs/cli-parity-inventory.json',
      'docs/cli-parity.json', 'docs/cli-parity.md', 'docs/beyond-cli.md', 'site/src/beyond-cli/index.html'].includes(file)
    || /^(?:docs\/reference|skills\/psfdx\/references)\/[A-Za-z0-9._-]+\.md$/.test(file)
    || /^site\/src\/modules\/(?:[A-Za-z0-9-]+\/)?index\.html$/.test(file);
}

// The archive lane may only touch prompts.
export function inArchiveScope(file) {
  return safePath(file) && /^prompts\/(?:done\/)?[A-Za-z0-9._-]+\.md$/.test(file);
}

function commonChecks({ repository, pr, files }, scopeFn, scopeName, no) {
  if (!pr || pr.state !== 'OPEN') no('Pull request is not open');
  if (pr?.baseRefName !== 'main') no('Base branch is not main');
  if (pr?.headRepository !== repository) no('Pull request is from another repository');
  if (!Array.isArray(files) || files.length === 0 || files.length > 100) no('Unexpected number of changed files');
  else for (const file of files) if (!scopeFn(file)) no(`Changed file outside the ${scopeName} scope: ${String(file).slice(0, 120)}`);
}

function runChecks({ pr, run, jobs, otherRuns }, requiredRun, requiredJobs, no) {
  if (!run || run.conclusion !== 'success' || run.event !== 'pull_request' || run.name !== requiredRun) {
    no(`${requiredRun} has not succeeded for the pull request`);
  }
  if (run && pr && run.head_sha !== pr.headRefOid) no('Test result is for an older commit than the pull request head');
  const list = Array.isArray(jobs) ? jobs : [];
  if (requiredJobs.length > 0) {
    for (const name of requiredJobs) {
      const job = list.find(j => j.name === name);
      if (!job) no(`Required job not found: ${name}`);
      else if (job.conclusion !== 'success') no(`Required job did not succeed (${job.conclusion}): ${name}`);
    }
  }
  for (const other of Array.isArray(otherRuns) ? otherRuns : []) {
    if (/^(?:Housekeeping|Gate) - /.test(other.name ?? '')) continue; // advisory or this gate itself
    if (['failure', 'cancelled', 'timed_out', 'startup_failure'].includes(other.conclusion)) {
      no(`Another workflow run failed for this commit: ${String(other.name).slice(0, 80)}`);
    }
  }
}

// Returns { merge, reasons, lane }. Merge only when every rule holds; reasons explain a refusal.
export function evaluate(facts) {
  const { pr, files, agentLogin } = facts;
  const branch = pr?.headRefName ?? '';
  if (CORE_BRANCH.test(branch)) return evaluateCore(facts);
  if (ARCHIVE_BRANCH.test(branch)) return evaluateArchive(facts);
  if (OWNER_BRANCH.test(branch)) return evaluateOwner(facts);
  if (SYNC_BRANCH.test(branch)) return evaluateSync(facts);

  const reasons = [];
  const no = reason => reasons.push(reason);
  commonChecks(facts, inScope, 'permitted', no);
  if (!TASK_BRANCH.test(branch)) no('Branch is not a Matrix branch');
  if (!agentLogin || pr?.author !== agentLogin) no('Pull request was not opened by the agent identity');
  if (!/^Matrix job: \S+/m.test(String(pr?.body ?? ''))) no('Description has no "Matrix job:" line written by the worker');
  runChecks(facts, BUILD_RUN, REQUIRED_JOBS, no);
  return { merge: reasons.length === 0, reasons, lane: 'task' };
}

function evaluateCore(facts) {
  const { pr, files, agentLogin } = facts;
  const reasons = [];
  const no = reason => reasons.push(reason);
  commonChecks(facts, inCoreScope, 'Matrix core', no);
  if (!agentLogin || pr?.author !== agentLogin) no('Pull request was not opened by the agent identity');
  if (!String(pr?.body ?? '').includes(CORE_STATEMENT)) no('Description does not carry the Matrix core change statement');
  // A Markdown-only change does not start the orchestration tests, so the quick CI run is its check.
  const docsOnly = Array.isArray(files) && files.length > 0 && files.every(f => typeof f === 'string' && /\.md$/.test(f));
  runChecks(facts, docsOnly ? BUILD_RUN : CORE_RUN, docsOnly ? REQUIRED_JOBS : [], no);
  return { merge: reasons.length === 0, reasons, lane: 'core' };
}

// Owner pull requests are opened by the repository owner. Every other run for the commit must have finished and
// succeeded, so a slow workflow (for example the live CLI check) is not merged past.
function evaluateOwner(facts) {
  const { pr, releaseLogin } = facts;
  const reasons = [];
  const no = reason => reasons.push(reason);
  commonChecks(facts, inOwnerScope, 'owner', no);
  if (!releaseLogin || pr?.author !== releaseLogin) no('Pull request was not opened by the owner identity');
  if (!String(pr?.body ?? '').includes(OWNER_STATEMENT)) no('Description does not carry the owner change statement');
  runChecks(facts, BUILD_RUN, REQUIRED_JOBS, no);
  for (const other of Array.isArray(facts.otherRuns) ? facts.otherRuns : []) {
    if (/^(?:Housekeeping|Gate) - /.test(other.name ?? '')) continue;
    if (other.conclusion === null || other.conclusion === undefined) no(`Another workflow run has not finished: ${String(other.name).slice(0, 80)}`);
  }
  return { merge: reasons.length === 0, reasons, lane: 'owner' };
}

// Weekly CLI sync pull requests are product changes that no person reads. The sync workflow reviewed one exact commit and says
// which; anything pushed afterwards does not merge. Every run must have finished, and a module change needs the live CLI check.
// `waiting` marks a refusal that only means a run is still going.
function evaluateSync(facts) {
  const { pr, files, releaseLogin } = facts;
  const reasons = [];
  const no = reason => reasons.push(reason);
  commonChecks(facts, inSyncScope, 'sync', no);
  if (!releaseLogin || pr?.author !== releaseLogin) no('Pull request was not opened by the release identity');
  const reviewed = new RegExp(`^${SYNC_STATEMENT} ([0-9a-f]{40})\\r?$`, 'm').exec(String(pr?.body ?? ''))?.[1];
  if (!reviewed) no('Description does not carry the sync review statement');
  else if (reviewed !== pr?.headRefOid) no('The reviewed commit is not the pull request head');
  runChecks(facts, BUILD_RUN, REQUIRED_JOBS, no);
  const runs = (Array.isArray(facts.otherRuns) ? facts.otherRuns : []).filter(r => !/^(?:Housekeeping|Gate) - /.test(r.name ?? ''));
  const refusals = reasons.length;
  for (const other of runs) {
    if (other.conclusion === null || other.conclusion === undefined) no(`Another workflow run has not finished: ${String(other.name).slice(0, 80)}`);
  }
  const unfinished = reasons.length - refusals;
  if (Array.isArray(files) && files.some(f => /^psfdx/.test(f))
    && !runs.some(r => r.name === CLI_RUN && (r.conclusion === 'success' || !r.conclusion))) {
    no(`${CLI_RUN} has not succeeded for the pull request`);
  }
  return { merge: reasons.length === 0, reasons, lane: 'sync', waiting: unfinished > 0 && reasons.length === unfinished };
}

// Archive pull requests are opened by the archive workflow with RELEASE_TOKEN, so their author is the release identity, not the worker.
function evaluateArchive(facts) {
  const { pr, releaseLogin } = facts;
  const reasons = [];
  const no = reason => reasons.push(reason);
  commonChecks(facts, inArchiveScope, 'archive', no);
  if (!releaseLogin || pr?.author !== releaseLogin) no('Pull request was not opened by the release identity');
  if (!String(pr?.body ?? '').includes(ARCHIVE_STATEMENT)) no('Description does not carry the archive statement');
  runChecks(facts, BUILD_RUN, REQUIRED_JOBS, no);
  return { merge: reasons.length === 0, reasons, lane: 'archive' };
}

// matrix/AUTO-07-slug -> AUTO-07
export function promptIdFromBranch(branch) {
  const match = /^matrix\/((?:PSF|AUTO)-\d+)(?:-[a-z0-9]+)*$/.exec(branch ?? '');
  return match ? match[1] : null;
}

// prompts/x.md -> prompts/done/x.md. Refuses anything already archived or outside prompts/.
export function archivePath(file) {
  const match = /^prompts\/([^/]+\.md)$/.exec(file ?? '');
  return match && match[1] !== 'README.md' ? `prompts/done/${match[1]}` : null;
}

// The done/ folder is the completion record and the board owns status, so archiving removes any
// status, execution or model line from the front matter. Relative links inside the file are rebased
// because it moves one folder deeper.
export function markDone(text, oldFile, newFile) {
  const eol = text.includes('\r\n') ? '\r\n' : '\n';
  let normal = text.replace(/\r\n/g, '\n');
  if (oldFile && newFile) normal = rebaseLinks(normal, oldFile, newFile);
  if (normal.startsWith('---\n')) {
    const end = normal.indexOf('\n---\n', 4);
    if (end >= 0) {
      const head = normal.slice(4, end).split('\n').filter(line => !/^(status|execution|model):/.test(line));
      normal = `---\n${head.join('\n')}` + normal.slice(end);
    }
  }
  return normal.replace(/\n/g, eol);
}

const LINK = /\]\(([^)\s#]+)(#[^)\s]*)?\)/g;
const isExternal = link => /^[a-z][a-z0-9+.-]*:/i.test(link) || link.startsWith('/');

// Rewrites relative links in a file that moves, so they still resolve to the same targets.
export function rebaseLinks(text, oldFile, newFile) {
  const oldDir = path.posix.dirname(oldFile);
  const newDir = path.posix.dirname(newFile);
  return text.replace(LINK, (match, link, fragment = '') => {
    if (isExternal(link)) return match;
    const target = path.posix.normalize(path.posix.join(oldDir, link));
    return `](${path.posix.relative(newDir, target)}${fragment})`;
  });
}

// Rewrites links in other pages that pointed at the moved file, and GitHub blob links to it.
export function relinkMoved(text, fromFile, oldPath, newPath) {
  const dir = path.posix.dirname(fromFile);
  return text
    .replace(LINK, (match, link, fragment = '') => {
      if (isExternal(link)) return match;
      return path.posix.normalize(path.posix.join(dir, link)) === oldPath
        ? `](${path.posix.relative(dir, newPath)}${fragment})`
        : match;
    })
    .split(`/blob/main/${oldPath}`).join(`/blob/main/${newPath}`);
}
