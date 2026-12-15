import { atom, read, update } from 'claude-code'
import type { EngineInterface, Register } from 'claude-code'

import type { HudRow } from '../types'
import { ageLabel, answerActions, backgroundItems, boxShowsQuestion, buildPrompt, describe, freshSummary, parseReply, purposeOf, questionIn, STATUS_PROMPT, SYSTEM, toRow } from './parse'

const PREFIX = 'chat:'
const USAGE = 'usage:'
const USAGE_ROWS = 500
const STATUS_TOOL = 'chat_status'
const SESSIONS = '/Library/Application Support/Claude/claude-code-sessions'
// How long a Chat Board archive request and its one-time code stay valid.
const TOKEN_LIFE = 60000

const row = atom({ plugin: 'chat-hud', key: 'row' } as const, null)
const error = atom({ plugin: 'chat-hud', key: 'error' } as const, null)
const isHidden = atom({ plugin: 'chat-hud', key: 'isHidden' } as const, false)
const isOff = atom({ plugin: 'chat-hud', key: 'isOff' } as const, false)
const isSummarizing = atom({ plugin: 'chat-hud', key: 'isSummarizing' } as const, false)

// The same four colors as the Chat Board window, as theme keys so they follow light and dark mode.
const COLORS = {
  working: 'inactive',
  question: 'merged',
  your_move: 'warning',
  ready: 'success',
} as const

let latestRun = 0
let recordPath: string | null = null
// When the record search last came up empty. The app writes the chat's session id into its record a moment after the
// chat starts, so a search at startup can miss it; it is tried again, at most once a minute, until it's found.
let recordMissedAt: number | null = null
const RECORD_RETRY_MS = 60000
let privateFolders: string[] | null = null
let usageQueue: Promise<void> = Promise.resolve()
// The chat's permission mode as the classic hooks last reported it; null until one has.
let permissionMode: string | null = null

// Modes where an "ask" goes to a person. In auto mode the classifier settles it; dontAsk and bypass never ask.
export const asksPerson = (mode: string | null): boolean =>
  mode !== 'auto' && mode !== 'dontAsk' && mode !== 'bypassPermissions'

// The folder every chat and the Chat Board window share. Files, because the store is read once per process
// and can't carry changes between chats that are already open.
const sharedDir = async ($: EngineInterface): Promise<string | null> => {
  const home = await $.env.get('HOME')
  return home ? home + '/.claude/chat-hud' : null
}

const writeShared = async ($: EngineInterface, name: string, value: unknown) => {
  const dir = await sharedDir($)
  if (dir) await $.fs.write(dir + '/' + name, JSON.stringify(value))
}

const readShared = async ($: EngineInterface, name: string): Promise<unknown> => {
  const dir = await sharedDir($)
  if (!dir) return null
  try {
    return JSON.parse(await $.fs.read(dir + '/' + name))
  } catch {
    return null
  }
}

const BROKEN: string[] = []

// Missing config: no private folders. A config that is there but unreadable, or whose list isn't all strings,
// returns BROKEN, the same rule Chat Board uses.
const readPrivateFolders = async ($: EngineInterface, home: string): Promise<string[]> => {
  const dir = await sharedDir($)
  if (!dir) return []
  let text: string
  try {
    text = await $.fs.read(dir + '/config.json')
  } catch {
    return []
  }
  try {
    const listed = (JSON.parse(text) as { privateFolders?: unknown }).privateFolders ?? []
    if (!Array.isArray(listed) || listed.some(one => typeof one !== 'string')) return BROKEN
    return (listed as string[])
      .map(one => one.trim())
      .map(one => (one === '~' || one.startsWith('~/') ? home + one.slice(1) : one).replace(/\/+$/, ''))
      .filter(one => one !== '')
  } catch {
    return BROKEN
  }
}

// Folders whose chats are never summarized or listed, from ~/.claude/chat-hud/config.json:
// {"privateFolders": ["~/journal"]}. Read once per process, so an open chat sees a change after /reload-plugins.
const isPrivate = async ($: EngineInterface): Promise<boolean> => {
  const home = (await $.env.get('HOME')) ?? ''
  if (!privateFolders) privateFolders = await readPrivateFolders($, home)
  // A config that exists but can't be read fails closed: the chat is treated as private.
  if (privateFolders === BROKEN) return true
  const cwd = await $.session.cwd()
  return privateFolders.some(folder => cwd === folder || cwd.startsWith(folder + '/'))
}

// Every summary's real token count, so its cost is measured rather than guessed.
const recordUsage = ($: EngineInterface, trigger: string, input: number, output: number) => {
  usageQueue = usageQueue.then(async () => {
    const key = USAGE + (await $.session.id())
    const rows = ((await $.store.get(key)) ?? []) as unknown[]
    await $.store.set(key, [...rows, { at: await $.clock.now(), trigger, input, output }].slice(-USAGE_ROWS))
  }).catch(() => {})
  return usageQueue
}

const saveRow = async ($: EngineInterface, change: (current: HudRow) => HudRow) => {
  if ((await read($, isOff)) || (await isPrivate($))) return
  const sessionId = await $.session.id()
  const current: HudRow = (await read($, row)) ?? { sessionId, localId: null, title: null, phase: 'idle', userAt: 0, repliedAt: 0, summary: null }
  const next = change(current)
  if (next === current) return
  await update($, row, () => next)
  await $.store.set(PREFIX + sessionId, next)
  await writeShared($, 'rows/' + sessionId + '.json', next)
}

// The app keeps one record per chat holding its title and the id its links use.
const readChatRecord = async ($: EngineInterface): Promise<{ localId: string; title: string | null } | null> => {
  try {
    if (!recordPath) {
      const now = await $.clock.now()
      if (recordMissedAt !== null && now - recordMissedAt < RECORD_RETRY_MS) return null
      const home = await $.env.get('HOME')
      if (!home) return null
      const found = await $.process.run(['grep', '-rlF', '--include=local_*.json', await $.session.id(), home + SESSIONS])
      recordPath = found.stdout.split('\n').find(line => line.trim() !== '')?.trim() ?? null
      if (!recordPath) {
        recordMissedAt = now
        return null
      }
    }
    const record = JSON.parse(await $.fs.read(recordPath)) as { sessionId?: unknown; title?: unknown }
    if (typeof record.sessionId !== 'string') return null
    return { localId: record.sessionId, title: typeof record.title === 'string' ? record.title : null }
  } catch {
    return null
  }
}

const turnOff = async ($: EngineInterface) => {
  await update($, isOff, () => true)
  await update($, row, () => null)
  const sessionId = await $.session.id()
  await $.store.delete(PREFIX + sessionId)
  // There's no file delete, so a switched-off chat leaves a marker that keeps it off the board.
  await writeShared($, 'rows/' + sessionId + '.json', { sessionId, isOff: true })
}

// The one paid feature, only when the person asks: a small model summarizes the chat.
const summarize = async ($: EngineInterface, trigger: string) => {
  if ((await read($, isOff)) || (await isPrivate($))) return
  const run = ++latestRun
  await update($, isSummarizing, () => true)
  let reply
  try {
    const previous = (await read($, row))?.summary ?? null
    const messages = await $.session.messages()
    reply = await $.model.complete({ model: 'haiku', system: SYSTEM, prompt: buildPrompt(messages, '', previous), maxTokens: 400, timeoutMs: 30000 })
  } finally {
    // Only the newest run clears the indicator, so an older one finishing can't hide a live one.
    if (run === latestRun) await update($, isSummarizing, () => false)
  }
  if (reply.isAnswered) void recordUsage($, trigger, reply.usage.input_tokens, reply.usage.output_tokens)
  if (run !== latestRun) return

  if (!reply.isAnswered) {
    await update($, error, () => `Couldn't summarize (${reply.reason})`)
    return
  }
  const summary = parseReply(reply.text, await $.clock.now())
  if (!summary) {
    await update($, error, () => "Couldn't summarize (unreadable reply)")
    return
  }
  await update($, error, () => null)
  await saveRow($, current => ({ ...current, summary }))
}

// An archive goes through only when it names a chat with a waiting Chat Board request and carries that request's
// one-time code, still fresh. Anything else, the model in any chat included, is refused.
const isChatBoardArchive = async ($: EngineInterface, localId: unknown, reason: unknown): Promise<boolean> => {
  if (typeof localId !== 'string' || typeof reason !== 'string' || !/^local_[A-Za-z0-9-]+$/.test(localId)) return false
  const request = (await readShared($, `requests/archive-${localId}.json`)) as { token?: unknown; at?: unknown } | null
  return (
    typeof request?.token === 'string' &&
    request.token.length >= 16 &&
    reason.includes(`(${request.token})`) &&
    typeof request.at === 'number' &&
    (await $.clock.now()) - request.at <= TOKEN_LIFE
  )
}

// Archives through the app's own tool. The app refuses pinned, working or on-screen chats, and says why.
const archive = async ($: EngineInterface, localId: string, name: string, token: string): Promise<string> => {
  try {
    const answer = await $.mcp.call('ccd_session_mgmt', 'archive_session', { session_id: localId, reason: `Archived from Chat Board (${token})` })
    const said = (answer.content ?? [])
      .map(block => (block && typeof block === 'object' && 'text' in block ? String((block as { text: unknown }).text) : ''))
      .join(' ')
      .trim()
    return answer.isError ? `Couldn't archive ${name}: ${said}` : said || `Archived ${name}.`
  } catch (failure) {
    return `Couldn't archive ${name}: ${String(failure).slice(0, 160)}`
  }
}

// "Detach to top level" through the app's own tool. The app only lets a chat detach a side chat it started, or
// itself ("self") when another chat's Claude started it, so only the child or its parent can carry this out.
const detach = async ($: EngineInterface, sessionId: string, name: string): Promise<string> => {
  try {
    const answer = await $.mcp.call('ccd_session_mgmt', 'detach_session', { session_id: sessionId })
    const said = (answer.content ?? [])
      .map(block => (block && typeof block === 'object' && 'text' in block ? String((block as { text: unknown }).text) : ''))
      .join(' ')
      .trim()
    return answer.isError ? `Couldn't detach ${name}: ${said}` : said || `Moved ${name} to top level.`
  } catch (failure) {
    return `Couldn't detach ${name}: ${String(failure).slice(0, 160)}`
  }
}

// Renames through the app's own tool. Unlike archive, the app doesn't refuse a mod's rename in auto mode, so
// any open chat can carry it out. A title the person typed in Claude's own menu needs their OK on a card, which a
// mod can't show, so the app refuses that one and its answer is passed on as it is.
const rename = async ($: EngineInterface, localId: string, name: string, title: string): Promise<string> => {
  try {
    const answer = await $.mcp.call('ccd_session_mgmt', 'set_session_title', { session_id: localId, title: name })
    const said = (answer.content ?? [])
      .map(block => (block && typeof block === 'object' && 'text' in block ? String((block as { text: unknown }).text) : ''))
      .join(' ')
      .trim()
    return answer.isError ? `Couldn't rename ${title}: ${said}` : said || `Renamed ${title} to ${name}.`
  } catch (failure) {
    return `Couldn't rename ${title}: ${String(failure).slice(0, 160)}`
  }
}

// Which session id this chat passes to detach a request's chat, or null when it is neither the child nor its parent.
// The board names both chats by the app's id and by their session id; the session id is always known here, while the
// app's id is only known once this chat's record has been found.
export const detachTarget = (
  mine: { localId?: string | null; sessionId: string },
  localId: string,
  request: { parentLocalId?: unknown; sessionId?: unknown; parentSessionId?: unknown },
): string | null => {
  if (request.sessionId === mine.sessionId || (mine.localId && mine.localId === localId)) return 'self'
  if (request.parentSessionId === mine.sessionId || (mine.localId && mine.localId === request.parentLocalId)) return localId
  return null
}

// The Chat Board window can't reach the app's archive tool, so it leaves a request file. The first open chat to
// claim one carries it out and writes the app's answer back for the window to show.
const handleRequests = async ($: EngineInterface) => {
  const dir = await sharedDir($)
  if (!dir) return
  let names: string[] = []
  try {
    names = (await $.fs.list(dir + '/requests')).map(entry => entry.name)
  } catch {
    return
  }
  const self = await $.session.id()
  const mine = (await read($, row))?.localId
  for (const name of names) {
    const detachMatch = /^detach-(local_[A-Za-z0-9-]+)\.json$/.exec(name)
    if (detachMatch) {
      const localId = detachMatch[1]!
      const base = dir + '/requests/detach-' + localId
      if (names.includes(`detach-${localId}.result.json`) || names.includes(`detach-${localId}.claimed`)) continue
      try {
        const request = JSON.parse(await $.fs.read(base + '.json')) as { at?: unknown; title?: unknown; parentLocalId?: unknown; sessionId?: unknown; parentSessionId?: unknown }
        if (typeof request.at !== 'number' || (await $.clock.now()) - request.at > TOKEN_LIFE) continue
        const target = detachTarget({ localId: mine, sessionId: self }, localId, request)
        if (!target) continue
        await $.fs.write(base + '.claimed', self)
        if ((await $.fs.read(base + '.claimed')) !== self) continue
        const text = await detach($, target, typeof request.title === 'string' ? request.title : 'that chat')
        await $.fs.write(base + '.result.json', JSON.stringify({ text, at: await $.clock.now() }))
      } catch {
        // Unreadable or half-written request: leave it for the next pass.
      }
      continue
    }
    const renameMatch = /^rename-(local_[A-Za-z0-9-]+)\.json$/.exec(name)
    if (renameMatch) {
      const localId = renameMatch[1]!
      const base = dir + '/requests/rename-' + localId
      if (names.includes(`rename-${localId}.result.json`) || names.includes(`rename-${localId}.claimed`)) continue
      try {
        const request = JSON.parse(await $.fs.read(base + '.json')) as { at?: unknown; title?: unknown; name?: unknown }
        if (typeof request.at !== 'number' || (await $.clock.now()) - request.at > TOKEN_LIFE) continue
        const newName = typeof request.name === 'string' ? request.name.trim() : ''
        if (!newName || newName.length > 200) continue
        await $.fs.write(base + '.claimed', self)
        if ((await $.fs.read(base + '.claimed')) !== self) continue
        const text = await rename($, localId, newName, typeof request.title === 'string' ? request.title : 'that chat')
        await $.fs.write(base + '.result.json', JSON.stringify({ text, at: await $.clock.now() }))
      } catch {
        // Unreadable or half-written request: leave it for the next pass.
      }
      continue
    }
    const match = /^archive-(local_[A-Za-z0-9-]+)\.json$/.exec(name)
    if (!match) continue
    const localId = match[1]!
    const base = dir + '/requests/archive-' + localId
    if (names.includes(`archive-${localId}.result.json`) || names.includes(`archive-${localId}.claimed`)) continue
    // A chat leaves its own archive to another chat, so it never ends its own turn mid-answer.
    if (localId === mine) continue
    try {
      const request = JSON.parse(await $.fs.read(base + '.json')) as { at?: unknown; title?: unknown; token?: unknown }
      if (typeof request.at !== 'number' || (await $.clock.now()) - request.at > TOKEN_LIFE) continue
      if (typeof request.token !== 'string' || request.token.length < 16) continue
      await $.fs.write(base + '.claimed', self)
      if ((await $.fs.read(base + '.claimed')) !== self) continue
      const text = await archive($, localId, typeof request.title === 'string' ? request.title : 'that chat', request.token)
      await $.fs.write(base + '.result.json', JSON.stringify({ text, at: await $.clock.now() }))
    } catch {
      // Unreadable or half-written request: leave it for the next pass.
    }
  }
}

// The plan's usage limits, for the strip at the bottom of Chat Board. The app's own usage tool lists every limit its
// usage card shows, the per-model ones included; where that isn't there (a phone chat), the engine's own figures stand
// in, but never over a recent reading from the app. One file for all chats: whichever chat finds it old refreshes it,
// so many open chats still make one read. It costs no tokens.
const USAGE_IDLE_MS = 4 * 60000
const USAGE_AFTER_TURN_MS = 60000
const USAGE_FALLBACK_MS = 15 * 60000
const USAGE_SAMPLE_MS = 30 * 60000
const USAGE_KEEP_MS = 8 * 24 * 60 * 60000
type UsageWindow = { label: string; percentUsed: number; resetsAt?: string }
type UsageFile = { at: number; plan: string; windows: UsageWindow[]; history: { at: number; percents: Record<string, number> }[] }

const toWindows = (list: unknown): UsageWindow[] =>
  (Array.isArray(list) ? list : []).flatMap(one =>
    one && typeof one.label === 'string' && typeof one.percentUsed === 'number'
      ? [{ label: one.label, percentUsed: one.percentUsed, ...(typeof one.resetsAt === 'string' ? { resetsAt: one.resetsAt } : {}) }]
      : [],
  )

const appUsage = async ($: EngineInterface): Promise<{ plan: string; windows: UsageWindow[] } | null> => {
  try {
    const answer = await $.mcp.call('ccd_session_mgmt', 'get_usage', {})
    if (answer.isError) return null
    for (const block of answer.content ?? []) {
      if (!block || typeof block !== 'object' || !('text' in block)) continue
      const plan = JSON.parse(String((block as { text: unknown }).text))?.plan
      const windows = plan?.status === 'ok' ? toWindows(plan.windows) : []
      if (windows.length) return { plan: typeof plan.plan === 'string' ? plan.plan : '', windows }
    }
  } catch {}
  return null
}

const ENGINE_LABELS: Record<string, string> = { five_hour: '5-hour limit', seven_day: 'Weekly · all models' }
const engineUsage = async ($: EngineInterface): Promise<UsageWindow[]> =>
  toWindows((await $.session.usage()).rateLimits.map(one => ({ ...one, label: ENGINE_LABELS[one.kind] ?? one.kind.replace(/_/g, ' ') })))

const refreshUsage = async ($: EngineInterface, maxAge: number) => {
  if (await isPrivate($)) return
  const saved = (await readShared($, 'usage.json')) as Partial<UsageFile> | null
  const now = await $.clock.now()
  const age = typeof saved?.at === 'number' ? now - saved.at : Infinity
  if (age < maxAge) return
  let found = await appUsage($)
  if (!found) {
    if (age < USAGE_FALLBACK_MS) return
    const windows = await engineUsage($)
    if (windows.length === 0) return
    found = { plan: typeof saved?.plan === 'string' ? saved.plan : '', windows }
  }
  // A reading every half hour is kept for a week, so the board can say how much was used today.
  const history = (Array.isArray(saved?.history) ? saved.history : []).filter(one => now - one.at < USAGE_KEEP_MS)
  if (now - (history[history.length - 1]?.at ?? 0) >= USAGE_SAMPLE_MS) {
    history.push({ at: now, percents: Object.fromEntries(found.windows.map(one => [one.label, one.percentUsed])) })
  }
  await writeShared($, 'usage.json', { at: now, ...found, history })
}

// A phone chat has no app record, so the board can't see its name unless the chat renamed itself in its transcript
// (Mo, 2026-12-01: "Untitled chat" for a chat the server calls "Let's talk about my LinkedIn employee..."). So a chat
// with no record asks the server about itself (get_session with no id describes the caller) and saves the answer.
// Only phone chats have the claude-code-remote server; anywhere else the call fails once and is never tried again.
const hasNoServer = new Set<string>()   // by session id
type ServerSelf = { id: string; title: string } | { error: string }
const fetchServerSelf = async ($: EngineInterface): Promise<ServerSelf | null> => {
  const sessionId = await $.session.id()
  if (hasNoServer.has(sessionId)) return null
  try {
    const answer = await $.mcp.call('claude-code-remote', 'get_session', {})
    const texts = (answer.content ?? []).map(block =>
      block && typeof block === 'object' && 'text' in block ? String((block as { text: unknown }).text) : '',
    )
    if (answer.isError) return { error: texts.join(' ').trim().slice(0, 200) || 'get_session answered with an error' }
    for (const text of texts) {
      try {
        const ccr = JSON.parse(text)?.ccr
        if (typeof ccr?.id === 'string' && ccr.id.startsWith('session_') && typeof ccr.title === 'string' && ccr.title.trim() !== '') {
          return { id: ccr.id, title: ccr.title.trim() }
        }
      } catch {}
    }
    return { error: 'get_session answer had no ccr: ' + texts.join(' ').slice(0, 160) }
  } catch (failure) {
    hasNoServer.add(sessionId)
    return { error: String(failure).slice(0, 200) }
  }
}

// The answer, or why there is none, goes on the row: a silent failure here looked exactly like old code still running.
const saveServerSelf = async ($: EngineInterface) => {
  const self = await fetchServerSelf($)
  if (!self) return
  const at = await $.clock.now()
  await saveRow($, current =>
    'error' in self ? { ...current, serverError: { text: self.error, at } } : { ...current, server: { ...self, at }, serverError: null },
  )
}

// Mark the running main-loop call (the named tool's, when given) as waiting for the person's OK.
const markAsked = ($: EngineInterface, tool?: string) =>
  saveRow($, current =>
    current.pending && (!tool || current.pending.tool === tool) ? { ...current, pending: { ...current.pending, asked: true } } : current,
  ).catch(() => {})

// The status tool. Registered at chat start, and again after every turn: a chat started from the phone (Claude's
// Remote sessions) can lose a mod's tools partway through while its hooks keep running (Mo, 2026-11-30: three
// phone chats dropped chat-hud between turns, so they stopped reporting and the board fell back to "Replied at").
// A name registered again is replaced, so this is safe to repeat.
const registerStatusTool = ($: EngineInterface) =>
  $.tool.register({
    name: STATUS_TOOL,
    description: "Report whether this chat's purpose is done, so the user knows if they can close it. Call once at the end of every main-conversation turn.",
    inputSchema: {
      type: 'object',
      properties: {
        is_done: { type: 'boolean', description: "True only if this chat's purpose is complete and it could be closed now with nothing lost." },
        left: { type: 'string', description: 'If not done, what still has to happen and who does it. If done, what was finished. One short sentence.' },
        purpose: { type: 'string', description: 'Why this chat exists, in one short sentence.' },
        next_step: {
          type: 'string',
          description: "Only when not done: the user's next step here in 2-7 words, starting with a verb and naming the thing (e.g. 'pick which page to build first'). If the next step is yours, say so ('Claude finishes the tests').",
        },
        go_ahead: {
          type: 'string',
          description: "Only when the one thing left is the user's OK for you to do one named step in this chat: that step in 1-5 words (e.g. 'merge the branch', 'send the draft'). Leave it out otherwise.",
        },
        background: {
          type: 'string',
          description: 'Only when you left work running in the background that will wake this chat when it ends (a background command, subagent or workflow): what it is, in 2-6 words. Leave it out otherwise.',
        },
      },
      required: ['is_done', 'left', 'purpose'],
    },
    isDeferred: false,
  })

export const register: Register = on => {
  on('session.start', async ($, e, next) => {
    const ran = await next(e)
    await $.command.register({ name: 'hud', description: 'Show this chat\'s status band. "/hud now" summarizes, "/hud off" or "/hud on"' })
    if (await isPrivate($)) {
      await turnOff($)
      return ran
    }

    const sessionId = await $.session.id()
    // The shared file is the newest copy (another process may have written it); the store is the fallback.
    const saved = toRow(await readShared($, 'rows/' + sessionId + '.json')) ?? toRow(await $.store.get(PREFIX + sessionId))
    if (saved) await update($, row, () => saved)
    const chat = await readChatRecord($)
    if (chat) await saveRow($, current => ({ ...current, ...chat }))
    else await saveServerSelf($).catch(() => {})
    await registerStatusTool($)
    // Archive and detach requests from the Chat Board window, checked on local disk only.
    $.clock.every(5000, () => handleRequests($))
    $.clock.every(60000, () => refreshUsage($, USAGE_IDLE_MS).catch(() => {}))

    return ran
  })

  on('turn.start', async ($, e, next) => {
    const ran = await next(e)
    if (!e.agentId) {
      const now = await $.clock.now()
      await saveRow($, current => ({ ...current, phase: 'working', pending: null, userAt: e.text.trim() === '' ? current.userAt : now }))
    }
    return ran
  })

  on('turn.complete', async ($, e, next) => {
    const ran = await next(e)
    if (!e.agentId) {
      const now = await $.clock.now()
      const chat = await readChatRecord($)
      const text = e.isAborted ? null : questionIn(e.answer)
      await saveRow($, current => ({
        ...current,
        ...(chat ?? {}),
        phase: 'idle',
        pending: null,
        repliedAt: now,
        textQuestion: e.isAborted ? current.textQuestion : text ? { text, at: now } : null,
      }))
      if (!chat) await saveServerSelf($).catch(() => {})
      // Back for the next turn if the engine dropped it (see registerStatusTool).
      if (!(await isPrivate($))) await registerStatusTool($).catch(() => {})
      await refreshUsage($, USAGE_AFTER_TURN_MS).catch(() => {})
    }
    return ran
  })

  // Every main-loop tool call is marked pending until it returns. A card asking the person (permission, rename,
  // a question) holds the call open, so a normally quick call pending a while means the chat is waiting on them.
  // It only observes: the call itself is never changed or blocked.
  on('tool.call', async ($, e, next) => {
    let at = 0
    if (!(e as { agentId?: string }).agentId) {
      try {
        at = await $.clock.now()
        await saveRow($, current => ({ ...current, pending: { tool: e.tool, at, asked: false } }))
      } catch {
        at = 0
      }
    }
    try {
      return await next(e)
    } finally {
      if (at) await saveRow($, current => (current.pending?.at === at ? { ...current, pending: null } : current)).catch(() => {})
    }
  })

  // When the permission check hands a main-loop call to a person, mark it so the board shows it at once.
  // An "ask" here is settled afterwards by the mode: in auto mode the classifier answers it, almost always
  // without the person, so it marks nothing (the dialog's own notification below does, if one shows).
  on('tool.check', async ($, e, next) => {
    const verdict = await next(e)
    if (verdict.decision === 'ask' && e.approver === 'person' && !e.agentId && e.tool_use_id && asksPerson(permissionMode)) {
      await markAsked($, e.tool)
    }
    return verdict
  })

  // The permission mode, read from the classic hooks that carry it, so tool.check can tell who settles an ask.
  on('classic.SessionStart', async ($, e, next) => {
    if (e.permission_mode) permissionMode = e.permission_mode
    return next(e)
  })
  on('classic.UserPromptSubmit', async ($, e, next) => {
    if (e.permission_mode) permissionMode = e.permission_mode
    return next(e)
  })
  // The engine's own list of work still running as the main turn ends (background shells, subagents, workflows,
  // monitors). Each one's end starts a new turn, whose Stop rewrites the list, so nothing has to clear it.
  on('classic.Stop', async ($, e, next) => {
    const tasks = (e as { background_tasks?: unknown }).background_tasks
    if (!e.agent_id && Array.isArray(tasks)) {
      const at = await $.clock.now()
      const items = backgroundItems(tasks)
      await saveRow($, current =>
        items.length === 0 && !current.background ? current : { ...current, background: items.length ? { items, at } : null },
      ).catch(() => {})
    }
    return next(e)
  })
  // A permission dialog actually put in front of the person: the one sure sign, whatever the mode.
  on('classic.Notification', async ($, e, next) => {
    if (e.permission_mode) permissionMode = e.permission_mode
    if (e.notification_type === 'permission_prompt' && !e.agent_id) await markAsked($)
    return next(e)
  })

  // The chat's instruction to report its own status. Private and switched-off chats never get it.
  on('prompt.compose', async ($, e, next) => {
    const composed = await next(e)
    if ((await read($, isOff)) || (await isPrivate($))) return composed
    return { ...composed, sections: [...composed.sections, { id: 'chat-hud:status', text: STATUS_PROMPT, scope: 'session' as const }] }
  })

  on('tool.call', { tool: 'mcp__chat-hud__chat_status' }, async ($, e) => {
    // A tool call's arguments sit on the event itself, beside `tool`.
    const input = e as unknown as { is_done?: unknown; left?: unknown; purpose?: unknown; go_ahead?: unknown; next_step?: unknown; background?: unknown }
    const text = (value: unknown) => (typeof value === 'string' ? value.replace(/\s+/g, ' ').trim().slice(0, 240) : '')
    const isDone = input.is_done === true
    // The step a go-ahead button on the board would OK. Never kept on a done chat: there is nothing left to OK.
    const goAhead = isDone ? '' : text(input.go_ahead).slice(0, 48)
    // The chat's few words for its next step, which the board joins into a folded group's summary.
    const nextStep = isDone ? '' : text(input.next_step).slice(0, 80)
    // The chat's name for work it left running: only a label for the engine's own list, never a status by itself.
    const background = text(input.background).slice(0, 60)
    const verdict = { isDone, left: text(input.left), purpose: text(input.purpose), ...(goAhead ? { goAhead } : {}), ...(nextStep ? { nextStep } : {}), ...(background ? { background } : {}), at: await $.clock.now() }
    await saveRow($, current => ({ ...current, verdict })).catch(() => {})
    return { result: 'Status recorded.' }
  })

  // The archive guard. Skipping the app's own safety check for this tool is only safe with this in place.
  on('tool.call', { tool: 'mcp__ccd_session_mgmt__archive_session' }, async ($, e, next) => {
    const call = e as unknown as { session_id?: unknown; reason?: unknown }
    if (!(await isChatBoardArchive($, call.session_id, call.reason))) return { deny: 'Archiving is only allowed from the Chat Board window.' }
    return next(e)
  }).catch(($, e, next) => (next.called ? next(e) : { deny: 'Archiving is only allowed from the Chat Board window.' }))

  // The chat's end-of-turn box: a question in it means the chat needs the person.
  on('tool.call', { tool: 'mcp__ccd_turn__wrap_up' }, async ($, e, next) => {
    const ran = await next(e)
    const input = e as unknown as { ask?: unknown; recap?: unknown; actions?: unknown }
    const clean = (value: unknown) => (typeof value === 'string' && value.trim() !== '' ? value.trim() : null)
    const ask = clean(input.ask)
    // The box's buttons, so Chat Board can draw them beside the question. Kept only when the box shows the question:
    // the app drops the question and its buttons when an action isn't available, and says so in its answer.
    const actions = ask && boxShowsQuestion(ran) ? answerActions(input.actions) : []
    const turnEnd = { ask, recap: clean(input.recap), actions, at: await $.clock.now() }
    await saveRow($, current => ({ ...current, turnEnd }))
    return ran
  })

  on('command.run', { command: 'hud' }, async ($, e) => {
    const arg = e.args.trim()
    if (arg === 'off') {
      await turnOff($)
      return { text: 'HUD off for this chat. Nothing from it is summarized or shown on the board. "/hud on" turns it back on.' }
    }
    if (arg === 'on') {
      if (await isPrivate($)) return { text: 'This is a private chat, so the HUD stays off.' }
      await update($, isOff, () => false)
      await saveRow($, current => ({ ...current }))
      return { text: 'HUD on for this chat.' }
    }
    if (await read($, isOff)) return { text: 'The HUD is off for this chat. "/hud on" turns it back on.' }
    await update($, isHidden, () => false)
    if (arg === 'now') {
      void summarize($, 'command')
      return { text: 'Summarizing this chat.' }
    }
    $.ui.invalidate('ui.render')
    return { text: 'HUD shown.' }
  })

  on('ui.render', { component: 'AbovePrompt' }, async ($, e, next) => {
    const card = await read($, row)
    const problem = await read($, error)
    if (e.props.hasSurvey || (await read($, isHidden)) || (await read($, isOff)) || (!card && !problem)) return next(e)

    const { Box, Button, Text } = $.ui.resolve(e)
    const now = await $.clock.now()
    const busy = await read($, isSummarizing)
    const live = card && e.props.isWorking && card.phase !== 'working' ? { ...card, phase: 'working' as const } : card
    const summary = live ? freshSummary(live) : null
    const shown = live ? describe(live, now) : null
    const purpose = live ? purposeOf(live) : null
    const tint = shown ? COLORS[shown.kind] : 'inactive'

    return (
      <Box flexDirection="column" borderStyle="round" borderColor={tint} paddingX={1}>
        <Box flexDirection="row" alignItems="center" justifyContent="space-between" gap={1}>
          <Box flexDirection="row" alignItems="center" gap={1} flexShrink={1}>
            {shown && <Text backgroundColor={tint} color="inverseText" weight="semibold"> {shown.label} </Text>}
            {live?.title && <Text weight="medium" wrap="truncate-end">{live.title}</Text>}
          </Box>
          <Box flexDirection="row" gap={1}>
            {busy ? (
              <Text color="suggestion" italic>Summarizing...</Text>
            ) : (
              !summary && !e.props.isWorking && <Button key="now" label="Summarize now" onPress={() => summarize($, 'button')} />
            )}
            <Button key="hide" label="Hide" role="dismiss" onPress={async () => {
              await update($, isHidden, () => true)
              $.ui.toast('HUD hidden. Type /hud to bring it back.')
            }} />
          </Box>
        </Box>
        {problem && <Text color="error" size="footnote">{problem}</Text>}
        {shown && (
          <Text size="footnote">
            <Text color={tint} weight="semibold">{shown.kind === 'ready' ? 'Done  ' : 'Now  '}</Text>
            {busy ? 'Writing a fresh summary of this chat.' : shown.line}
          </Text>
        )}
        {purpose && <Text size="footnote" color="subtle">Purpose  {purpose}</Text>}
        {summary && (
          <Box flexDirection="column" marginTop={1}>
            <Text size="footnote"><Text color="subtle">Done so far  </Text>{summary.done}</Text>
            <Text size="footnote"><Text color="subtle">Next  </Text>{summary.next}</Text>
            <Text size="caption" color="subtle">Summary from {ageLabel(now - summary.updatedAt)}</Text>
          </Box>
        )}
      </Box>
    )
  })
}
