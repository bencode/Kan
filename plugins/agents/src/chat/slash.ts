// The slash commands the chat offers for each agent: only those a chat needs, as the agent itself
// takes them; any other goes as typed. One that opens the agent's own menu is answered in the panel.
// Claude Code's `/model x` and `/effort x` would set it for every session: they are sent alone, to
// that menu, where what is chosen is seen. agy's `/model` is not offered: herdr's Enter answers its
// menu as it opens. From Isbell.

export type SlashCommand = {
  name: string
  hint: string
  /** What is written after it, where it takes words: `<…>` needed, `[…]` not. */
  args?: string
  /** Sent without the words after it, which would set the agent's default. */
  bare?: true
}

const send = (name: string, hint: string, args?: string): SlashCommand => ({
  name,
  hint,
  ...(args ? { args } : {}),
})
const menu = (name: string, hint: string): SlashCommand => ({ name, hint, bare: true })

const SLASH: Readonly<Record<string, readonly SlashCommand[]>> = {
  claude: [
    send('/clear', 'Start a new session with empty context'),
    send('/compact', 'Summarize the conversation to free up context', '[instructions]'),
    menu('/model', 'Switch model'),
    menu('/effort', "Set the model's effort level"),
    send('/rename', 'Rename the conversation', '[name]'),
  ],
  codex: [
    send('/new', 'Start a new chat'),
    send('/compact', 'Summarize the conversation to free up context'),
    send('/model', 'Choose the model and reasoning effort; they stay the default', '[model]'),
    send('/rename', 'Rename the thread', '<name>'),
  ],
  pi: [
    send('/new', 'Start a new session'),
    send('/compact', 'Summarize the conversation to free up context', '[instructions]'),
    send('/model', 'Select model for this session', '[provider/model]'),
    send('/thinking', 'Set thinking level', '[level]'),
    send('/name', 'Name this session', '<name>'),
  ],
  agy: [
    send('/clear', 'Start a new conversation'),
    send('/compact', 'Summarize the conversation to free up context'),
    send('/plan', 'Plan carefully before executing a task', '<task>'),
  ],
}

const commandsOf = (kind: string | undefined) => (kind ? (SLASH[kind] ?? []) : [])

/** What the menu offers while a command's name is typed: a slash, and no space yet. Those that start
 * with it come before those that only have it in them. */
export function slashItems(kind: string | undefined, text: string): SlashCommand[] {
  if (!/^\/\S*$/.test(text)) return []
  const typed = text.slice(1).toLowerCase()
  const at = (c: SlashCommand) => c.name.slice(1).indexOf(typed)
  return [...commandsOf(kind).filter(c => at(c) === 0), ...commandsOf(kind).filter(c => at(c) > 0)]
}

/** The words a chosen command leaves in the box: a space after it where more is written. */
export const chosen = (c: SlashCommand) => (c.args ? `${c.name} ` : c.name)

/** Whether it is a command, listed here or not, and not a path. */
export const isCommand = (text: string) => /^\/[\w:-]+(?:\s|$)/.test(text)

/** What is sent for what was written, or what is missing from it. */
export function routeSlash(kind: string | undefined, text: string): { send: string } | { missing: string } {
  const word = text.trim().split(/\s/, 1)[0] ?? ''
  const command = commandsOf(kind).find(c => c.name === word)
  if (command?.args?.startsWith('<') && text.trim() === command.name) return { missing: command.args.slice(1, -1) }
  return { send: command?.bare ? command.name : text }
}
