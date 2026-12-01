import { createContext, useCallback, useContext, useEffect, useState, type ReactNode } from 'react'
import { api, ApiError } from './api/client'

type SessionState = 'unknown' | 'authenticated' | 'anonymous'

interface AuthValue {
  state: SessionState
  login: (email: string, password: string) => Promise<void>
  logout: () => Promise<void>
  onUnauthorized: () => void
}

const AuthContext = createContext<AuthValue | null>(null)

export function AuthProvider({ children }: { children: ReactNode }) {
  const [state, setState] = useState<SessionState>('unknown')

  // Probe the session on load: listing projects succeeds only when authenticated.
  useEffect(() => {
    api
      .projects()
      .then(() => setState('authenticated'))
      .catch((err) => setState(err instanceof ApiError && err.unauthorized ? 'anonymous' : 'anonymous'))
  }, [])

  const login = useCallback(async (email: string, password: string) => {
    await api.login(email, password)
    setState('authenticated')
  }, [])

  const logout = useCallback(async () => {
    try {
      await api.logout()
    } finally {
      setState('anonymous')
    }
  }, [])

  const onUnauthorized = useCallback(() => setState('anonymous'), [])

  return <AuthContext.Provider value={{ state, login, logout, onUnauthorized }}>{children}</AuthContext.Provider>
}

export function useAuth(): AuthValue {
  const ctx = useContext(AuthContext)
  if (!ctx) throw new Error('useAuth must be used within AuthProvider')
  return ctx
}
