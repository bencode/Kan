// What a tool call is shown by: the one argument that says what it works on, and for an edit the
// lines it added and removed.

const FIELD: Readonly<Record<string, string>> = {
  Bash: 'command',
  Read: 'file_path',
  Edit: 'file_path',
  MultiEdit: 'file_path',
  Write: 'file_path',
  NotebookEdit: 'notebook_path',
  Grep: 'pattern',
  Glob: 'pattern',
  Agent: 'description',
  Task: 'description',
  WebFetch: 'url',
  WebSearch: 'query',
  Skill: 'skill',
}

export const isObject = (v: unknown): v is Record<string, unknown> => typeof v === 'object' && v !== null

const firstLine = (s: string) => s.trim().split('\n')[0] ?? ''

/** The argument the call works on, its first line; else its first text argument. */
export function targetOf(name: string, input: unknown): string {
  if (!isObject(input)) return ''
  const own = input[FIELD[name] ?? '']
  if (typeof own === 'string') return firstLine(own)
  const any = Object.values(input).find(v => typeof v === 'string')
  return typeof any === 'string' ? firstLine(any) : ''
}

const linesOf = (v: unknown) => (typeof v === 'string' && v ? v.split('\n') : [])

/** Lines a replacement adds and removes, without those it keeps at its start and end: agents send
 * some along to say where it goes. */
function replaced(before: string[], after: string[]): { add: number; del: number } {
  const most = Math.min(before.length, after.length)
  let start = 0
  while (start < most && before[start] === after[start]) start++
  let end = 0
  while (end < most - start && before.at(-1 - end) === after.at(-1 - end)) end++
  return { add: after.length - start - end, del: before.length - start - end }
}

/** Lines added and removed by an edit or a write. */
export function editOf(name: string, input: unknown): { add: number; del: number } | undefined {
  if (!isObject(input)) return undefined
  if (name === 'Write') return { add: linesOf(input.content).length, del: 0 }
  if (name !== 'Edit' && name !== 'MultiEdit') return undefined
  // Claude Code's edits, or pi's.
  const edits = Array.isArray(input.edits) ? input.edits.filter(isObject) : [input]
  return edits.reduce<{ add: number; del: number }>(
    (sum, e) => {
      const { add, del } = replaced(linesOf(e.old_string ?? e.oldText), linesOf(e.new_string ?? e.newText))
      return { add: sum.add + add, del: sum.del + del }
    },
    { add: 0, del: 0 },
  )
}

/** Lines a unified diff adds and removes. */
export function diffOf(diff: string): { add: number; del: number } {
  const rows = diff.split('\n')
  return {
    add: rows.filter(r => r.startsWith('+') && !r.startsWith('+++')).length,
    del: rows.filter(r => r.startsWith('-') && !r.startsWith('---')).length,
  }
}

/** A model as people say it: claude-opus-5-5 as opus 5.5. */
export const modelName = (id: string) =>
  id.replace(/^claude-([a-z]+)-(\d+)-(\d+)(?:-\d{8})?$/, '$1 $2.$3').replace(/^claude-/, '')
