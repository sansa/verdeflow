import { Link, useNavigate } from 'react-router-dom'

export interface Crumb {
  label: string
  to?: string
}

// A back arrow (up one level to the parent crumb, else browser history) plus a
// breadcrumb trail whose every ancestor level links to that page.
export function Breadcrumb({ trail }: { trail: Crumb[] }) {
  const navigate = useNavigate()
  const parent = trail.length >= 2 ? trail[trail.length - 2] : undefined

  const goBack = () => {
    if (parent?.to) navigate(parent.to)
    else navigate(-1)
  }

  return (
    <div className="breadcrumb-bar">
      <button className="back-btn" onClick={goBack} aria-label="Go back" title="Back">
        ←
      </button>
      <nav className="crumbs" aria-label="Breadcrumb">
        {trail.map((crumb, i) => {
          const isLast = i === trail.length - 1
          return (
            <span className="crumb" key={`${crumb.label}-${i}`}>
              {crumb.to && !isLast ? (
                <Link to={crumb.to}>{crumb.label}</Link>
              ) : (
                <span className="current" aria-current={isLast ? 'page' : undefined}>{crumb.label}</span>
              )}
              {!isLast && <span className="sep" aria-hidden="true">/</span>}
            </span>
          )
        })}
      </nav>
    </div>
  )
}
