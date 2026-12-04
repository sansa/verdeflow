import { NavLink, Navigate, Route, Routes, useLocation } from 'react-router-dom'
import { useAuth } from './auth'
import { LoginPage } from './pages/LoginPage'
import { ProjectsPage } from './pages/ProjectsPage'
import { ProjectDetailPage } from './pages/ProjectDetailPage'
import { ComparePage } from './pages/ComparePage'
import { PlanDetailPage } from './pages/PlanDetailPage'
import { ManifestDetailPage } from './pages/ManifestDetailPage'
import { MembersPage } from './pages/MembersPage'
import { ProjectImagesPage } from './pages/ProjectImagesPage'
import { InvitePage } from './pages/InvitePage'
import { UsersPage } from './pages/UsersPage'
import { AccountPage } from './pages/AccountPage'
import { SettingsPage } from './pages/SettingsPage'
import { ForgotPasswordPage } from './pages/ForgotPasswordPage'
import { ResetPasswordPage } from './pages/ResetPasswordPage'
import { RunDetailPage } from './pages/RunDetailPage'
import { DevicesPage } from './pages/DevicesPage'
import { MachineDetailPage } from './pages/MachineDetailPage'

function Shell() {
  const { logout, systemAdmin } = useAuth()
  return (
    <div className="shell">
      <aside className="sidebar">
        <div className="brand-mark"><img src="/logo-sidebar.png" alt="VerdeFlow" className="brand-logo" /></div>
        <NavLink to="/projects" className={({ isActive }) => (isActive ? 'nav-item active' : 'nav-item')}>
          Projects
        </NavLink>
        <NavLink to="/devices" className={({ isActive }) => (isActive ? 'nav-item active' : 'nav-item')}>
          Devices
        </NavLink>
        {systemAdmin && (
          <>
            <NavLink to="/users" className={({ isActive }) => (isActive ? 'nav-item active' : 'nav-item')}>
              Users
            </NavLink>
            <NavLink to="/settings" className={({ isActive }) => (isActive ? 'nav-item active' : 'nav-item')}>
              Settings
            </NavLink>
          </>
        )}
      </aside>
      <div className="main">
        <div className="topbar">
          <span className="breadcrumb">Control plane</span>
          <div className="row" style={{ gap: 8 }}>
            <NavLink to="/account" className="btn sm">Account</NavLink>
            <button className="btn sm" onClick={() => logout()}>Sign out</button>
          </div>
        </div>
        <Routes>
          <Route path="/" element={<Navigate to="/projects" replace />} />
          <Route path="/projects" element={<ProjectsPage />} />
          <Route path="/devices" element={<DevicesPage />} />
          <Route path="/devices/:slug" element={<MachineDetailPage />} />
          <Route path="/users" element={<UsersPage />} />
          <Route path="/account" element={<AccountPage />} />
          <Route path="/settings" element={<SettingsPage />} />
          <Route path="/projects/:projectId" element={<ProjectDetailPage />} />
          <Route path="/projects/:projectId/members" element={<MembersPage />} />
          <Route path="/projects/:projectId/images" element={<ProjectImagesPage />} />
          <Route path="/projects/:projectId/plans/:planId" element={<PlanDetailPage />} />
          <Route path="/projects/:projectId/compare" element={<ComparePage />} />
          <Route path="/projects/:projectId/manifests/:manifestId" element={<ManifestDetailPage />} />
          <Route path="/projects/:projectId/runs/:runId" element={<RunDetailPage />} />
          <Route path="*" element={<Navigate to="/projects" replace />} />
        </Routes>
      </div>
    </div>
  )
}

export default function App() {
  const { state } = useAuth()
  const location = useLocation()
  // Invitation and password-reset links work whether or not anyone is signed in.
  if (location.pathname === '/invite') return <InvitePage />
  if (location.pathname === '/forgot-password') return <ForgotPasswordPage />
  if (location.pathname === '/reset-password') return <ResetPasswordPage />
  if (state === 'unknown') return <div className="center-note">Loading…</div>
  if (state === 'anonymous') return <LoginPage />
  return <Shell />
}
