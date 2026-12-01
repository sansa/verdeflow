class BackfillPlanCreatorsFromAudit < ActiveRecord::Migration[8.1]
  # Plans created before created_by_id existed: recover the creator from the
  # audited plan:create event, so researchers keep write access to plans they
  # made. Plans with no such event stay without a creator (maintainer-only).
  def up
    execute <<~SQL
      UPDATE experiments_plans AS plans
      SET created_by_id = audit.actor_id
      FROM audit_events AS audit
      WHERE plans.created_by_id IS NULL
        AND audit.action = 'plan:create'
        AND audit.resource_type = 'Experiments::Plan'
        AND audit.resource_id = plans.id::text
        AND audit.actor_id IS NOT NULL
        AND EXISTS (SELECT 1 FROM users WHERE users.id = audit.actor_id)
    SQL
  end

  def down
    # Data-only backfill; nothing to undo.
  end
end
