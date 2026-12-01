# VerdeFlow UI

React + TypeScript + Vite client for the control plane. It is a thin, honest
client over the API (`apps/control_plane/doc/openapi.yaml`): projects → plans →
manifests → runs → attempts → results/evidence. It deliberately foregrounds
**measurement honesty** — a result shows its `valid`/`partial`/`failed` outcome,
its `measurement_class` (a `simulated` or `software_estimated` reading is clearly
marked "not a commissioned physical measurement"), coverage, and links to the
sealed raw evidence.

The visual design follows [`doc/design/UI_DESIGN_SPEC.md`](../../doc/design/UI_DESIGN_SPEC.md)
(Linear/Vercel minimal, brand green `#1a6b3c`, light + dark), but the screens are
built for the redesign's actual API, not the prototype's pages.

## Auth

Browser session + CSRF, exactly what the control plane provides: `GET /api/csrf`
for a token, `POST /api/session` with `X-CSRF-Token`, an encrypted httpOnly
session cookie, and `credentials: 'include'` on every request. No token is stored
in JavaScript.

## Develop

```sh
npm install
npm run dev        # http://localhost:5173, proxies /api -> http://127.0.0.1:3000
```

Run the control plane (`apps/control_plane`, `bin/rails server -p 3000`) alongside.
Point the proxy elsewhere with `VITE_API_TARGET`.

```sh
npm run build      # tsc -b && vite build
npm test           # vitest (component + API client)
npm run lint       # oxlint
```

## Layout

- `src/api/` — typed client (`client.ts`) and API types (`types.ts`)
- `src/auth.tsx` — session probe + login/logout context
- `src/pages/` — Login, Projects (create a project), ProjectDetail (plans → manifests), Members (project maintainers: add, change role, remove; invite people without an account and revoke pending invitations), Invite (`/invite#<secret>`: accept an invitation and create the account, shown whether or not anyone is signed in), Users (system admins: approve lab operators, grant admin, disable/enable accounts), Account (password, sessions, personal access tokens), ForgotPassword / ResetPassword (`/forgot-password`, `/reset-password#<token>`, signed out), Settings (system admins: outgoing email settings and a test email), ManifestDetail (summary stat cards + the manifest's runs), RunDetail (attempts, results, evidence)
- `src/roles.ts` — project role labels/descriptions and membership error messages
- `src/format.ts` — shared energy / coverage display formatting; `src/stats.ts` — manifest run statistics (energy stats over `valid` runs only)
- `src/components/StatusPill.tsx` — the outcome/state badge
- `src/styles.css` — the design system tokens and components
