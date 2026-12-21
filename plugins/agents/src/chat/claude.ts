// Claude Code's transcript (a JSON line per message part): what was asked, the replies, thinking
// and tool calls of the main conversation, the tools' results, and how long each turn took.

import { standing } from './lines.ts'
import { editOf, isObject, targetOf } from './tools.ts'
import type { Asked, AskQuestion, Entry } from './types.ts'

type Block = Record<string, unknown>

const blocksOf = (content: unknown): Block[] =>
  typeof content === 'string'
    ? [{ type: 'text', text: content }]
    : Array.isArray(content)
      ? content.filter(isObject)
      : []

const text = (v: unknown) => (typeof v === 'string' ? v : '')

type Plan = { text: string; written: boolean }

/** The plan as it stands after a call. In plan mode it is kept in a file, and ExitPlanMode's own copy
 * is of before what was written in the same reply, so what was written goes first. Empty where an
 * edit does not fit: rather no plan to approve than an old one. */
function planAfter(plan: Plan, name: string, input: unknown): Plan {
  if (!isObject(input)) return plan
  if (name === 'ExitPlanMode') return { text: plan.written ? plan.text : text(input.plan) || plan.text, written: false }
  if (!/\/plans\/[^/]+\.md$/.test(text(input.file_path))) return plan
  if (name === 'Write') return { text: text(input.content), written: true }
  if (name !== 'Edit') return name === 'MultiEdit' ? { text: '', written: true } : plan
  const [from, to] = [text(input.old_string), text(input.new_string)]
  if (!from || !plan.text.includes(from)) return { text: '', written: true }
  const edited = input.replace_all === true ? plan.text.replaceAll(from, () => to) : plan.text.replace(from, () => to)
  return { text: edited, written: true }
}

/** An AskUserQuestion call's questions, each with its options; none if any is malformed. */
function questionsOf(input: unknown): AskQuestion[] | undefined {
  const qs = isObject(input) && Array.isArray(input.questions) ? input.questions : []
  const read = qs.flatMap((q): AskQuestion[] => {
    const options = isObject(q) && Array.isArray(q.options) ? q.options.filter(isObject) : []
    if (!isObject(q) || typeof q.question !== 'string' || !options.length) return []
    return [
      {
        question: q.question,
        header: text(q.header),
        multiSelect: q.multiSelect === true,
        options: options.map(o => ({ label: text(o.label), description: text(o.description) })),
      },
    ]
  })
  return read.length && read.length === qs.length ? read : undefined
}

/** Text Claude Code adds of its own: a task's end, reminders, a command's output. */
const OWN =
  /^\s*<(task-notification|system-reminder|local-command-stdout|local-command-caveat|bash-stdout|bash-input)/
const COMMAND = /<command-name>(.*?)<\/command-name>/
const ARGS = /<command-args>([\s\S]*?)<\/command-args>/

const resultText = (content: unknown): string =>
  typeof content === 'string'
    ? content
    : blocksOf(content)
        .map(b => text(b.text))
        .join('\n')

/** What the user said in a line, if it is theirs. */
function asked(blocks: Block[]): Asked | 'interrupted' | undefined {
  const texts = blocks.filter(b => b.type === 'text').map(b => text(b.text))
  const data = blocks.flatMap(b => {
    const s = isObject(b.source) ? b.source : {}
    return b.type === 'image' && s.type === 'base64'
      ? [`data:${text(s.media_type)};base64,${text(s.data)}`]
      : []
  })
  const said = texts.join('\n')
  if (said.startsWith('[Request interrupted')) return 'interrupted'
  if (!said.trim() && !data.length) return undefined
  if (OWN.test(said)) return undefined
  const command = COMMAND.exec(said)
  const words = command ? `${command[1] ?? ''} ${ARGS.exec(said)?.[1] ?? ''}`.trim() : said
  return { text: words, images: [], data }
}

const timeOf = (line: Record<string, unknown>) => Date.parse(text(line.timestamp)) || 0

/** A main-conversation line's place: a question is a user line that is not a tool's result. */
function nodeOf(line: Record<string, unknown>) {
  if (typeof line.uuid !== 'string' || line.isSidechain) return undefined
  const message = isObject(line.message) ? line.message : {}
  const asks =
    line.type === 'user' && !line.isMeta && !blocksOf(message.content).some(b => b.type === 'tool_result')
  return { id: line.uuid, parent: text(line.parentUuid), asks }
}

export function claudeEntries(lines: unknown[]): Entry[] {
  let before = 0
  let plan: Plan = { text: '', written: false }
  return standing(lines.filter(isObject), nodeOf).flatMap((line): Entry[] => {
    const at = timeOf(line)
    const was = before
    if (at) before = at
    if (line.type === 'system') {
      if (line.subtype === 'turn_duration' && typeof line.durationMs === 'number')
        return [{ kind: 'end', took: line.durationMs, at }]
      if (line.subtype === 'compact_boundary')
        return [{ kind: 'item', at, item: { kind: 'note', note: 'compacted' } }]
      return []
    }
    if (line.isSidechain || line.isMeta || line.isCompactSummary) return []
    if (line.type === 'attachment') {
      // What the user sent while it worked, taken in between: recorded only here.
      const sent = isObject(line.attachment) ? line.attachment : {}
      if (sent.type !== 'queued_command' || sent.commandMode !== 'prompt') return []
      const you = asked(blocksOf(sent.prompt))
      return you && you !== 'interrupted' ? [{ kind: 'you', id: text(line.uuid) || String(at), at, you }] : []
    }
    const message = isObject(line.message) ? line.message : {}
    const blocks = blocksOf(message.content)
    if (line.type === 'user') {
      const results = blocks.flatMap((b): Entry[] =>
        b.type === 'tool_result'
          ? [
              {
                kind: 'result',
                id: text(b.tool_use_id),
                output: resultText(b.content),
                error: b.is_error === true,
              },
            ]
          : [],
      )
      if (results.length) return results
      const you = asked(blocks)
      if (you === 'interrupted') return [{ kind: 'item', at, item: { kind: 'note', note: 'interrupted' } }]
      return you ? [{ kind: 'you', id: text(line.uuid) || String(at), at, you }] : []
    }
    if (line.type !== 'assistant') return []
    const model: Entry[] =
      typeof message.model === 'string' && message.model !== '<synthetic>'
        ? [{ kind: 'model', model: message.model }]
        : []
    return [
      ...model,
      ...blocks.flatMap((b): Entry[] => {
        if (b.type === 'text' && text(b.text).trim())
          return [{ kind: 'item', at, item: { kind: 'text', text: text(b.text) } }]
        if (b.type === 'thinking' && text(b.thinking).trim())
          return [
            {
              kind: 'item',
              at,
              item: {
                kind: 'thinking',
                text: text(b.thinking),
                ...(was && at > was ? { ms: at - was } : {}),
              },
            },
          ]
        if (b.type !== 'tool_use') return []
        const name = text(b.name)
        plan = planAfter(plan, name, b.input)
        if (name === 'ExitPlanMode' && plan.text.trim()) return [{ kind: 'item', at, item: { kind: 'plan', text: plan.text } }]
        const edit = editOf(name, b.input)
        const questions = name === 'AskUserQuestion' ? questionsOf(b.input) : undefined
        return [
          {
            kind: 'item',
            at,
            item: {
              kind: 'tool',
              id: text(b.id),
              name,
              target: questions?.[0]?.question ?? targetOf(name, b.input),
              error: false,
              done: false,
              ...(edit ? { edit } : {}),
              ...(questions ? { questions } : {}),
            },
          },
        ]
      }),
    ]
  })
}
