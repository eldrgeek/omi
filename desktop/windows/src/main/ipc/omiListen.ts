import { ipcMain, WebContents, webContents } from 'electron'
import WebSocket from 'ws'
import type {
  BackendSegment,
  ListenEvent,
  ListenMessage,
  ListenStartArgs
} from '../../shared/types'
import {
  registerSession,
  unregisterSession,
  stopSession,
  stopSessionsForOwner,
  sweepDeadOwners
} from './sessionRegistry'

function buildEndpoint(language: string): string {
  return (
    'wss://api.omi.me/v4/listen' +
    `?language=${encodeURIComponent(language || 'en')}` +
    '&sample_rate=16000' +
    '&codec=pcm16' +
    '&channels=1' +
    '&include_speech_profile=true' +
    '&source=desktop' +
    '&speaker_auto_assign=enabled'
  )
}

function emit(ownerId: number, msg: ListenMessage): void {
  const wc = webContents.fromId(ownerId)
  if (wc && !wc.isDestroyed()) {
    wc.send('omi-listen:message', msg)
  }
}

// WebSocket map for the feed path (fire-and-forget audio; no Electron dep needed).
const wsMap = new Map<string, WebSocket>()

function startSession(args: ListenStartArgs, owner: WebContents): void {
  // Decode (not verify) the JWT to derive the uid for the query param; the
  // backend verifies the token from the Authorization header.
  let uid = ''
  try {
    const payload = JSON.parse(
      Buffer.from(args.token.split('.')[1] ?? '', 'base64').toString('utf8')
    )
    uid = payload.user_id ?? payload.sub ?? ''
  } catch {
    // Token not decodable; uid stays empty (the backend also reads the
    // Authorization header).
  }
  // Official docs require `uid` as a query param; backend source also reads the
  // Firebase token from the Authorization header. Send both.
  const base = buildEndpoint(args.language)
  const url = uid ? `${base}&uid=${encodeURIComponent(uid)}` : base
  const ws = new WebSocket(url, {
    headers: { Authorization: `Bearer ${args.token}` }
  })
  ws.binaryType = 'arraybuffer'

  const ownerId = owner.id
  const sessionId = args.sessionId

  wsMap.set(sessionId, ws)

  const handle = {
    ownerId,
    closed: false,
    close: () => {
      wsMap.delete(sessionId)
      try { ws.close() } catch { /* ignore */ }
    }
  }
  registerSession(sessionId, handle)

  // Tear down this session when the owning renderer is destroyed (e.g. window
  // close or crash) without having sent omi-listen:stop — prevents ghost sessions
  // that continue billing transcription quota.
  owner.once('destroyed', () => {
    stopSessionsForOwner(ownerId)
  })

  ws.on('open', () => {
    emit(ownerId, { sessionId, kind: 'connected' })
  })

  ws.on('message', (data, isBinary) => {
    if (isBinary) return // v4/listen sends text only; ignore stray binary
    const text = data.toString().trim()
    if (text === 'ping' || text === '') return
    let json: unknown
    try {
      json = JSON.parse(text)
    } catch {
      return
    }
    if (Array.isArray(json)) {
      emit(ownerId, {
        sessionId,
        kind: 'segments',
        segments: json as BackendSegment[]
      })
      return
    }
    if (json && typeof json === 'object' && 'type' in (json as object)) {
      const obj = json as Record<string, unknown>
      const event: ListenEvent = { type: String(obj.type), raw: obj }
      emit(ownerId, { sessionId, kind: 'event', event })
    }
  })

  ws.on('error', (err) => {
    emit(ownerId, {
      sessionId,
      kind: 'error',
      message: err.message,
      fatal: ws.readyState !== WebSocket.OPEN
    })
  })

  ws.on('close', (code, reasonBuf) => {
    if (handle.closed) return
    handle.closed = true
    wsMap.delete(sessionId)
    unregisterSession(sessionId)
    emit(ownerId, {
      sessionId,
      kind: 'closed',
      code,
      reason: reasonBuf.toString()
    })
  })
}

function feedSession(sessionId: string, pcm: ArrayBuffer): void {
  const ws = wsMap.get(sessionId)
  if (!ws || ws.readyState !== WebSocket.OPEN) return
  ws.send(pcm)
}

export function registerOmiListenHandlers(): void {
  ipcMain.handle('omi-listen:start', (e, args: ListenStartArgs) => {
    startSession(args, e.sender)
  })
  ipcMain.handle('omi-listen:stop', (_e, sessionId: string) => {
    stopSession(sessionId)
  })
  // `on` (not `handle`) — feed is fire-and-forget to keep audio throughput cheap.
  ipcMain.on('omi-listen:feed', (_e, sessionId: string, pcm: ArrayBuffer) => {
    feedSession(sessionId, pcm)
  })

  // Periodic sweep: close sessions whose owning renderer no longer exists.
  // Catches the case where the destroyed event fires before wiring, or renderer
  // crashes in a gap between owner.once('destroyed') registration and the event.
  setInterval(() => {
    sweepDeadOwners((ownerId) => {
      const wc = webContents.fromId(ownerId)
      return wc != null && !wc.isDestroyed()
    })
  }, 30_000)
}
