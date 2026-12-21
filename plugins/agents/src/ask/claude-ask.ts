// Claude Code's AskUserQuestion, answered from the chat: what it asks comes from its record (the
// call is written before its menu shows, its result once answered or declined); the screen only
// says which question is up, or the last page to submit them, and what is checked. Keys are
// digits, which pick an option whatever the cursor: a single choice moves on at once, a checkbox
// toggles in place; down, which stops on the unnumbered Next/Submit row, and enter there move a
// multiple choice on.

import type { AskQuestion, ChatTurn } from '../chat/types.ts'
import type { TerminalPrompt, TerminalPromptMultiOption, TerminalPromptOption } from './terminal-prompt.ts'

export type ClaudeAsk = { id: string; questions: AskQuestion[] }

/** The question the agent waits on: its last call, an AskUserQuestion with no result yet. */
export function openAsk(turns: readonly ChatTurn[] | undefined): ClaudeAsk | undefined {
  const tool = turns
    ?.at(-1)
    ?.items.filter(item => item.kind === 'tool')
    .at(-1)
  return tool?.kind === 'tool' && tool.name === 'AskUserQuestion' && !tool.done && tool.questions
    ? { id: tool.id, questions: tool.questions }
    : undefined
}

const RULE = /^[ \t]*─{8,}[ \t]*$/
/** An option row: the cursor, its number, the rest (a checkbox, then the label). */
const ROW = /^\s*(❯\s+)?(\d)\.\s+(.*?)\s*$/
const CHECKBOX = /^\[(.)\]\s*/
const CANCEL = /\besc to cancel\b/i
/** The heading of the last page, which submits the answers. */
export const SUBMIT = 'Submit answers'
const MAX_EXCERPT = 24

type Row = { number: number; cursor: boolean; text: string }

const trimEdges = (lines: string[]) => {
  const kept = lines.map(l => l.trimEnd())
  const first = kept.findIndex(l => l.trim())
  const last = kept.length - [...kept].reverse().findIndex(l => l.trim())
  return first < 0 ? [] : kept.slice(first, last)
}

/** What is below the screen's last rule: the dialog, under the conversation. */
const dialogOf = (screen: string) => {
  const lines = screen.replace(/\r\n?/g, '\n').split('\n')
  const top = lines.flatMap((l, i) => (RULE.test(l) ? [i] : [])).at(-1) ?? -1
  return trimEdges(lines.slice(top + 1))
}

const rowsOf = (dialog: string[]) =>
  dialog.flatMap((l): Row[] => {
    const m = ROW.exec(l)
    return m ? [{ number: Number(m[2]), cursor: Boolean(m[1]), text: m[3] ?? '' }] : []
  })

const isChecked = (row: Row | undefined) => {
  const box = CHECKBOX.exec(row?.text ?? '')
  return box?.[1] !== undefined && box[1] !== ' '
}

/** Words alone: a long question is wrapped, each of its lines behind a bar. */
export const squash = (text: string) => text.replace(/[│\s]/g, '')

/** Which question the lines above the options end with; the longest, where one ends another. */
function shownQuestion(head: string[], questions: readonly AskQuestion[]): number {
  const shown = squash(head.join(''))
  const words = questions.map(q => squash(q.question))
  return words.reduce(
    (best, w, i) => (w && shown.endsWith(w) && w.length > (words[best]?.length ?? 0) ? i : best),
    -1,
  )
}

/** The unnumbered row below a multiple choice's, under the cursor or not. */
const NEXT = /^\s*(❯\s+)?(Next|Submit)\s*$/
const ON_NEXT = /^\s*❯\s+(Next|Submit)\s*$/
/** The row taking words, while nothing is typed in it. */
const WRITE_IN = 'Type something else'

/** The words typed in row `n`, long ones wrapped onto the lines below it; without the box, and the
 * mark of a single choice's answer. */
function typedIn(dialog: string[], n: number | undefined): string | undefined {
  const at = dialog.findIndex(l => Number(ROW.exec(l)?.[2]) === n)
  if (at < 0) return undefined
  const below = dialog.slice(at + 1)
  const end = below.findIndex(l => !l.trim() || ROW.test(l) || NEXT.test(l))
  const words = [ROW.exec(dialog[at] ?? '')?.[3] ?? '', ...below.slice(0, end < 0 ? undefined : end)]
    .map(l => l.trim())
    .join(' ')
    .replace(CHECKBOX, '')
    .replace(/\s*✔$/, '')
    .trim()
  return words && words !== WRITE_IN ? words : undefined
}

/** The screen's menu as Claude Code shows the call's questions; else what is there, to answer in
 * the terminal. */
export function claudePrompt(screen: string, ask: ClaudeAsk): TerminalPrompt | undefined {
  const dialog = dialogOf(screen)
  if (!dialog.length) return undefined
  const canCancel = dialog.some(l => CANCEL.test(l))
  const rows = rowsOf(dialog)
  const firstRow = dialog.findIndex(l => ROW.test(l))
  const selected = (n: number) => rows.some(r => r.number === n && r.cursor)

  if (rows.some(r => r.number === 1 && r.text === SUBMIT)) {
    // The tabs, then what was answered, then Submit answers / Cancel.
    const body = dialog
      .slice(1, firstRow)
      .map(l => l.trim())
      .filter(Boolean)
      .join('\n')
    const options = rows.map(r => ({ number: r.number, label: r.text, selected: r.cursor }))
    return {
      kind: 'menu',
      heading: SUBMIT,
      body,
      options,
      selectedIndex: Math.max(
        0,
        options.findIndex(o => o.selected),
      ),
      canCancel,
      canGoBack: true,
      fingerprint: `claude\0${ask.id}\0review`,
    }
  }

  const index = firstRow < 0 ? -1 : shownQuestion(dialog.slice(0, firstRow), ask.questions)
  const question = ask.questions[index]
  if (!question) {
    const excerpt = dialog.slice(-MAX_EXCERPT).join('\n')
    return { kind: 'raw', excerpt, canCancel, fingerprint: `raw\0${excerpt}` }
  }

  const given = question.options.map(
    (o, i): TerminalPromptOption => ({
      number: i + 1,
      label: o.label,
      selected: selected(i + 1),
      ...(o.description ? { description: o.description } : {}),
    }),
  )
  // The row after the options takes words typed in the terminal, which then stand in its label.
  const otherRow = rows.find(r => r.number === given.length + 1)
  const typed = typedIn(dialog, otherRow?.number)
  const other: TerminalPromptOption[] = otherRow
    ? [
        {
          number: otherRow.number,
          label: otherRow.text.replace(CHECKBOX, ''),
          selected: otherRow.cursor,
          writeIn: true,
          ...(typed ? { typed } : {}),
        },
      ]
    : []
  const heading = question.header || undefined
  const base = {
    ...(heading ? { heading } : {}),
    body: question.question,
    canCancel,
    ...(index > 0 ? { canGoBack: true } : {}),
  }

  if (!question.multiSelect) {
    const options = [...given, ...other]
    return {
      kind: 'menu',
      ...base,
      options,
      selectedIndex: Math.max(
        0,
        options.findIndex(o => o.selected),
      ),
      fingerprint: `claude\0${ask.id}\0q${index}\0${typed ?? ''}`,
    }
  }

  const options: TerminalPromptMultiOption[] = [
    ...given.map(o => ({ ...o, checked: isChecked(rows.find(r => r.number === o.number)) })),
    ...other,
  ]
  const checked = options.filter(o => o.checked).map(o => o.number)
  return {
    kind: 'multiselect',
    ...base,
    options,
    selectedIndex: Math.max(
      0,
      options.findIndex(o => o.selected),
    ),
    fingerprint: `claude\0${ask.id}\0q${index}\0${checked.join(',')}\0${typed ?? ''}`,
  }
}

/** Where a question on screen stands: the cursor's row (`next` for the unnumbered Next/Submit
 * row), what is checked, and what is typed in the row taking words. */
export type ClaudeScreen = {
  cursor?: number | 'next'
  checked: ReadonlySet<number>
  typed?: string
}

export function claudeScreen(screen: string, writeIn: number | undefined): ClaudeScreen {
  const dialog = dialogOf(screen)
  const rows = rowsOf(dialog)
  const cursor = dialog.some(l => ON_NEXT.test(l)) ? 'next' : rows.find(r => r.cursor)?.number
  const typed = typedIn(dialog, writeIn)
  return {
    ...(cursor ? { cursor } : {}),
    checked: new Set(rows.filter(isChecked).map(r => r.number)),
    ...(typed ? { typed } : {}),
  }
}

/** What an answer from the card is to do on screen; `writeIn` is the row taking words, if any. */
export type ClaudeGoal = { writeIn?: number } & (
  | { kind: 'pick'; n: number }
  | { kind: 'multi'; options: number; want: ReadonlySet<number>; typed?: string }
  | { kind: 'writeIn'; typed: string }
  | { kind: 'back' }
)

/** Keys to send next; `last` once they answer. */
export type ClaudeStep = { keys: string[]; last: boolean }

export const typing = (text: string) => [...text.replace(/\s+/g, ' ').trim()].map(c => (c === ' ' ? 'space' : c))

/** The keys that take the screen one step toward the goal; none where it is not as expected. A digit
 * typed in the row taking words would be words, so the cursor leaves it first. */
export function claudeNextKeys(s: ClaudeScreen, goal: ClaudeGoal): ClaudeStep | undefined {
  const { cursor } = s
  const { writeIn } = goal
  if (cursor === undefined) return undefined
  const step = (keys: string[], last = false) => ({ keys, last })
  const inWords = cursor === writeIn
  if (goal.kind === 'back') return inWords ? step(['up']) : step(['left'], true)

  // The row's words as the card has them: none for a choice, so none go with it as a note.
  const words = goal.kind === 'pick' ? '' : (goal.typed ?? '')
  if (writeIn !== undefined) {
    const toward = step([cursor === 'next' || cursor > writeIn ? 'up' : 'down'])
    if (squash(words) !== squash(s.typed ?? '')) {
      if (!inWords) return toward
      // Other words, as typed before going back, cleared to type these.
      return step(s.typed ? ['ctrl+u'] : typing(words))
    }
    if (goal.kind === 'writeIn') return inWords ? step(['enter'], true) : toward
  }
  if (goal.kind === 'pick') return inWords ? step(['up']) : step([String(goal.n)], true)
  if (goal.kind !== 'multi') return undefined
  const { options, want } = goal
  const toggle = Array.from({ length: options }, (_, i) => i + 1).find(n => s.checked.has(n) !== want.has(n))
  if (toggle) return step([inWords ? 'up' : String(toggle)])
  return cursor === 'next' ? step(['enter'], true) : step(['down'])
}

export type ClaudeIo = {
  read: () => Promise<string>
  send: (keys: string[]) => Promise<unknown>
  /** A while between reads. */
  pause: () => Promise<void>
  /** Still wanted: the card is up and this answer is the latest. */
  live: () => boolean
}

const POLLS = 16
const standOf = (s: ClaudeScreen) => `${s.cursor}\0${[...s.checked].sort().join(',')}\0${s.typed ?? ''}`

/** Answers a step at a time: Claude Code drops keys that reach it together while it is busy, so
 * each is sent only once the screen shows the one before it taken. `stuck` where the screen is not
 * as expected, or does not change. */
export async function driveClaude(io: ClaudeIo, goal: ClaudeGoal): Promise<'sent' | 'stuck' | 'gone'> {
  const read = async () => claudeScreen(await io.read(), goal.writeIn)
  let s = await read()
  for (let steps = 0; steps < 40; steps += 1) {
    if (!io.live()) return 'gone'
    const step = claudeNextKeys(s, goal)
    if (!step) return 'stuck'
    await io.send(step.keys)
    if (step.last) return 'sent'
    // Changed, then the same twice: what is typed shows up a part at a time.
    const was = standOf(s)
    let seen = was
    let settled = false
    for (let poll = 0; poll < POLLS && !settled; poll += 1) {
      await io.pause()
      if (!io.live()) return 'gone'
      s = await read()
      const now = standOf(s)
      settled = now !== was && now === seen
      seen = now
    }
    if (!settled) return 'stuck'
  }
  return 'stuck'
}
