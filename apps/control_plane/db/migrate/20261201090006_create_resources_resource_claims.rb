class CreateResourcesResourceClaims < ActiveRecord::Migration[8.1]
  def change
    create_table :resources_resource_claims do |t|
      t.references :reservation, null: false, foreign_key: { to_table: :resources_reservations }
      t.string :resource_ref, null: false
      t.datetime :released_at

      t.timestamps
    end

    # At most one ACTIVE claim per resource. This is the atomic mutual-exclusion
    # guarantee: a concurrent conflicting insert fails on this index, so only one
    # reservation can hold a resource at a time. Released claims free the resource.
    add_index :resources_resource_claims, :resource_ref, unique: true,
      where: "released_at IS NULL", name: "index_active_resource_claims_on_ref"
    add_check_constraint :resources_resource_claims, "resource_ref ~ '^reg:[a-z_]+/[A-Za-z0-9_-]+$'",
      name: "resources_resource_claims_ref_format"
  end
end
