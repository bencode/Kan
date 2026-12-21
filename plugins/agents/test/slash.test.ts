import { test } from 'node:test'
import { contextOf } from '../src/chat/context.ts'
import { chosen, isCommand, routeSlash, slashItems } from '../src/chat/slash.ts'
import { expect } from './expect.ts'

const names = (kind: string, text: string) => slashItems(kind, text).map(c => c.name)

test('commands are offered while a name is typed, those starting with it first', () => {
  expect(names('codex', '/m')).toEqual(['/model', '/compact', '/rename'])
  expect(names('claude', '/compact ')).toEqual([])
  expect(names('claude', 'see /co')).toEqual([])
  expect(names('gemini', '/')).toEqual([])
  expect(slashItems('claude', '/comp').map(chosen)).toEqual(['/compact '])
})

test("a command that would set the agent's default goes alone, one missing its words not at all", () => {
  expect(routeSlash('claude', '/model opus')).toEqual({ send: '/model' })
  expect(routeSlash('pi', '/model a/b')).toEqual({ send: '/model a/b' })
  expect(routeSlash('codex', '/rename')).toEqual({ missing: 'name' })
  expect(routeSlash('claude', '/something-new now')).toEqual({ send: '/something-new now' })
  expect(['/my:skill now', '/tmp/a.txt is empty'].map(isCommand)).toEqual([true, false])
  expect(routeSlash('claude', 'what does /model do?')).toEqual({ send: 'what does /model do?' })
})

test('context in use is that of the last reply, unknown once compacted', () => {
  const reply = (tokens: number, more = {}) => ({
    type: 'assistant',
    message: { usage: { input_tokens: 2, cache_read_input_tokens: tokens, output_tokens: 8 } },
    ...more,
  })
  expect(contextOf('claude', [reply(1000), reply(5000), reply(90, { isSidechain: true })])).toEqual({ tokens: 5010 })
  expect(contextOf('claude', [reply(1000), { type: 'system', subtype: 'compact_boundary' }])).toEqual({})
  const count = { type: 'token_count', info: { last_token_usage: { total_tokens: 50 }, model_context_window: 200 } }
  expect(contextOf('codex', [{ type: 'event_msg', payload: count }])).toEqual({ tokens: 50, share: 25 })
})
