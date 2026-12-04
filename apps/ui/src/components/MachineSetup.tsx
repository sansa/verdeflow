import { useState } from 'react'
import { controlPlaneAddress } from './deviceAgent'

/**
 * A freshly issued device-agent token, shown once, with the steps that install
 * the always-on agent on the machine.
 */
export function MachineSetup({ secret }: { secret: string }) {
  const [copied, setCopied] = useState(false)
  async function copy() {
    try { await navigator.clipboard.writeText(secret); setCopied(true) } catch { setCopied(false) }
  }
  return (
    <div className="token-reveal">
      <div className="banner info-banner">Copy this token now: it is shown only once. The installer on the machine asks for it.</div>
      <div className="row" style={{ gap: 8 }}>
        <input className="input" readOnly value={secret} onFocus={(e) => e.currentTarget.select()} aria-label="New agent token" />
        <button className="btn sm" type="button" onClick={copy}>{copied ? 'Copied' : 'Copy'}</button>
      </div>
      <div className="key-label">Install the agent</div>
      <pre className="setup-steps">{[
        '# here, from the repository root: copy the agent to the machine',
        'apps/agent/scripts/sync_to_device.sh <user>@<machine>',
        '# on the machine (Rust 1.74+: curl https://sh.rustup.rs -sSf | sh)',
        'cd ~/verdeflow/apps/agent && cargo build --release',
        `sudo packaging/install-device-agent.sh --control-plane ${controlPlaneAddress()}`,
      ].join('\n')}</pre>
      <p className="muted tiny" style={{ margin: 0 }}>
        Once it connects, the machine reports its details and the measurement sources it finds; those become instruments automatically.
      </p>
    </div>
  )
}
