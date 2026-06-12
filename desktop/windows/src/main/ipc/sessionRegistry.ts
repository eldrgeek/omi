/**
 * Pure session registry — no Electron/WebSocket dependencies so it can be unit-tested.
 *
 * A "handle" is a thin wrapper around a closeable resource (e.g. a WebSocket session).
 * The registry tracks ownership so sessions can be swept when the owning WebContents
 * is destroyed or otherwise unavailable.
 */

export type SessionHandle = {
  /** webContents.id of the renderer that started this session */
  ownerId: number
  /** Set to true once the session has been closed (prevents double-close) */
  closed: boolean
  /** Called to tear down the underlying resource */
  close: () => void
}

const registry = new Map<string, SessionHandle>()

/**
 * Register a new session. If a session with the same id already exists it is
 * closed first (guards against renderer calling start twice without stop).
 */
export function registerSession(id: string, handle: SessionHandle): void {
  const existing = registry.get(id)
  if (existing) {
    existing.closed = true
    try { existing.close() } catch { /* ignore */ }
    registry.delete(id)
  }
  registry.set(id, handle)
}

/** Remove the session record without closing the underlying resource. */
export function unregisterSession(id: string): void {
  registry.delete(id)
}

/** Close and remove a session by id. No-op if the id is unknown. */
export function stopSession(id: string): void {
  const s = registry.get(id)
  if (!s) return
  s.closed = true
  registry.delete(id)
  try { s.close() } catch { /* ignore */ }
}

/**
 * Close all sessions whose ownerId matches the given value.
 * Called when a renderer WebContents is destroyed.
 */
export function stopSessionsForOwner(ownerId: number): void {
  for (const [id, s] of registry) {
    if (s.ownerId === ownerId) {
      s.closed = true
      registry.delete(id)
      try { s.close() } catch { /* ignore */ }
    }
  }
}

/**
 * Close all sessions whose owner is no longer alive according to `isAlive`.
 * Called periodically to sweep ghost sessions whose renderer crashed without
 * sending `omi-listen:stop`.
 */
export function sweepDeadOwners(isAlive: (ownerId: number) => boolean): void {
  for (const [id, s] of registry) {
    if (!isAlive(s.ownerId)) {
      s.closed = true
      registry.delete(id)
      try { s.close() } catch { /* ignore */ }
    }
  }
}

export function hasSession(id: string): boolean {
  return registry.has(id)
}

export function sessionCount(): number {
  return registry.size
}

/** For testing only — reset registry state between test cases. */
export function _clearForTesting(): void {
  registry.clear()
}
