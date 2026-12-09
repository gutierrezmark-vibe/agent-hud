import type { EngineInterface, Register, Timer, SessionContextUsage, SessionCost, SessionPromptCache, SessionRateLimit } from 'claude-code'

// AgentHUD listens on loopback only; the header is what it requires of writers.
const URL = 'http://127.0.0.1:47823/usage'
let lastSent = ''
let lastSentAt = 0
let ticker: Timer | undefined
let lastCache: SessionPromptCache | undefined

async function send(
  $: EngineInterface,
  context: SessionContextUsage,
  rateLimits: readonly SessionRateLimit[],
  cost?: SessionCost,
  promptCache?: SessionPromptCache,
) {
  const [sessionId, model, cwd] = await Promise.all([$.session.id(), $.session.model(), $.session.cwd()])
  // The breakdown (system prompt, tools, messages…) is cheap: it is the engine's own count.
  let breakdown = context.breakdown
  if (!breakdown) breakdown = (await $.session.usage({ breakdown: 'summary' })).context.breakdown
  const body = JSON.stringify({
    session_id: sessionId, cwd, model,
    context: {
      tokens: context.tokens ?? breakdown?.totalTokens ?? 0,
      window: context.window,
      percent: context.percent ?? breakdown?.percentage ?? 0,
      autocompactAt: breakdown?.maxTokens,
      categories: (breakdown?.categories ?? []).map(c => ({ name: c.name, tokens: (c as { tokens?: number }).tokens ?? 0 })),
    },
    limits: rateLimits.map(l => ({ kind: l.kind, percentUsed: l.percentUsed, resetsAt: l.resetsAt })),
    costUsd: cost?.usd,
    cache: promptCache ? { warm: promptCache.isWarm, expiresAt: promptCache.expiresAt } : undefined,
  })
  const at = await $.clock.now()
  // Unchanged readings are re-sent every 30 s so a restarted AgentHUD fills back in.
  if (body === lastSent && at - lastSentAt < 25_000) return
  lastSent = body
  lastSentAt = at
  try {
    await $.http.fetch(URL, { method: 'POST', headers: { 'Content-Type': 'application/json', 'X-AgentHUD': '1' }, body, timeoutMs: 1500 } as never)
  } catch {
    // AgentHUD not running: nothing to do.
  }
}

export const register: Register = on => {
  on('session.start', async ($, e, next) => {
    const started = await next(e)
    const u = await $.session.usage({ breakdown: 'summary' })
    void send($, u.context, u.rateLimits, u.cost)
    ticker?.cancel()
    ticker = $.clock.every(30_000, async () => {
      const now = await $.session.usage({ breakdown: 'summary' })
      await send($, now.context, now.rateLimits, now.cost, lastCache)
    })
    return started
  })

  on('session.measure', async ($, e, next) => {
    if (e.promptCache) lastCache = e.promptCache
    void send($, e.context, e.rateLimits, e.cost, e.promptCache)
    return next(e)
  })
}
