import { describe, it } from 'node:test'
import { expect } from './expect.ts'
import { answerKeySteps, multiSelectKeySteps, parseTerminalPrompt } from '../src/ask/terminal-prompt.ts'

describe('parseTerminalPrompt', () => {
  it('parses an agy Command permission prompt with wrapped multi-line options', () => {
    const screen = [
      '  然后你整理一下其他队员：长久没用的先退出来',
      '',
      '○ Thought for 3m 1s (Identified active foreground process...)',
      '● Explored 1 file (SKILL.md)',
      '● Ran 45 commands',
      '',
      'Command',
      '──────────────────────────────────────────────────────────────────────',
      '',
      'Reason: The command uses agent-send to message a pre-existing local agent (Gödel).',
      'Requesting permission for:',
      '  /Users/bencode/.agents/skills/isbell-tools/agent-send Gödel "hello"',
      '',
      'Run this command?',
      '> 1. Yes, run command',
      '  2. Yes, and always allow in this conversation for commands that start with',
      "  '/Users/bencode/.agents/skills/isbell-tools/agent-send'",
      "  3. Yes, and always allow for commands that start with '/Users/bencode/.agents/skills/isbell-",
      "tools/agent-send' (Persist to settings.json)",
      '  4. No, cancel',
      '',
      '  ↑/↓ Navigate · tab Amend · ctrl+g edit/expand command',
      '  esc to cancel                                          auto · Gemini 4 Neon · high',
    ].join('\n')

    const parsed = parseTerminalPrompt(screen)
    expect(parsed?.kind).toBe('menu')
    if (parsed?.kind !== 'menu') return
    expect(parsed.heading).toBe('Command')
    expect(parsed.body).toContain('Requesting permission for:')
    expect(parsed.body).toContain('Run this command?')
    expect(parsed.selectedIndex).toBe(0)
    expect(parsed.canCancel).toBe(true)
    expect(parsed.options).toEqual([
      { number: 1, label: 'Yes, run command', selected: true },
      {
        number: 2,
        label:
          "Yes, and always allow in this conversation for commands that start with '/Users/bencode/.agents/skills/isbell-tools/agent-send'",
        selected: false,
      },
      {
        number: 3,
        label:
          "Yes, and always allow for commands that start with '/Users/bencode/.agents/skills/isbell- tools/agent-send' (Persist to settings.json)",
        selected: false,
      },
      { number: 4, label: 'No, cancel', selected: false },
    ])
  })

  it('parses narrow-terminal agy footer where model status wraps below esc to cancel', () => {
    const screen = [
      'Run this command?',
      '> 1. Yes, run command',
      '  2. No, cancel',
      '',
      '  ↑/↓ Navigate · tab Amend',
      '  esc to cancel',
      '  auto · Gemini 4 Neon · high',
    ].join('\n')

    const parsed = parseTerminalPrompt(screen)
    expect(parsed?.kind).toBe('menu')
    if (parsed?.kind !== 'menu') return
    expect(parsed.canCancel).toBe(true)
    expect(parsed.options.map(o => o.label)).toEqual(['Yes, run command', 'No, cancel'])
  })

  it('parses Claude Code prompt with task panel below Esc to cancel', () => {
    const screen = [
      '──────────────────────────────────────────────────',
      'Bash command',
      '',
      '  rm -rf ./dist',
      '',
      'Do you want to proceed?',
      '  1. Yes',
      "❯ 2. Yes, and don't ask again for rm commands in /w/app",
      '  3. No, and tell Claude what to do differently',
      '',
      'Enter to select · ↑/↓ to navigate · Esc to cancel',
      '──────────────────────────────────────────────────',
      '  2 tasks (0 done, 2 open)',
      '  ◻ Fix tests',
    ].join('\n')

    const parsed = parseTerminalPrompt(screen)
    expect(parsed?.kind).toBe('menu')
    if (parsed?.kind !== 'menu') return
    expect(parsed.selectedIndex).toBe(1)
    expect(parsed.canCancel).toBe(true)
    expect(parsed.body).toContain('rm -rf ./dist')
    expect(parsed.options.map(o => [o.number, o.selected])).toEqual([
      [1, false],
      [2, true],
      [3, false],
    ])
  })

  it("parses Claude Code's plan approval in a named session, its name on the rule below", () => {
    const screen = [
      '─'.repeat(117),
      ' Ready to code?',
      '',
      ' Here is the plan:',
      '  # Fix the outline',
      '',
      '   Would you like to proceed?',
      '',
      '   ❯ 1. Yes, and use auto mode',
      '     2. Yes, manually approve edits',
      '     3. Tell Claude what to change',
      '',
      '   ctrl+g to edit in Vim · ~/.claude/plans/fix-outline.md · Esc to cancel',
      `${'─'.repeat(93)} ask-user-question-chat-answer ─`,
    ].join('\n')

    const parsed = parseTerminalPrompt(screen)
    expect(parsed).toMatchObject({ kind: 'menu', selectedIndex: 0, canCancel: true })
    if (parsed?.kind !== 'menu') return
    expect(parsed.options.map(o => o.label)).toEqual([
      'Yes, and use auto mode',
      'Yes, manually approve edits',
      'Tell Claude what to change',
    ])
  })

  // As Claude Code 2.1.341 asks, with the hint under the row for what to change.
  const claudePlan = (third: string, cursor: 1 | 3) =>
    [
      '─'.repeat(117),
      '   Would you like to proceed?',
      '',
      `   ${cursor === 1 ? '❯' : ' '} 1. Yes, and use auto mode`,
      '     2. Yes, manually approve edits',
      `   ${cursor === 3 ? '❯' : ' '} 3. ${third}`,
      '        shift+tab to approve with this feedback',
      '',
      '   ctrl+g to edit in Vim · ~/.claude/plans/ancient-wishing-eagle.md · esc to cancel',
    ].join('\n')

  it("takes Claude Code's row for what to change in its plan as one to type in, without the hint under it", () => {
    const parsed = parseTerminalPrompt(claudePlan('Tell Claude what to change', 1))
    if (parsed?.kind !== 'menu') throw new Error('not a menu')
    expect(parsed.options[2]).toEqual({
      number: 3,
      label: 'Tell Claude what to change',
      selected: false,
      writeIn: true,
    })
  })

  it('reads the words typed in that row, which take its label', () => {
    const parsed = parseTerminalPrompt(claudePlan('call it farewell.txt instead', 3))
    if (parsed?.kind !== 'menu') throw new Error('not a menu')
    expect(parsed.options[2]).toMatchObject({ writeIn: true, typed: 'call it farewell.txt instead' })
  })

  it("parses Codex's plan menu, each option apart from what it does, Esc going back", () => {
    const screen = [
      '  • If the file already exists, stop and report instead of overwriting.',
      '  Worked for 6s • 00:57',
      '  Implement this plan?',
      '› 1. Yes, implement this plan          Switch to Default and start coding',
      '  2. Yes, clear context and implement  Start a fresh thread (current context: 1% used)',
      '  3. No, stay in Plan mode             Continue planning with the model',
      '  enter select · esc back',
    ].join('\n')
    const parsed = parseTerminalPrompt(screen)
    expect(parsed).toMatchObject({ kind: 'menu', selectedIndex: 0, canCancel: true })
    if (parsed?.kind !== 'menu') return
    expect(parsed.options.map(({ label, description }) => [label, description])).toEqual([
      ['Yes, implement this plan', 'Switch to Default and start coding'],
      ['Yes, clear context and implement', 'Start a fresh thread (current context: 1% used)'],
      ['No, stay in Plan mode', 'Continue planning with the model'],
    ])
  })

  it('keeps the words typed in a free-text row whole, and a description wrapped in its column', () => {
    const typed = parseTerminalPrompt(claudePlan('call it  farewell.txt', 3))
    if (typed?.kind !== 'menu') throw new Error('not a menu')
    expect(typed.options[2]).toMatchObject({ label: 'call it farewell.txt', typed: 'call it farewell.txt' })
    expect(typed.options[2]?.description).toBeUndefined()

    const narrow = parseTerminalPrompt(
      [
        '  Implement this plan?',
        '› 1. Yes, implement this plan          Switch to Default and start coding',
        '  2. Yes, clear context and implement  Start a fresh thread (current context:',
        '                                       1% used)',
        '  enter select · esc back',
      ].join('\n'),
    )
    if (narrow?.kind !== 'menu') throw new Error('not a menu')
    expect(narrow.options[1]).toMatchObject({
      label: 'Yes, clear context and implement',
      description: 'Start a fresh thread (current context: 1% used)',
    })
  })

  it('finds no menu on an agent waiting at its input box', () => {
    const screen = [
      '⏺ Plan updated.',
      '─'.repeat(117),
      '❯ ',
      '─'.repeat(117),
      '  ⏸ plan mode on (shift+tab to cycle) · ← 1 agent',
    ].join('\n')
    expect(parseTerminalPrompt(screen)?.kind).not.toBe('menu')
  })

  it('parses Codex prompt and excludes prior bullet/spinner lines from body and fingerprint', () => {
    const makeScreen = (elapsed: string) =>
      [
        `• Working (${elapsed})`,
        '',
        'Would you like to run the following command?',
        '  git push origin main',
        '',
        '› 1. Yes, proceed (y)',
        "  2. Yes, and don't ask again for commands that start with `git push` (p)",
        '  3. No, and tell Codex what to do differently (esc)',
        '',
        'Press enter to confirm or esc to cancel',
      ].join('\n')

    const first = parseTerminalPrompt(makeScreen('12s'))
    const second = parseTerminalPrompt(makeScreen('15s'))
    expect(first?.kind).toBe('menu')
    if (first?.kind !== 'menu' || second?.kind !== 'menu') return
    expect(first.body).not.toContain('Working')
    expect(first.body).toContain('git push origin main')
    expect(first.fingerprint).toBe(second.fingerprint)
  })

  it('parses agy multi-select ask_question with checkboxes and Write-in row', () => {
    const screen = [
      'Question 2/2: 这次想重点验证哪些 UI 行为?',
      '',
      '> 1. [ ] (Recommended) 选项样式与间距',
      '  2. [x] 多选勾选交互',
      '  3. [ ] 自定义输入 (Other) 功能',
      '  4. [ ] 提交按钮与回传结果',
      '  5. Write-in...',
      '',
      '  ↑/↓ Navigate · space Toggle · enter Submit · esc Skip',
    ].join('\n')

    const parsed = parseTerminalPrompt(screen)
    expect(parsed?.kind).toBe('multiselect')
    if (parsed?.kind !== 'multiselect') return
    expect(parsed.body).toBe('Question 2/2: 这次想重点验证哪些 UI 行为?')
    expect(parsed.selectedIndex).toBe(0)
    expect(parsed.canCancel).toBe(true)
    expect(parsed.options).toEqual([
      { number: 1, label: '(Recommended) 选项样式与间距', selected: true, checked: false },
      { number: 2, label: '多选勾选交互', selected: false, checked: true },
      { number: 3, label: '自定义输入 (Other) 功能', selected: false, checked: false },
      { number: 4, label: '提交按钮与回传结果', selected: false, checked: false },
      { number: 5, label: 'Write-in...', selected: false },
    ])
  })

  it('degrades space-toggle footer without checkboxes to raw excerpt', () => {
    const screen = [
      'Select items:',
      '> 1. Alpha',
      '  2. Beta',
      '',
      '↑/↓ Navigate · space to toggle · enter Confirm · esc to cancel',
    ].join('\n')

    expect(parseTerminalPrompt(screen)?.kind).toBe('raw')
  })

  it('degrades numbered lists without a single cursor marker to raw excerpt', () => {
    const screen = ['Here are the steps:', '1. Build the package', '2. Run tests', '3. Deploy'].join('\n')
    expect(parseTerminalPrompt(screen)?.kind).toBe('raw')
  })

  it('degrades non-sequential numbering or trailing prose blocks to raw excerpt', () => {
    const nonSeq = ['> 1. First', '  3. Third'].join('\n')
    expect(parseTerminalPrompt(nonSeq)?.kind).toBe('raw')

    const trailingProse = [
      '> 1. First',
      '  2. Second',
      '',
      'Some unrelated output line 1',
      'Some unrelated output line 2',
    ].join('\n')
    expect(parseTerminalPrompt(trailingProse)?.kind).toBe('raw')
  })

  it('returns undefined for empty or whitespace-only screens', () => {
    expect(parseTerminalPrompt('')).toBeUndefined()
    expect(parseTerminalPrompt('   \n\n  ')).toBeUndefined()
  })
})

describe('answerKeySteps', () => {
  it('computes relative navigation keys followed by enter', () => {
    expect(answerKeySteps(0, 0)).toEqual(['enter'])
    expect(answerKeySteps(0, 2)).toEqual(['down', 'down', 'enter'])
    expect(answerKeySteps(2, 0)).toEqual(['up', 'up', 'enter'])
    expect(answerKeySteps(1, 2)).toEqual(['down', 'enter'])
  })
})

describe('multiSelectKeySteps', () => {
  const options = [
    { number: 1, label: 'A', selected: true, checked: false },
    { number: 2, label: 'B', selected: false, checked: true },
    { number: 3, label: 'C', selected: false, checked: false },
    { number: 4, label: 'Write-in...', selected: false },
  ]

  it('toggles only changed checkboxes and confirms with enter', () => {
    // Check 1 and 3, keep 2 checked
    expect(multiSelectKeySteps(0, options, new Set([1, 2, 3]))).toEqual([
      'space',
      'down',
      'down',
      'space',
      'enter',
    ])
    // Uncheck 2, check 1
    expect(multiSelectKeySteps(0, options, new Set([1]))).toEqual(['space', 'down', 'space', 'enter'])
  })

  it('moves off a Write-in row onto a checkbox row before pressing enter', () => {
    expect(multiSelectKeySteps(3, options, new Set([2]))).toEqual(['up', 'up', 'up', 'enter'])
  })
})
