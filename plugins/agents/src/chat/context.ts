// How much of its context an agent has in use, from its record: Codex tells the window too, Claude
// Code only the tokens of its last reply, none after it compacts until it replies again.

import { isObject } from './tools.ts'

/** `share` in percent, where the window is known. */
export type Context = { tokens?: number; share?: number }

const count = (v: unknown) => (typeof v === 'number' ? v : 0)

function claude(line: Record<string, unknown>): Context | undefined {
  if (line.type === 'system' && line.subtype === 'compact_boundary') return {}
  if (line.type !== 'assistant' || line.isSidechain === true || !isObject(line.message)) return undefined
  const { usage } = line.message
  if (!isObject(usage)) return undefined
  const tokens =
    count(usage.input_tokens) +
    count(usage.cache_read_input_tokens) +
    count(usage.cache_creation_input_tokens) +
    count(usage.output_tokens)
  return tokens ? { tokens } : undefined
}

function codex(line: Record<string, unknown>): Context | undefined {
  const { payload } = line
  if (!isObject(payload) || payload.type !== 'token_count' || !isObject(payload.info)) return undefined
  const { last_token_usage: last, model_context_window: window } = payload.info
  const tokens = isObject(last) ? count(last.total_tokens) : 0
  return tokens ? { tokens, ...(count(window) ? { share: (tokens / count(window)) * 100 } : {}) } : undefined
}

const READERS: Readonly<Record<string, (line: Record<string, unknown>) => Context | undefined>> = { claude, codex }

export function contextOf(kind: string | undefined, lines: unknown[]): Context | undefined {
  const read = kind ? READERS[kind] : undefined
  if (!read) return undefined
  for (let i = lines.length - 1; i >= 0; i -= 1) {
    const line = lines[i]
    const context = isObject(line) ? read(line) : undefined
    if (context) return context
  }
  return undefined
}
