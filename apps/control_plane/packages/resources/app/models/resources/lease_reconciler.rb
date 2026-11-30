module Resources
  # Recovers leases whose expiry passed without a clean release. Because the
  # participant may still be acting, cleanup is treated as uncertain: the
  # reservation is quarantined (not released), outstanding grants are revoked,
  # and the recovery outcome is recorded on the lease and audited.
  class LeaseReconciler
    def self.run!(at: Time.current)
      recovered = []
      Resources::Lease.where(state: "active").where("expires_at < ?", at).find_each do |lease|
        Resources::Lease.transaction do
          lease.lock!
          next unless lease.state == "active" && lease.expires_at < at

          lease.grants.where(state: "active").update_all(state: "revoked")
          lease.update!(state: "expired", recovery_outcome: "quarantined", recovered_at: at)
          lease.reservation.quarantine!
          AuditEvent.record!(actor: nil, project: lease.reservation.project, action: "lease:recover",
            outcome: "allowed", resource: lease)
          recovered << lease
        end
      end
      recovered
    end
  end
end
