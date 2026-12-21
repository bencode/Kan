import { describe, it } from 'node:test'
import { expect } from './expect.ts'
import { claudeEntries } from '../src/chat/claude.ts'
import { turnsOf } from '../src/chat/turns.ts'
import {
  type ClaudeAsk,
  type ClaudeGoal,
  claudeNextKeys,
  claudePrompt,
  claudeScreen,
  driveClaude,
  openAsk,
} from '../src/ask/claude-ask.ts'

const ask: ClaudeAsk = {
  id: 'toolu_1',
  questions: [
    {
      question: 'Which color?',
      header: 'Color',
      multiSelect: false,
      options: [
        { label: 'Red', description: 'A warm, bold color.' },
        { label: 'Green', description: 'A cool, natural color.' },
        { label: 'Blue', description: 'A calm, cool color.' },
      ],
    },
    {
      question: 'Which fruits do you like?',
      header: 'Fruits',
      multiSelect: true,
      options: [
        { label: 'Apple', description: 'A crisp, everyday fruit.' },
        { label: 'Banana', description: 'A soft, sweet fruit.' },
        { label: 'Cherry', description: 'A small, tart-sweet fruit.' },
      ],
    },
  ],
}

// Screens as Claude Code 2.1.340 draws them (fullscreen, 120 columns), below the turn that asked.
const RULE = '─'.repeat(117)
const screen = (...dialog: string[]) =>
  ['❯ Ask me two things.', '  Thought for 4s', '', RULE, ...dialog].join('\n')

const fruits = (rows: string[], footer: string) =>
  screen('  Ask  Color ✔   Fruits   Submit', '', '  Which fruits do you like?', ...rows, '', `  ${footer}`)

describe('openAsk', () => {
  const call = {
    type: 'assistant',
    uuid: 'a1',
    parentUuid: 'u1',
    timestamp: '2026-12-09T11:12:45.426Z',
    message: {
      role: 'assistant',
      content: [
        { type: 'tool_use', id: 'toolu_1', name: 'AskUserQuestion', input: { questions: ask.questions } },
      ],
    },
  }
  const asked = {
    type: 'user',
    uuid: 'u1',
    parentUuid: null,
    timestamp: '2026-12-09T11:12:40.000Z',
    message: { role: 'user', content: 'Ask me two things.' },
  }
  const declined = {
    type: 'user',
    uuid: 'r1',
    parentUuid: 'a1',
    timestamp: '2026-12-09T11:13:21.313Z',
    message: {
      role: 'user',
      content: [
        {
          type: 'tool_result',
          tool_use_id: 'toolu_1',
          is_error: true,
          content: "The user doesn't want to proceed with this tool use.",
        },
      ],
    },
  }
  const turns = (lines: unknown[]) => turnsOf(claudeEntries(lines))

  it('is the AskUserQuestion call waiting on its result, with what it asks', () => {
    expect(openAsk(turns([asked, call]))).toEqual(ask)
  })

  it('is over once the call has a result, answered or declined', () => {
    expect(openAsk(turns([asked, call, declined]))).toBeUndefined()
  })
})

describe('claudePrompt', () => {
  it('reads a multiple choice from the call, the checks and cursor from the screen', () => {
    const prompt = claudePrompt(
      fruits(
        [
          '  ❯ 1. [ ] Apple',
          '           A crisp, everyday fruit.',
          '    2. [ ] Banana',
          '           A soft, sweet fruit.',
          '    3. [✔] Cherry',
          '           A small, tart-sweet fruit.',
          '    4. [ ] Type something else',
          '       Next',
        ],
        '↑/↓ to navigate · ←/→ to switch · Space to toggle · Esc to cancel',
      ),
      ask,
    )
    expect(prompt).toMatchObject({
      kind: 'multiselect',
      heading: 'Fruits',
      body: 'Which fruits do you like?',
      canCancel: true,
      options: [
        {
          number: 1,
          label: 'Apple',
          description: 'A crisp, everyday fruit.',
          selected: true,
          checked: false,
        },
        { number: 2, label: 'Banana', selected: false, checked: false },
        { number: 3, label: 'Cherry', selected: false, checked: true },
        { number: 4, label: 'Type something else', selected: false, writeIn: true },
      ],
    })
  })

  it('still reads it with the cursor on the unnumbered Next row', () => {
    const text = fruits(
      [
        '    1. [✔] Apple',
        '           A crisp, everyday fruit.',
        '    2. [ ] Banana',
        '           A soft, sweet fruit.',
        '    3. [✔] Cherry',
        '           A small, tart-sweet fruit.',
        '    4. [ ] Type something else',
        '  ❯    Next',
      ],
      '↑/↓ to navigate · Enter to confirm · Esc to cancel',
    )
    const prompt = claudePrompt(text, ask)
    expect(claudeScreen(text, 4).cursor).toBe('next')
    expect(prompt?.kind).toBe('multiselect')
    if (prompt?.kind !== 'multiselect') return
    expect(prompt.options.filter(o => o.checked).map(o => o.number)).toEqual([1, 3])
    expect(prompt.options.some(o => o.selected)).toBe(false)
  })

  it('takes a message "Next" in the conversation for no Next row', () => {
    const text = fruits(['  ❯ 1. [ ] Apple', '    2. [ ] Banana', '       Next'], 'Space to toggle')
    expect(claudeScreen(text.replace('❯ Ask me two things.', '❯ Next'), 3).cursor).toBe(1)
  })

  it('reads a single choice gone back to, its answer under the cursor', () => {
    const prompt = claudePrompt(
      screen(
        '  Ask  Color ✔   Fruits ✔   Submit',
        '',
        '  Which color?',
        '    1. Red',
        '       A warm, bold color.',
        '  ❯ 2. Green ✔',
        '       A cool, natural color.',
        '    3. Blue',
        '       A calm, cool color.',
        '    4. Type something else',
        '',
        '  ↑/↓ to navigate · ←/→ to switch · Enter to select · Esc to cancel',
      ),
      ask,
    )
    expect(prompt).toMatchObject({
      kind: 'menu',
      heading: 'Color',
      selectedIndex: 1,
      options: [
        { number: 1, label: 'Red' },
        { number: 2, label: 'Green', selected: true },
        { number: 3, label: 'Blue' },
        { number: 4, label: 'Type something else', writeIn: true },
      ],
    })
  })

  it('reads the page that submits the answers', () => {
    const prompt = claudePrompt(
      screen(
        '  Ask  Color ✔   Fruits ✔   Submit',
        '',
        '  Color:   Green',
        '  Fruits:  Apple, Cherry',
        '',
        '  ❯ 1. Submit answers',
        '    2. Cancel',
        '',
        '  ↑/↓ to navigate · ←/→ to switch · Enter to select · Esc to cancel',
      ),
      ask,
    )
    expect(prompt).toMatchObject({
      kind: 'menu',
      body: 'Color:   Green\nFruits:  Apple, Cherry',
      options: [
        { number: 1, label: 'Submit answers', selected: true },
        { number: 2, label: 'Cancel', selected: false },
      ],
    })
  })

  it('reads a long question wrapped behind bars', () => {
    const long: ClaudeAsk = {
      id: 'toolu_2',
      questions: [
        {
          question:
            '这次改动要不要顺便把看板卡片和通知也改成以会话记录为准，这样 Claude 多选的时候看板上也会显示在问你，但是会多一些改动范围和测试工作量，你觉得呢？',
          header: '方案',
          multiSelect: false,
          options: ['要', '不要', '以后再说'].map(label => ({ label, description: '' })),
        },
      ],
    }
    const prompt = claudePrompt(
      screen(
        '  Ask · 方案',
        '',
        '  │ 这次改动要不要顺便把看板卡片和通知也改成以会话记录为准，这样 Claude',
        '  │ 多选的时候看板上也会显示在问你，但是会多一些改动范围和测试工作量，你觉得呢？',
        '  ❯ 1. 要',
        '    2. 不要',
        '    3. 以后再说',
        '    4. Type something else',
        '',
        '  ↑/↓ to navigate · Enter to select · Esc to cancel',
      ),
      long,
    )
    expect(prompt).toMatchObject({ kind: 'menu', heading: '方案', selectedIndex: 0 })
  })

  it('takes the longest question the lines above the options end with', () => {
    const two: ClaudeAsk = {
      id: 'toolu_3',
      questions: ['you like?', 'Which of these fruits do you like?'].map(question => ({
        question,
        header: 'Fruits',
        multiSelect: true,
        options: [{ label: 'Apple', description: '' }],
      })),
    }
    const prompt = claudePrompt(
      fruits(
        ['  │ Which of these fruits do', '  │ you like?', '  ❯ 1. [ ] Apple', '       Next'],
        'Space to toggle',
      ).replace('  Which fruits do you like?\n', ''),
      two,
    )
    expect(prompt?.fingerprint).toBe('claude\0toolu_3\0q1\0\0')
  })

  it('shows what is there when the screen holds none of its questions', () => {
    const prompt = claudePrompt(screen('❯ ', RULE, '  ⏵⏵ auto mode on (shift+tab to cycle)'), ask)
    expect(prompt?.kind).toBe('raw')
  })
})

type Stand = { cursor: number | 'next'; checked: Set<number>; typed: string }

/** The fruits question as Claude Code draws it, its write-in row 4. */
const drawn = ({ cursor, checked, typed }: Stand) =>
  fruits(
    [
      ...['Apple', 'Banana', 'Cherry'].map(
        (label, i) =>
          `  ${cursor === i + 1 ? '❯' : ' '} ${i + 1}. [${checked.has(i + 1) ? '✔' : ' '}] ${label}`,
      ),
      `  ${cursor === 4 ? '❯' : ' '} 4. [${typed ? '✔' : ' '}] ${typed || 'Type something else'}`,
      `  ${cursor === 'next' ? '❯' : ' '}    Next`,
    ],
    'Space to toggle',
  )

describe('claudeScreen', () => {
  it('reads the cursor, the checks and the words typed in the write-in row', () => {
    const s = claudeScreen(drawn({ cursor: 4, checked: new Set([2]), typed: 'hi 你好' }), 4)
    expect(s).toEqual({ cursor: 4, checked: new Set([2, 4]), typed: 'hi 你好' })
    expect(claudeScreen(drawn({ cursor: 'next', checked: new Set(), typed: '' }), 4)).toEqual({
      cursor: 'next',
      checked: new Set(),
    })
  })

  it('reads long words wrapped below the row', () => {
    const screen = fruits(
      [
        '    1. [✔] Apple',
        '  ❯ 4. [✔] This is a fairly long answer that does',
        '           not fit 在一行里',
        '       Next',
      ],
      'Space to toggle',
    )
    expect(claudeScreen(screen, 4).typed).toBe('This is a fairly long answer that does not fit 在一行里')
  })
})

describe('claudeNextKeys', () => {
  const at = (cursor: number | 'next', checked: number[] = [], typed?: string) => ({
    cursor,
    checked: new Set(checked),
    ...(typed ? { typed } : {}),
  })
  const multi = (want: number[], typed?: string): ClaudeGoal => ({
    kind: 'multi',
    options: 3,
    want: new Set(want),
    writeIn: 4,
    ...(typed ? { typed } : {}),
  })

  it('leaves the write-in row before a digit, toggles one at a time, then goes down to Next', () => {
    expect(claudeNextKeys(at(4), multi([1]))).toEqual({ keys: ['up'], last: false })
    expect(claudeNextKeys(at(1, [2]), multi([1]))).toEqual({ keys: ['1'], last: false })
    expect(claudeNextKeys(at(1, [1, 2]), multi([1]))).toEqual({ keys: ['2'], last: false })
    expect(claudeNextKeys(at(1, [1]), multi([1]))).toEqual({ keys: ['down'], last: false })
    expect(claudeNextKeys(at('next', [1]), multi([1]))).toEqual({ keys: ['enter'], last: true })
  })

  it('types the words in the write-in row first, over other words there', () => {
    expect(claudeNextKeys(at(1), multi([], 'a b'))).toEqual({ keys: ['down'], last: false })
    expect(claudeNextKeys(at('next'), multi([], 'a b'))).toEqual({ keys: ['up'], last: false })
    expect(claudeNextKeys(at(4), multi([], 'a b'))).toEqual({ keys: ['a', 'space', 'b'], last: false })
    expect(claudeNextKeys(at(4, [4], 'a b'), multi([1], 'a b'))).toEqual({ keys: ['up'], last: false })
    expect(claudeNextKeys(at(4, [1, 4], 'a b'), multi([1], 'a b'))).toEqual({ keys: ['down'], last: false })
    const words: ClaudeGoal = { kind: 'writeIn', typed: 'a b', writeIn: 4 }
    expect(claudeNextKeys(at(4, [], 'a b'), words)).toEqual({ keys: ['enter'], last: true })
    expect(claudeNextKeys(at(4, [], 'other'), words)).toEqual({ keys: ['ctrl+u'], last: false })
    expect(claudeNextKeys(at(4, [], 'a'), words)).toEqual({ keys: ['ctrl+u'], last: false })
  })

  it('picks by digit, words left from before cleared, and goes back by left', () => {
    expect(claudeNextKeys(at(4), { kind: 'pick', n: 2, writeIn: 4 })).toEqual({ keys: ['up'], last: false })
    expect(claudeNextKeys(at(1), { kind: 'pick', n: 2, writeIn: 4 })).toEqual({ keys: ['2'], last: true })
    expect(claudeNextKeys(at(1, [], 'old'), { kind: 'pick', n: 2, writeIn: 4 })).toEqual({
      keys: ['down'],
      last: false,
    })
    expect(claudeNextKeys(at(4), { kind: 'back', writeIn: 4 })).toEqual({ keys: ['up'], last: false })
    expect(claudeNextKeys(at(1), { kind: 'back' })).toEqual({ keys: ['left'], last: true })
  })
})

describe('driveClaude', () => {
  /** A terminal answering keys as Claude Code does; `drops` keys sent are lost. */
  const terminal = (stand: Stand, drops = 0) => {
    const sent: string[][] = []
    let lost = drops
    const press = (key: string) => {
      const { cursor } = stand
      if (key === 'down') stand.cursor = cursor === 'next' || cursor === 4 ? 'next' : cursor + 1
      else if (key === 'up') stand.cursor = cursor === 'next' ? 4 : Math.max(1, cursor - 1)
      else if (cursor === 4 && key === 'ctrl+u') stand.typed = ''
      else if (cursor === 4 && key !== 'enter') stand.typed += key === 'space' ? ' ' : key
      else if (/^\d$/.test(key)) {
        const n = Number(key)
        if (stand.checked.has(n)) stand.checked.delete(n)
        else stand.checked.add(n)
      }
    }
    const io = {
      read: async () => drawn(stand),
      send: async (keys: string[]) => {
        sent.push(keys)
        if (lost > 0) lost -= 1
        else keys.forEach(press)
      },
      pause: async () => {},
      live: () => true,
    }
    return { io, sent }
  }
  const goal = (typed?: string): ClaudeGoal => ({
    kind: 'multi',
    options: 3,
    want: new Set([1, 3]),
    writeIn: 4,
    ...(typed ? { typed } : {}),
  })

  it('answers a key at a time, never typing digits into the write-in row, over its old words', async () => {
    const stand: Stand = { cursor: 4, checked: new Set([2]), typed: 'old' }
    const { io, sent } = terminal(stand)
    expect(await driveClaude(io, goal('hi'))).toBe('sent')
    expect(stand).toEqual({ cursor: 'next', checked: new Set([1, 3]), typed: 'hi' })
    expect(sent.at(-1)).toEqual(['enter'])
  })

  it('stops where a key is lost rather than sending the next', async () => {
    const stand: Stand = { cursor: 1, checked: new Set(), typed: '' }
    const { io, sent } = terminal(stand, 1)
    expect(await driveClaude(io, goal())).toBe('stuck')
    expect(sent).toEqual([['1']])
  })
})
