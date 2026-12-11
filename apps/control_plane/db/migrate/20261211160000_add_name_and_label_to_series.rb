class AddNameAndLabelToSeries < ActiveRecord::Migration[8.1]
  # A series gets a human-friendly name ("Series 3" unless given) and an
  # optional short label (e.g. "desktop", "headless") to group and filter runs (#26).
  def up
    add_column :experiments_series, :name, :string
    add_column :experiments_series, :label, :string
    add_check_constraint :experiments_series, "char_length(name) <= 80", name: "series_name_length"
    add_check_constraint :experiments_series, "label ~ '^[a-z0-9][a-z0-9._-]{0,39}$'", name: "series_label_format"
    add_index :experiments_series, :label
    execute <<~SQL
      UPDATE experiments_series s SET name = 'Series ' || n.ordinal
      FROM (SELECT id, row_number() OVER (PARTITION BY manifest_id ORDER BY id) AS ordinal FROM experiments_series) n
      WHERE n.id = s.id
    SQL
    change_column_null :experiments_series, :name, false
  end

  def down
    remove_index :experiments_series, :label
    remove_check_constraint :experiments_series, name: "series_label_format"
    remove_check_constraint :experiments_series, name: "series_name_length"
    remove_column :experiments_series, :label
    remove_column :experiments_series, :name
  end
end
