// SPDX-License-Identifier: BSD-2-Clause
// The port loop (docs/PORTING_SPEC.md): ready units -> Sonnet workers in their own
// worktrees -> independent Fable review (at most 3 cycles) -> one-at-a-time integration,
// where the deterministic gate (abyss slice-check --integration, tools/dev ci) is re-run on
// the merged tree. Nothing is pushed; port/integration moves only when a merged unit passes.
//
// A unit is one slice, or a chain: slices of one module (or reference cycle, or large
// file) that refer forward to one another. A chain's links are ported in order in ONE
// worktree, each by a fresh worker; it is gated once, after its last link, and reviewed
// link by link.
//
// args (all optional):
//   only:     ["lib/guid#1", ...]  restrict to the units containing these slice ids (a pilot)
//   layer:    0 | 1 | 2            restrict to one layer
//   limit:    6                    units started per round
//   rounds:   1                    rounds; each re-reads what is ready after the merges
//   dryRun:   true                 preflight and list what would start; start nothing

export const meta = {
  name: 'port-slices',
  description: 'Port ready AbyssBSD-Rust slices to Swift: Sonnet workers in worktrees, Fable parity review, gated one-at-a-time integration',
  whenToUse: 'Porting slices from docs/port/plan.json. Args: {only?: [slice ids], layer?: 0|1|2, limit?: n, rounds?: n, dryRun?: bool}',
  phases: [
    { title: 'Preflight', detail: 'integration worktree exists, clean, and green' },
    { title: 'Plan', detail: 'abyss ready on port/integration' },
    { title: 'Port', detail: 'port-worker per slice or chain link, own worktree', model: 'sonnet' },
    { title: 'Review', detail: 'port-reviewer, semantic parity, up to 3 cycles', model: 'fable' },
    { title: 'Integrate', detail: 'merge, then slice-check --integration and ci on the merged tree, one unit at a time', model: 'sonnet' },
  ],
}

const ROOT = '/home/jkane/Projects/desktop/AbyssBSD'
const INTEG = ROOT + '/.claude/worktrees/port-integration'
const RUST = ROOT + '/.build/rust-baseline/9a63d8e'
const BRANCH = 'port/integration'
const A = args || {}
const LIMIT = A.limit ?? 6
const ROUNDS = A.rounds ?? 1
const MAX_CYCLES = 3

const PREFLIGHT = {
  type: 'object',
  properties: { ok: { type: 'boolean' }, reason: { type: 'string' }, head: { type: 'string' } },
  required: ['ok', 'reason'],
}
const READY = {
  type: 'object',
  properties: {
    units: {
      type: 'array',
      items: {
        type: 'object',
        properties: { id: { type: 'string' }, members: { type: 'array', items: { type: 'string' } } },
        required: ['id', 'members'],
      },
    },
  },
  required: ['units'],
}
const WORK = {
  type: 'object',
  properties: {
    id: { type: 'string' },
    state: { type: 'string', enum: ['review', 'escalated'] },
    worktree: { type: 'string', description: 'absolute path of the worktree the work is in' },
    branch: { type: 'string' },
    head: { type: 'string', description: 'commit hash of the branch head' },
    checkOk: { type: 'boolean', description: 'the last slice-check printed "ok" : true (false for a chain link before the last)' },
    summary: { type: 'string', description: 'what was ported, deviations, or why it was escalated' },
  },
  required: ['id', 'state', 'worktree', 'branch', 'head', 'checkOk', 'summary'],
}
const VERDICT = {
  type: 'object',
  properties: {
    verdict: { type: 'string', enum: ['approve', 'changes', 'escalate'] },
    defects: {
      type: 'array',
      items: {
        type: 'object',
        properties: {
          file: { type: 'string' }, line: { type: 'integer' },
          severity: { type: 'string', enum: ['blocking', 'minor'] },
          issue: { type: 'string', description: 'what is wrong, and what the Rust code does' },
        },
        required: ['file', 'issue', 'severity'],
      },
    },
    summary: { type: 'string' },
  },
  required: ['verdict', 'defects', 'summary'],
}
const MERGE = {
  type: 'object',
  properties: {
    merged: { type: 'boolean' },
    ok: { type: 'boolean', description: 'slice-check --integration and tools/dev ci both passed on the merged tree' },
    receipt: { type: 'string', description: 'the slice-check JSON exactly as printed' },
    head: { type: 'string' },
    reason: { type: 'string' },
  },
  required: ['merged', 'ok', 'receipt', 'reason'],
}

// Integration (and recording escalations) is strictly one unit at a time.
let chain = Promise.resolve()
function serially(fn) {
  const p = chain.then(fn)
  chain = p.catch(() => {})
  return p
}

const sources = `Read Rust ONLY under ${RUST}/ (absolute path; your worktree has no .build/).`

function linkPrompt(unit, k, w) {
  const id = unit.members[k]
  const n = unit.members.length
  const last = k === n - 1
  const where = w
    ? `Work ONLY in the existing worktree ${w.worktree} (branch ${w.branch}): cd there for every command and use absolute paths under it. Don't create a worktree or branch.`
    : `You are in a fresh git worktree of ${ROOT}. Step 0 first (docs/PORTING_SPEC.md §5): git reset --hard ${BRANCH} on the branch you are on (don't switch branches).`
  const chainNote = n === 1 ? '' : `
This slice is link ${k + 1} of ${n} of the chain ${unit.id} (${unit.members.join(', ')}). Earlier links are already
committed in this worktree. ${last
    ? `It is the LAST link: when done, write the .port-slice marker ("${unit.id} ${BRANCH}") and run tools/dev abyss slice-check ${unit.id} --base ${BRANCH}, which gates the whole chain, until it passes.`
    : `The module may not build until the last link: commit your link (message "port(${id}): ..."), write its status file, but do NOT write .port-slice and do NOT run slice-check. Return checkOk false.`}`
  const gate = n === 1 ? `write the .port-slice marker ("${id} ${BRANCH}") and run tools/dev abyss slice-check ${id} --base ${BRANCH} until it passes.` : ''
  return `Port slice ${id} (docs/PORTING_SPEC.md §5, all steps). ${where}
${sources} The slice's entry is in docs/port/plan.json. ${gate}${chainNote}
Return: id "${id}", state ("review", or "escalated" per §5 step 6), the absolute worktree path
(git rev-parse --show-toplevel), the branch, the head commit, whether the last slice-check printed
"ok" : true, and a summary for the reviewer.`
}

const reviewPrompt = (unit, id, w, cycle) => `Review slice ${id}${unit.members.length > 1 ? ` (link ${unit.members.indexOf(id) + 1} of ${unit.members.length} of chain ${unit.id}; review only this link's Rust and its own commits: git -C ${w.worktree} log --grep "port(${id})" -p)` : ''},
cycle ${cycle} of ${MAX_CYCLES} (docs/PORTING_SPEC.md §7). The work is in ${w.worktree}, branch ${w.branch}, head ${w.head}.
Whole diff: git -C ${w.worktree} diff ${BRANCH}...${w.head}. The Rust is under ${RUST}/.
The worker's notes: ${w.summary}
Answer approve, changes (with every defect), or escalate (when the slice can't be right within the rules).`

const fixPrompt = (unit, w, problems) => `Continue ${unit.members.length > 1 ? 'the chain ' + unit.id + ' (' + unit.members.join(', ') + ')' : 'slice ' + unit.id}
(docs/PORTING_SPEC.md §5). Work ONLY in the existing worktree ${w.worktree} on branch ${w.branch}: cd there for every
command and use absolute paths under it. Don't create a worktree or branch. ${sources}
Fix every item below, commit, and re-run tools/dev abyss slice-check ${unit.id} --base ${BRANCH} until it passes;
bump "cycles" in the status files. If an item is wrong, say so in the status file's reviewer notes with the Rust
evidence, and don't change the code for it.
Items:
${problems}
Return the same fields as before (id "${unit.id}", worktree ${w.worktree}).`

const integratePrompt = (unit, w, cycles) => `Integrate ${unit.members.length > 1 ? 'the chain' : 'slice'} ${unit.id}
(slices: ${unit.members.join(', ')}; docs/PORTING_SPEC.md §8) in the integration worktree ${INTEG} (branch ${BRANCH};
never use ${ROOT}'s own checkout). The branch is ${w.branch} at ${w.head}, in the worker worktree ${w.worktree}
(remove it in step 6 after a passing merge); it was approved after ${cycles} review cycle(s). Follow your instructions' steps 1-6 exactly, with unit id ${unit.id}, and return the slice-check JSON verbatim.`

const recordPrompt = (unit, why, branch) => `In the integration worktree ${INTEG} (branch ${BRANCH}), record that
${unit.members.join(', ')} ${unit.members.length > 1 ? 'are' : 'is'} escalated to a person: for each slice write
docs/port/status/<file>.md (the id with / -> _ and # -> -, plus .md) with the front matter "slice: <id>",
"state: escalated", "branch: ${branch || 'none'}", and a body stating the reason below; then run
tools/dev abyss ledger and commit "port(${unit.id}): escalated". Nothing else.
Reason: ${why}`

function describe(defects) {
  return defects.map((d, i) => `${i + 1}. [${d.severity}] ${d.file}${d.line ? ':' + d.line : ''}: ${d.issue}`).join('\n')
}

// A declared escalation is recorded on port/integration, so `ready` stops offering it.
async function escalate(unit, why, w) {
  await serially(() => agent(recordPrompt(unit, why, w && w.branch), {
    label: `record ${unit.id}`, phase: 'Integrate', agentType: 'port-integrator', model: 'sonnet', effort: 'low', schema: MERGE,
  }))
  return { id: unit.id, outcome: 'escalated', reason: why, branch: w && w.branch }
}
// An infrastructure failure (an agent that died) is not recorded: the unit is offered again next run.
const failed = (unit, why, w) => ({ id: unit.id, outcome: 'failed', reason: why, branch: w && w.branch })

// Port every link of the unit in one worktree.
async function portUnit(unit) {
  let w = null
  for (let k = 0; k < unit.members.length; k++) {
    const id = unit.members[k]
    const next = await agent(linkPrompt(unit, k, w), {
      label: `port ${id}`, phase: 'Port', agentType: 'port-worker', model: 'sonnet',
      ...(k === 0 ? { isolation: 'worktree' } : {}), schema: WORK,
    })
    if (!next) return { unit, w, dead: `the worker for ${id} did not return` }
    w = next
    if (w.state === 'escalated') return { unit, w }
  }
  return { unit, w }
}

// Review cycles, then integration; an integration failure counts as a cycle.
async function finish(ported) {
  const unit = ported.unit
  if (ported.dead) return failed(unit, ported.dead, ported.w)
  let w = ported.w
  if (w.state === 'escalated') return escalate(unit, w.summary, w)
  for (let cycle = 1; cycle <= MAX_CYCLES; cycle++) {
    if (!w.checkOk) {
      const g = await agent(fixPrompt(unit, w, '1. slice-check did not pass: make it pass.'), {
        label: `fix ${unit.id} (gate)`, phase: 'Port', agentType: 'port-worker', model: 'sonnet', schema: WORK,
      })
      if (!g) return failed(unit, 'the worker did not return', w)
      w = g
      if (w.state === 'escalated') return escalate(unit, w.summary, w)
      if (!w.checkOk) return escalate(unit, 'slice-check never passed: ' + w.summary, w)
    }
    // One reviewer per slice (per link, for a chain), in parallel.
    const verdicts = await parallel(unit.members.map((id) => () => agent(reviewPrompt(unit, id, w, cycle), {
      label: `review ${id} #${cycle}`, phase: 'Review', agentType: 'port-reviewer', model: 'fable', schema: VERDICT,
    })))
    if (verdicts.some((v) => !v)) return failed(unit, 'a reviewer did not return', w)
    const esc = verdicts.find((v) => v.verdict === 'escalate')
    if (esc) return escalate(unit, 'reviewer: ' + esc.summary + '\n' + describe(esc.defects), w)
    const defects = verdicts.flatMap((v) => (v.verdict === 'changes' ? v.defects : []))
    if (defects.length) {
      if (cycle === MAX_CYCLES) return escalate(unit, `still has defects after ${MAX_CYCLES} review cycles:\n` + describe(defects), w)
      const f = await agent(fixPrompt(unit, w, describe(defects)), {
        label: `fix ${unit.id} #${cycle}`, phase: 'Port', agentType: 'port-worker', model: 'sonnet', schema: WORK,
      })
      if (!f) return failed(unit, 'the worker did not return', w)
      w = f
      if (w.state === 'escalated') return escalate(unit, w.summary, w)
      continue
    }
    // Approved: the gate on the merged tree decides.
    const m = await serially(() => agent(integratePrompt(unit, w, cycle), {
      label: `integrate ${unit.id}`, phase: 'Integrate', agentType: 'port-integrator', model: 'sonnet', schema: MERGE,
    }))
    if (!m) return failed(unit, 'the integrator did not return; check port/integration by hand', w)
    if (m.merged && m.ok) {
      log(`${unit.id}: ported after ${cycle} review cycle(s)`)
      return { id: unit.id, outcome: 'ported', cycles: cycle, head: m.head }
    }
    if (cycle === MAX_CYCLES) return escalate(unit, 'integration failed: ' + m.reason, w)
    const f = await agent(fixPrompt(unit, w, '1. Integration failed on the merged tree:\n' + m.reason + '\n' + m.receipt), {
      label: `fix ${unit.id} (merge)`, phase: 'Port', agentType: 'port-worker', model: 'sonnet', schema: WORK,
    })
    if (!f) return failed(unit, 'the worker did not return', w)
    w = f
    if (w.state === 'escalated') return escalate(unit, w.summary, w)
  }
  return escalate(unit, 'ran out of review cycles', w)
}

phase('Preflight')
const pre = await agent(`Check that the port can run, and fix only what is listed here:
1. ${ROOT} is a git repository with at least one commit, and a branch ${BRANCH} exists. If either is
   missing, do NOT create commits or branches: answer ok=false and say what is missing.
2. The worktree ${INTEG} exists on ${BRANCH}. If missing, create it: git -C ${ROOT} worktree add ${INTEG} ${BRANCH}.
3. git -C ${INTEG} status --porcelain is empty.
4. ${RUST} exists (if not, run tools/dev abyss plan --check in ${ROOT}, which extracts it).
5. In ${INTEG}, tools/dev ci passes.
Answer ok, a reason (what failed, with the output's tail), and the head of ${BRANCH}.`, {
  label: 'preflight', phase: 'Preflight', model: 'sonnet', effort: 'low', schema: PREFLIGHT,
})
if (!pre || !pre.ok) {
  log('preflight failed: ' + (pre ? pre.reason : 'no answer'))
  return { ok: false, reason: pre ? pre.reason : 'preflight did not return' }
}

const results = []
const attempted = new Set()
for (let round = 1; round <= ROUNDS; round++) {
  phase('Plan')
  const flags = [
    A.layer !== undefined ? `--layer ${A.layer}` : '',
    A.only ? `--only ${A.only.join(',')}` : '',
  ].join(' ').trim()
  const ready = await agent(`In ${INTEG}, run: tools/dev abyss ready ${flags}
It prints a JSON array of units. Return each unit's "id" and "members", in the order printed, and nothing else.`, {
    label: `ready (round ${round})`, phase: 'Plan', model: 'haiku', effort: 'low', schema: READY,
  })
  const all = ((ready && ready.units) || []).filter((u) => !attempted.has(u.id))
  const todo = all.slice(0, LIMIT)
  if (all.length > todo.length) log(`round ${round}: ${all.length} units ready, starting ${todo.length} (limit ${LIMIT}); the rest wait for a later round`)
  if (!todo.length) { log(`round ${round}: nothing ready`); break }
  if (A.dryRun) {
    log('dry run: would start ' + todo.map((u) => u.id + (u.members.length > 1 ? ` (chain of ${u.members.length})` : '')).join(', '))
    results.push(...todo.map((u) => ({ id: u.id, outcome: 'dry-run', members: u.members })))
    break
  }
  todo.forEach((u) => attempted.add(u.id))
  log(`round ${round}: ${todo.map((u) => u.id).join(', ')}`)

  const out = await pipeline(todo, (u) => portUnit(u), (p) => finish(p))
  results.push(...out.map((r, i) => r || { id: todo[i].id, outcome: 'failed', reason: 'a stage threw' }))
}

const by = (o) => results.filter((r) => r.outcome === o)
log(`ported ${by('ported').length}, escalated ${by('escalated').length}, failed ${by('failed').length}`)
return {
  ported: by('ported').map((r) => ({ id: r.id, cycles: r.cycles })),
  escalated: by('escalated').map((r) => ({ id: r.id, reason: r.reason, branch: r.branch })),
  failed: by('failed').map((r) => ({ id: r.id, reason: r.reason, branch: r.branch })),
  dryRun: by('dry-run').map((r) => ({ id: r.id, members: r.members })),
}
