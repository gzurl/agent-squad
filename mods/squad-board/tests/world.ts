import type { On } from 'claude-code'
import { mock, test as kitTest } from 'claude-code/testing'
import type { Engine, MockClock, TestRest } from 'claude-code/testing'

// The engine beneath the squad board in a test: it answers every call the board makes and every
// event a test raises, and it records what the board asked of it.

// The time a test starts at, in milliseconds.
export const START = 1_000_000

// Where the session's transcript is, as $.session.info() says it, and the line Claude Code writes in
// it with the session's name (agent-squad #595).
export const TRANSCRIPT = '/home/u/.claude/projects/-work-proj/sid-1.jsonl'
export function named(name: string, type: 'agent-name' | 'custom-title' = 'agent-name'): string {
  const entry = type === 'agent-name' ? { type, agentName: name, sessionId: 'sid-1' } : { type, customTitle: name, sessionId: 'sid-1' }
  return `${JSON.stringify(entry)}\n`
}

// How long each test may run, in milliseconds: half a minute, where the kit gives five seconds.
// Under CI's kcov, with every check running side by side, the board's tests took 79 s where they
// take 3 s alone, and one that takes 0.07 s alone stalled past five seconds (agent-squad #485). A
// test that never ends still fails, once its time is up; check-mods.sh proves it.
export const LIMIT_MS = 30_000

// `test`, as the kit's, with that time, unless the test gives its own `timeoutMs`. Every test of
// the board is written with it.
export function test(name: string, ...rest: TestRest): void {
  const [options, body] = rest.length === 1 ? [{}, rest[0]] : rest
  kitTest(name, { timeoutMs: LIMIT_MS, ...options }, body)
}

export type World = {
  clock: MockClock
  // The mod's store: what a test reads, and what it may change between steps.
  store: Map<string, unknown>
  // What the board asked: toasts shown, panes opened, commands registered, host commands run.
  toasts: string[]
  opened: string[]
  commands: string[]
  runs: (readonly string[])[]
  // What the engine answers: the session's id, its context use, its repository's remote, what a
  // Bash call prints and whether it failed, the mod's plugin.json (null: it cannot be read), and
  // the main checkout's .agent-squad/latest-release (null: there is none, agent-squad #244).
  sessionId: string
  percent: number | null
  remote: string | null
  output: string
  isError: boolean
  manifest: string | null
  latest: string | null
  // Files the board may read by their absolute path, as a PR's body file (agent-squad #354).
  files: Record<string, string>
  // The plugin.json of the board installed in the playbook (agent-squad #362); null: none there.
  installed: string | null
  // The files the board wrote, by path, and whether a write fails (agent-squad #361).
  written: Record<string, string>
  writeFails: boolean
  // The session's transcript, in ASCII, so that its bytes are its characters (null: none written
  // yet), how many reads of it the board made, and whether it cannot be read (agent-squad #595).
  transcript: string | null
  transcriptReads: number
  transcriptFails: boolean
  // The task id a Bash call answers with, as a command run in the background does; null for none.
  background: string | null
}

// The world of the test that runs, which start() writes the session's name in.
let current: World | null = null

// Sets the world up on the test's `on`, with the store holding `store` at the start.
export function world(on: On, store: Record<string, unknown> = {}): World {
  const w: World = {
    clock: mock.clock(on, { now: START }),
    store: new Map(Object.entries(store)),
    toasts: [],
    opened: [],
    commands: [],
    runs: [],
    sessionId: 'sid-1',
    percent: 42,
    remote: 'git@github.com:o/r.git',
    output: 'ran',
    isError: false,
    manifest: '{ "name": "squad-board", "version": "42.0.0" }',
    latest: null,
    files: {},
    installed: null,
    written: {},
    writeFails: false,
    transcript: null,
    transcriptReads: 0,
    transcriptFails: false,
    background: null,
  }
  current = w
  on('store.get', ($, e) => ({ value: w.store.get(e.key) }))
  on('store.set', ($, e) => {
    w.store.set(e.key, e.value)
    return { value: undefined }
  })
  on('store.delete', ($, e) => {
    w.store.delete(e.key)
    return { value: undefined }
  })
  on('store.keys', () => ({ value: [...w.store.keys()] }))
  on('session.id', () => ({ value: w.sessionId }))
  on('session.root', () => ({ value: '/work/proj' }))
  on('session.info', () => ({ value: { transcriptPath: TRANSCRIPT } }))
  on('fs.stat', ($, e) => {
    if (e.path !== TRANSCRIPT || w.transcript === null || w.transcriptFails) throw new Error(`ENOENT: ${e.path}`)
    return { value: { size: w.transcript.length } as any }
  })
  on('fs.read', ($, e) => {
    if (e.path === TRANSCRIPT) {
      if (w.transcript === null || w.transcriptFails) throw new Error(`ENOENT: ${e.path}`)
      w.transcriptReads++
      const offset = (e as any).offset ?? 0
      return { value: w.transcript.slice(offset, offset + ((e as any).length ?? w.transcript.length)) }
    }
    if (e.path === '/work/proj/.agent-squad/latest-release' && w.latest !== null) return { value: w.latest }
    if (Object.hasOwn(w.files, e.path)) return { value: w.files[e.path] }
    if (e.path === '/work/proj/.agent-squad/playbook/mods/squad-board/.claude-plugin/plugin.json') {
      if (w.installed === null) throw new Error(`ENOENT: ${e.path}`)
      return { value: w.installed }
    }
    if (w.manifest === null || !String(e.path).endsWith('/.claude-plugin/plugin.json')) throw new Error(`ENOENT: ${e.path}`)
    return { value: w.manifest }
  })
  on('fs.write', ($, e) => {
    if (w.writeFails) throw new Error(`EACCES: ${e.path}`)
    w.written[e.path] = e.text
    return { value: undefined }
  })
  on('session.repo', () => {
    if (w.remote === 'unreadable') throw new Error('not a git checkout')
    return { value: w.remote === null ? null : { root: '/work/proj', remote: w.remote, internal: false, name: null } }
  })
  on('session.usage', () => ({
    value: { startedAt: 0, context: { tokens: 42_000, window: 100_000, percent: w.percent }, rateLimits: [] },
  }))
  on('command.register', ($, e) => {
    w.commands.push(e.name)
    return { value: { command: e.name } }
  })
  on('ui.open', ($, e) => {
    w.opened.push(e.id)
    return { value: { isPlaced: true } }
  })
  on('ui.toast', ($, e) => {
    w.toasts.push(e.text)
    return { value: undefined }
  })
  on('process.run', ($, e) => {
    w.runs.push(e.argv)
    return { value: { exitCode: 1, stdout: '', stderr: '', isStdoutTruncated: false, isStderrTruncated: false } }
  })
  // The engine's own answers to the events a test raises.
  on('session.start', ($, e) => ({ cwd: e.cwd }))
  on('session.end', ($, e) => ({ sessionId: e.sessionId }))
  on('turn.start', ($, e) => ({ turnId: e.turnId }))
  on('turn.complete', ($, e) => ({ text: e.answer }))
  // A query of the check asks, as auto mode's does; a real call, which carries its tool_use_id, is
  // allowed, as the person or the classifier allows it: from Claude Code 2.1.307 a test's
  // $.tool.call is checked first, and an ask that nobody answers refuses it (agent-squad #504).
  on('tool.check', ($, e) => ({ decision: e.tool_use_id ? 'allow' as const : 'ask' as const }))
  on('tool.call', () => ({
    result: { stdout: w.output, stderr: '', interrupted: false, ...(w.background ? { backgroundTaskId: w.background } : {}) },
    ...(w.isError ? { isError: true } : {}),
  } as any))
  on('prompt.submit', ($, e) => ({ text: e.text }))
  on('session.state', ($, e) => ({ status: e.status }))
  // What the engine draws beneath the plugins: a line of its own.
  on('ui.render', ($, e) => {
    const { Text } = $.ui.resolve(e)
    return h(Text, {}, 'drawn by the engine')
  })
  return w
}

// A session starts under a name, as Claude Code starts one with --name: the name in its transcript,
// then the session.
export async function start($: Engine, name: string) {
  if (current) current.transcript = `${current.transcript ?? ''}${named(name)}`
  await $.session.start({ cwd: '/work/proj', surface: 'terminal', isInteractive: true })
}

// A turn of the main loop starts, or ends; `agentId` makes it a subagent's.
export async function turnStart($: Engine) {
  await $.turn.start({ text: 'go', turnId: 't1' })
}
export async function turnEnd($: Engine, agentId?: string) {
  await $.turn.complete({ answer: '', durationMs: 1, isAborted: false, turnId: 't1', reason: 'answer', agentId } as any)
}

// Claude Code asks the person for a permission during a call of that tool, or AskUserQuestion asks a
// question: the call starts, then the session waits, as its state says (agent-squad #595).
export async function asks($: Engine, tool: string) {
  await $.tool.call({ tool, tool_use_id: `u-${tool}`, input: {} } as any)
  await $.session.state({ status: 'waiting', waitingFor: tool === 'AskUserQuestion' ? 'input needed' : 'permission prompt' })
}

// The agent runs a command with Bash in the background, whose task has that id (agent-squad #264,
// #595); and a background task's end, as its notification reaches the session.
export async function shell($: Engine, w: World, id: string) {
  w.background = id
  await $.tool.call({ tool: 'Bash', tool_use_id: `u-${id}`, command: 'sleep 30', run_in_background: true } as any)
  w.background = null
}
export async function finishes($: Engine, id: string, status = 'completed') {
  const text = `<task-notification>\n<task-id>${id}</task-id>\n<status>${status}</status>\n<summary>Background command "sleep 30" ${status}</summary>\n</task-notification>`
  await $.prompt.submit({ text, wait: false, origin: { kind: 'task-notification' }, isMeta: true } as any)
}

// The agent runs a command with Bash, which prints `output`.
export async function runs($: Engine, w: World, command: string, output = 'ran') {
  w.output = output
  await $.tool.call({ tool: 'Bash', tool_use_id: 'u-bash', command } as any)
}

// A prompt reaches the session: typed by the CEO, or a message another session sent.
export async function says($: Engine, text: string, origin: 'composer' | 'peer' | 'task-notification' = 'composer') {
  await $.prompt.submit({ text, wait: false, origin: { kind: origin } } as any)
}

