import { createContext, useCallback, useContext, useEffect, useState, type ReactNode } from 'react'
import { api } from './api/client'

type SessionState = 'unknown' | 'authenticated' | 'anonymous'

interface AuthValue {
  state: SessionState
  labAdmin: boolean
  systemAdmin: boolean
  login: (email: string, password: string) => Promise<void>
  logout: () => Promise<void>
  onUnauthorized: () => void
  refresh: () => Promise<void> // re-probe the session (e.g. after accepting an invitation)
}

const AuthContext = createContext<AuthValue | null>(null)

export function AuthProvider({ children }: { children: ReactNode }) {
  const [state, setState] = useState<SessionState>('unknown')
  const [labAdmin, setLabAdmin] = useState(false)
  const [systemAdmin, setSystemAdmin] = useState(false)

  // Probe the session on load: GET /api/session succeeds only when authenticated
  // and tells us whether this user may manage the lab registry.
  useEffect(() => {
    api
      .session()
      .then((r) => { setLabAdmin(r.user.lab_admin); setSystemAdmin(Boolean(r.user.system_admin)); setState('authenticated') })
      .catch(() => setState('anonymous'))
  }, [])

  const login = useCallback(async (email: string, password: string) => {
    await api.login(email, password)
    const r = await api.session()
    setLabAdmin(r.user.lab_admin); setSystemAdmin(Boolean(r.user.system_admin))
    setState('authenticated')
  }, [])

  const logout = useCallback(async () => {
    try {
      await api.logout()
    } finally {
      setLabAdmin(false)
      setSystemAdmin(false)
      setState('anonymous')
    }
  }, [])

  const onUnauthorized = useCallback(() => setState('anonymous'), [])

  const refresh = useCallback(async () => {
    try {
      const r = await api.session()
      setLabAdmin(r.user.lab_admin); setSystemAdmin(Boolean(r.user.system_admin))
      setState('authenticated')
    } catch {
      setState('anonymous')
    }
  }, [])

  return (
    <AuthContext.Provider value={{ state, labAdmin, systemAdmin, login, logout, onUnauthorized, refresh }}>
      {children}
    </AuthContext.Provider>
  )
}

export function useAuth(): AuthValue {
  const ctx = useContext(AuthContext)
  if (!ctx) throw new Error('useAuth must be used within AuthProvider')
  return ctx
}
