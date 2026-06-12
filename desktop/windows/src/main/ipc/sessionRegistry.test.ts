import { describe, it, expect, beforeEach } from 'vitest'
import {
  registerSession,
  stopSession,
  stopSessionsForOwner,
  sweepDeadOwners,
  hasSession,
  sessionCount,
  _clearForTesting
} from './sessionRegistry'

function makeHandle(ownerId: number) {
  const calls: string[] = []
  const handle = {
    ownerId,
    closed: false,
    close: () => {
      calls.push('close')
      handle.closed = true
    },
    calls
  }
  return handle
}

beforeEach(() => {
  _clearForTesting()
})

describe('registerSession', () => {
  it('adds a session to the registry', () => {
    const h = makeHandle(1)
    registerSession('s1', h)
    expect(hasSession('s1')).toBe(true)
    expect(sessionCount()).toBe(1)
  })

  it('closes and replaces an existing session with the same id', () => {
    const h1 = makeHandle(1)
    const h2 = makeHandle(1)
    registerSession('s1', h1)
    registerSession('s1', h2)
    expect(h1.calls).toContain('close')
    expect(hasSession('s1')).toBe(true)
    expect(sessionCount()).toBe(1)
  })
})

describe('stopSession', () => {
  it('closes the session and removes it from the registry', () => {
    const h = makeHandle(1)
    registerSession('s1', h)
    stopSession('s1')
    expect(h.calls).toContain('close')
    expect(hasSession('s1')).toBe(false)
    expect(sessionCount()).toBe(0)
  })

  it('is a no-op for unknown session ids', () => {
    expect(() => stopSession('no-such-id')).not.toThrow()
  })
})

describe('stopSessionsForOwner', () => {
  it('closes all sessions owned by a given ownerId', () => {
    const h1 = makeHandle(10)
    const h2 = makeHandle(10)
    const h3 = makeHandle(99)
    registerSession('s1', h1)
    registerSession('s2', h2)
    registerSession('s3', h3)

    stopSessionsForOwner(10)

    expect(h1.calls).toContain('close')
    expect(h2.calls).toContain('close')
    expect(h3.calls).not.toContain('close')
    expect(hasSession('s1')).toBe(false)
    expect(hasSession('s2')).toBe(false)
    expect(hasSession('s3')).toBe(true)
    expect(sessionCount()).toBe(1)
  })

  it('is a no-op when no sessions match the owner', () => {
    const h = makeHandle(5)
    registerSession('s1', h)
    stopSessionsForOwner(999)
    expect(hasSession('s1')).toBe(true)
  })
})

describe('sweepDeadOwners', () => {
  it('closes sessions whose owner is no longer alive', () => {
    const h1 = makeHandle(1)
    const h2 = makeHandle(2)
    registerSession('s1', h1)
    registerSession('s2', h2)

    // Owner 1 is alive, owner 2 is dead
    sweepDeadOwners((id) => id === 1)

    expect(h1.calls).not.toContain('close')
    expect(h2.calls).toContain('close')
    expect(hasSession('s1')).toBe(true)
    expect(hasSession('s2')).toBe(false)
  })

  it('does nothing when all owners are alive', () => {
    const h = makeHandle(7)
    registerSession('s1', h)
    sweepDeadOwners(() => true)
    expect(hasSession('s1')).toBe(true)
    expect(h.calls).not.toContain('close')
  })

  it('removes all sessions when all owners are dead', () => {
    registerSession('s1', makeHandle(1))
    registerSession('s2', makeHandle(2))
    sweepDeadOwners(() => false)
    expect(sessionCount()).toBe(0)
  })
})
