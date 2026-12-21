// Pure parser for blocked agent terminal prompts (agy, claude, codex, pi) read via
// `agent.read(source: "visible", format: "text")` and relative arrow-key dispatch sequences for
// `agent.send_keys`. Supports single-select numbered menus, checkbox multi-select numbered menus,
// and safe degradation to `raw` for any non-standard interaction.

export type TerminalPromptOption = {
  /** 1-based option number rendered in the TUI (1..9). */
  number: number
  /** Option text with wrapped continuation lines joined by spaces. */
  label: string
  /** True for the single option currently highlighted by the TUI cursor. */
  selected: boolean
  /** Shown under the label, where the agent tells it apart (Claude Code's AskUserQuestion). */
  description?: string
  /** A menu's free-text row, whose words are typed into it (Claude Code's AskUserQuestion, and
   * what to change in its plan). */
  writeIn?: boolean
  /** The words in the free-text row, where some are typed. */
  typed?: string
}

export type TerminalPromptMultiOption = TerminalPromptOption & {
  /** Checkbox state for toggleable options; undefined for non-checkbox rows (e.g. "Write-in..."). */
  checked?: boolean
}

export type TerminalPrompt =
  | {
      kind: 'menu'
      /** Optional short dialog heading above the top horizontal rule (e.g. "Command"). */
      heading?: string
      /** Context lines above the options (reason, command, question). */
      body: string
      options: TerminalPromptOption[]
      /** 0-based index in `options` where `options[selectedIndex].selected === true`. */
      selectedIndex: number
      /** True when footer chrome or an option advertises Esc cancel/skip. */
      canCancel: boolean
      /** The question before can be gone back to (Claude Code's AskUserQuestion). */
      canGoBack?: boolean
      /** Stable content fingerprint for stale-click guard and post-send change detection. */
      fingerprint: string
    }
  | {
      kind: 'multiselect'
      heading?: string
      body: string
      options: TerminalPromptMultiOption[]
      selectedIndex: number
      canCancel: boolean
      canGoBack?: boolean
      fingerprint: string
    }
  | {
      kind: 'raw'
      /** Trimmed bottom visible-screen excerpt (capped to 24 lines). */
      excerpt: string
      canCancel: boolean
      fingerprint: string
    }

const MAX_FOOTER_SCAN = 6
const MAX_FOOTER_LINES = 4
const MAX_RAW_LINES = 24
const MAX_HEADING_LEN = 40

/** The rule above a dialog: drawn, not the dashes a command may hold. */
const DIALOG_RULE = /^[ \t]*[─━═]{8,}[ \t]*$/
const HR_LINE = /^[ \t]*[─━═-]{8,}[ \t]*$/
/** A rule with a label in it, as Claude Code draws a named session's name on its prompt box. */
const NAMED_RULE = /^[ \t]*[─━═]{8,}[ \t]+\S.*[─━═][ \t]*$/
const BOX_BOTTOM = /^[ \t]*[└╰][─━═]+[┘╯][ \t]*$/
const BOX_TOP = /^[ \t]*[┌╭][─━═]+[┐╮][ \t]*$/
const OPTION_START = /^([ \t]*)(?:([>❯›▸])[ \t]+)?([1-9])\.[ \t]+(.+?)[ \t]*$/
const CHECKBOX_PREFIX = /^(\[[ xX✓✔]\]|[☐☑◻◼])\s+(.+)$/
const CHECKED_MARK = /[xX✓✔☑◼]/
/** What an agent marks its activity with, without the `*` and `>` a command's lines may start with. */
const ACTIVITY = /^[•⏺○●❯›▸·✢✳✶✻✽]/
const BULLET_OR_MARKER = /^[•⏺○●>❯›▸*·✢✳✶✻✽]/

const FOOTER_HINT =
  /(?:esc\s+(?:to\s+)?(?:cancel|skip|close)|↑\/↓|↑↓|(?:arrow\s+keys|arrows)\s+to\s+navigate|enter\s+(?:to\s+)?(?:confirm|select|continue|submit)|space\s+(?:to\s+)?(?:toggle|select)|tab\s+(?:to\s+)?amend|ctrl\+[a-z]\s+(?:edit|to\s+explain|to\s+toggle)|\?\s+for\s+shortcuts|\bf\s+full\s+diff\b)/i
const CANCEL_HINT = /(?:\besc\s+(?:to\s+)?(?:cancel|skip|back)\b|\(esc\))/i
/** A key hint under an option, as Claude Code's `shift+tab to approve with this feedback`. */
const KEY_HINT = /^(?:shift\+tab|tab|ctrl\+\S+|esc|enter)\s+to\s/i
/** Claude Code's row for what to change in its plan: its words, once typed, take its place, but the
 * hint under it stays. */
const WRITE_IN = /^Tell Claude what to change$/
const WRITE_IN_HINT = /\bwith this feedback\b/i
/** A label and, after a gap, what it does, as Codex sets them side by side. */
const COLUMNS = /^(\S.*?)[ \t]{2,}(\S.*)$/
const MULTI_SELECT_HINT = /\bspace\s+(?:to\s+)?(?:toggle|select)\b/i
const STATUS_TRAILING_LINE =
  /(?:^\s*\d+\s+tasks?\s+\(|^\s*[◻◼✔]\s+\S|^\s*…\s+\+\d+\s+pending\s*$|·\s*(?:low|medium|high|max|auto)\s*$)/i

function trimTrailingBlank(lines: string[]): string[] {
  let end = lines.length
  while (end > 0 && !lines[end - 1]?.trim()) end -= 1
  return lines.slice(0, end)
}

function trimEdgeBlank(lines: string[]): string[] {
  let start = 0
  while (start < lines.length && !lines[start]?.trim()) start += 1
  let end = lines.length
  while (end > start && !lines[end - 1]?.trim()) end -= 1
  return lines.slice(start, end)
}

function isFooterChrome(line: string): boolean {
  const trimmed = line.trim()
  return BOX_BOTTOM.test(line) || HR_LINE.test(line) || NAMED_RULE.test(line) || FOOTER_HINT.test(trimmed)
}

/** Strips bottom TUI key-hint chrome (including wrapped model status or Claude task panels below
 * the footer hint) and extracts footer capability flags. */
function stripFooter(lines: string[]): {
  content: string[]
  canCancel: boolean
  hasMultiSelectHint: boolean
} {
  let end = lines.length
  let canCancel = false
  let hasMultiSelectHint = false

  // Find the last footer-hint line within the bottom window so wrapped status lines or task panels
  // beneath `esc to cancel` do not block footer stripping.
  let hintIdx = -1
  let seenNonEmpty = 0
  for (let i = end - 1; i >= 0 && seenNonEmpty < MAX_FOOTER_SCAN; i -= 1) {
    const line = lines[i] ?? ''
    const trimmed = line.trim()
    if (!trimmed) continue
    seenNonEmpty += 1
    if (FOOTER_HINT.test(trimmed)) {
      const below = lines.slice(i + 1, end).filter(l => l.trim().length > 0)
      const belowAllChrome = below.every(l => isFooterChrome(l) || STATUS_TRAILING_LINE.test(l.trim()))
      if (belowAllChrome) {
        hintIdx = i
        break
      }
    }
  }

  if (hintIdx >= 0) {
    for (let i = hintIdx; i < end; i += 1) {
      const trimmed = (lines[i] ?? '').trim()
      if (CANCEL_HINT.test(trimmed)) canCancel = true
      if (MULTI_SELECT_HINT.test(trimmed)) hasMultiSelectHint = true
    }
    end = hintIdx
  }

  let stripped = 0
  while (end > 0 && stripped < MAX_FOOTER_LINES) {
    const line = lines[end - 1] ?? ''
    const trimmed = line.trim()
    if (!trimmed) {
      end -= 1
      continue
    }
    if (isFooterChrome(line)) {
      if (CANCEL_HINT.test(trimmed)) canCancel = true
      if (MULTI_SELECT_HINT.test(trimmed)) hasMultiSelectHint = true
      end -= 1
      stripped += 1
      continue
    }
    break
  }

  return {
    content: trimTrailingBlank(lines.slice(0, end)),
    canCancel,
    hasMultiSelectHint,
  }
}

/** Extracts an optional dialog heading and context body above `menuStart`. The body is whole: what is
 * left out is neither seen before it is approved nor missed when it changes. */
function extractContext(lines: string[], menuStart: number): { heading?: string; body: string } {
  let hrIdx = -1
  for (let i = menuStart - 1; i >= 0; i -= 1) {
    const line = lines[i] ?? ''
    if (DIALOG_RULE.test(line) || BOX_TOP.test(line)) {
      hrIdx = i
      break
    }
  }

  if (hrIdx >= 0) {
    const bodyLines = trimEdgeBlank(lines.slice(hrIdx + 1, menuStart))
    let heading: string | undefined
    for (let i = hrIdx - 1; i >= Math.max(0, hrIdx - 2); i -= 1) {
      const candidate = (lines[i] ?? '').trim()
      if (!candidate) continue
      if (
        candidate.length <= MAX_HEADING_LEN &&
        !HR_LINE.test(candidate) &&
        !BULLET_OR_MARKER.test(candidate)
      ) {
        heading = candidate
      }
      break
    }
    return {
      ...(heading ? { heading } : {}),
      body: bodyLines.join('\n'),
    }
  }

  // Without a divider, stop above prior chat/spinner activity markers so elapsed timers or old
  // turns are not pulled into the prompt body or fingerprint.
  let start = 0
  for (let i = menuStart - 1; i >= 0; i -= 1) {
    const trimmed = (lines[i] ?? '').trim()
    if (ACTIVITY.test(trimmed)) {
      start = i + 1
      break
    }
  }
  const bodyLines = trimEdgeBlank(lines.slice(start, menuStart))
  return { body: bodyLines.join('\n') }
}

/** Extracts a clean trimmed excerpt for `raw` fallback mode. */
function buildRawExcerpt(lines: string[]): string {
  let hrIdx = -1
  for (let i = lines.length - 1; i >= 0; i -= 1) {
    const line = lines[i] ?? ''
    if (HR_LINE.test(line) || BOX_TOP.test(line)) {
      hrIdx = i
      break
    }
  }
  const region = hrIdx >= 0 ? trimEdgeBlank(lines.slice(hrIdx + 1)) : trimEdgeBlank(lines)
  const chosen = region.length > 0 ? region : trimEdgeBlank(lines)
  return chosen.slice(-MAX_RAW_LINES).join('\n')
}

/** What tells the dialog from another: all of it. Two permissions can differ in the command alone. */
function promptAnchor(body: string): string {
  return body
    .split('\n')
    .map(l => l.trim())
    .filter(Boolean)
    .join('\n')
}

type OptionHit = {
  lineIndex: number
  number: number
  selected: boolean
  firstLine: string
}

/** Parses a visible terminal screen snapshot into a single-select menu, checkbox multi-select
 * menu, or safe `raw` excerpt. */
export function parseTerminalPrompt(screen: string): TerminalPrompt | undefined {
  const rawLines = screen.replace(/\r\n?/g, '\n').split('\n')
  const trimmed = trimTrailingBlank(rawLines)
  if (!trimmed.length) return undefined

  const { content, canCancel: footerCancel, hasMultiSelectHint } = stripFooter(trimmed)
  if (!content.length) return undefined

  const rawFallback = (): TerminalPrompt => {
    const excerpt = buildRawExcerpt(content)
    return {
      kind: 'raw',
      excerpt,
      canCancel: footerCancel,
      fingerprint: `raw\0${excerpt}`,
    }
  }

  // Locate option start lines in the dialog region.
  const hits: OptionHit[] = []
  for (let i = 0; i < content.length; i += 1) {
    const line = content[i] ?? ''
    const m = OPTION_START.exec(line)
    if (!m?.[3] || !m[4]) continue
    hits.push({
      lineIndex: i,
      number: Number(m[3]),
      selected: Boolean(m[2]),
      firstLine: m[4].trim(),
    })
  }

  if (hits.length < 2) return rawFallback()

  // Walk backward from the last hit to collect the trailing sequential `1..N` menu.
  const lastHit = hits[hits.length - 1]
  if (!lastHit || lastHit.number < 2) return rawFallback()

  const menuHits: OptionHit[] = [lastHit]
  let expected = lastHit.number - 1
  for (let i = hits.length - 2; i >= 0 && expected >= 1; i -= 1) {
    const prev = hits[i]
    const next = menuHits[0]
    if (!prev || !next) break
    if (prev.number !== expected) return rawFallback()
    const between = content.slice(prev.lineIndex + 1, next.lineIndex)
    if (between.some(l => !l.trim() || HR_LINE.test(l) || BOX_TOP.test(l) || BOX_BOTTOM.test(l))) {
      return rawFallback()
    }
    menuHits.unshift(prev)
    expected -= 1
  }

  if (expected !== 0 || menuHits.length < 2 || menuHits.length > 9) return rawFallback()

  // Ensure the menu sits at the bottom of the dialog (no trailing paragraph after a blank line).
  const lastOptionLine = lastHit.lineIndex
  const afterLast: string[] = []
  let sawBlankAfterLast = false
  let nonEmptyAfterBlank = 0
  for (let i = lastOptionLine + 1; i < content.length; i += 1) {
    const line = content[i] ?? ''
    if (!line.trim()) {
      sawBlankAfterLast = true
      continue
    }
    if (HR_LINE.test(line) || BOX_TOP.test(line) || BOX_BOTTOM.test(line)) {
      return rawFallback()
    }
    if (sawBlankAfterLast) {
      nonEmptyAfterBlank += 1
    } else {
      afterLast.push(line.trim())
    }
  }
  if (nonEmptyAfterBlank > 1) return rawFallback()

  // Require exactly one active cursor marker (`>`, `❯`, `›`, `▸`).
  const selectedIndices = menuHits.flatMap((h, idx) => (h.selected ? [idx] : []))
  if (selectedIndices.length !== 1) return rawFallback()
  const selectedIndex = selectedIndices[0] ?? 0

  // Assemble full labels by joining wrapped continuation lines for each option.
  const rawOptions: TerminalPromptOption[] = menuHits.map((hit, idx) => {
    const nextStart = menuHits[idx + 1]?.lineIndex
    const contLines =
      nextStart !== undefined
        ? content
            .slice(hit.lineIndex + 1, nextStart)
            .map(l => l.trim())
            .filter(Boolean)
        : afterLast
    const hints = contLines.filter(l => KEY_HINT.test(l))
    const words = contLines.filter(l => !KEY_HINT.test(l))
    const join = (lines: string[]) => lines.join(' ').replace(/\s+/g, ' ').trim()
    // Words typed in a free-text row are not split, whatever spaces they have.
    const writeIn = WRITE_IN.test(join([hit.firstLine, ...words])) || hints.some(h => WRITE_IN_HINT.test(h))
    const [, first = hit.firstLine, beside] = (writeIn ? undefined : COLUMNS.exec(hit.firstLine)) ?? []
    // A description wraps within its own column.
    const label = join(beside ? [first] : [first, ...words])
    const description = beside ? join([beside, ...words]) : undefined
    return {
      number: hit.number,
      label,
      selected: hit.selected,
      ...(description ? { description } : {}),
      ...(writeIn ? { writeIn: true } : {}),
      ...(writeIn && !WRITE_IN.test(label) ? { typed: label } : {}),
    }
  })

  const firstOptionLine = menuHits[0]?.lineIndex ?? 0
  const { heading, body } = extractContext(content, firstOptionLine)
  const canCancel = footerCancel || rawOptions.some(o => CANCEL_HINT.test(o.label))
  const anchor = promptAnchor(body)

  const hasCheckboxes = rawOptions.some(o => CHECKBOX_PREFIX.test(o.label))
  if (hasCheckboxes) {
    const options: TerminalPromptMultiOption[] = rawOptions.map(o => {
      const m = CHECKBOX_PREFIX.exec(o.label)
      if (!m?.[1] || !m[2]) return o
      return {
        number: o.number,
        label: m[2].trim(),
        selected: o.selected,
        checked: CHECKED_MARK.test(m[1]),
      }
    })
    const optionKey = options
      .map(o => `${o.number}:${o.checked === undefined ? '-' : o.checked ? '1' : '0'}:${o.label}`)
      .join('\n')
    const fingerprint = `multiselect\0${heading ?? ''}\0${anchor}\0${selectedIndex}\0${optionKey}`
    return {
      kind: 'multiselect',
      ...(heading ? { heading } : {}),
      body,
      options,
      selectedIndex,
      canCancel,
      fingerprint,
    }
  }

  // Footer advertised Space multi-select, but no checkboxes were found: degrade safely.
  if (hasMultiSelectHint) return rawFallback()

  const optionKey = rawOptions.map(o => `${o.number}:${o.label}`).join('\n')
  const fingerprint = `menu\0${heading ?? ''}\0${anchor}\0${selectedIndex}\0${optionKey}`

  return {
    kind: 'menu',
    ...(heading ? { heading } : {}),
    body,
    options: rawOptions,
    selectedIndex,
    canCancel,
    fingerprint,
  }
}

/** Computes the individual `agent.send_keys` steps to move from `selectedIndex` to `targetIndex` and confirm. */
export function answerKeySteps(selectedIndex: number, targetIndex: number): string[] {
  const delta = targetIndex - selectedIndex
  const dir = delta > 0 ? 'down' : 'up'
  return [...Array<string>(Math.abs(delta)).fill(dir), 'enter']
}

/** Computes minimal `up`/`down` + `space` steps to reach `desiredChecked` (by 1-based option
 * `number`) and submits with `enter` while positioned on a checkbox row (never on `Write-in...`). */
export function multiSelectKeySteps(
  selectedIndex: number,
  options: readonly TerminalPromptMultiOption[],
  desiredChecked: ReadonlySet<number>,
): string[] {
  const steps: string[] = []
  let cursor = selectedIndex

  const moveTo = (target: number) => {
    const delta = target - cursor
    if (delta === 0) return
    const dir = delta > 0 ? 'down' : 'up'
    for (let i = 0; i < Math.abs(delta); i += 1) steps.push(dir)
    cursor = target
  }

  for (let idx = 0; idx < options.length; idx += 1) {
    const opt = options[idx]
    if (!opt || opt.checked === undefined) continue
    const want = desiredChecked.has(opt.number)
    if (want !== opt.checked) {
      moveTo(idx)
      steps.push('space')
    }
  }

  if (options[cursor]?.checked === undefined) {
    const firstCheckbox = options.findIndex(o => o.checked !== undefined)
    if (firstCheckbox >= 0) moveTo(firstCheckbox)
  }

  steps.push('enter')
  return steps
}
