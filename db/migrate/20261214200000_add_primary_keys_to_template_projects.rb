# Gives the two "which projects use this global template" join tables a primary key on their two ids.
# Databases that require a primary key on every table (e.g. DigitalOcean's managed MySQL) need it, and
# replication does too. Rows missing an id can't link anything and are deleted; a pair listed twice is
# kept once (the note templates' table had no unique index to stop that).
class AddPrimaryKeysToTemplateProjects < ActiveRecord::Migration[5.2]
  KEYS = {
    global_issue_templates_projects: %w[project_id global_issue_template_id],
    global_note_templates_projects: %w[global_note_template_id project_id]
  }.freeze

  def up
    # SQLite can't add a primary key to a table; it doesn't need one
    return if sqlite?

    KEYS.each do |table, columns|
      next unless table_exists?(table)
      next if connection.primary_keys(table).any?

      db = connection
      quoted = db.quote_table_name(table)
      key = columns.map { |c| db.quote_column_name(c) }.join(', ')
      removed = db.delete("DELETE FROM #{quoted} WHERE #{columns.map { |c| "#{db.quote_column_name(c)} IS NULL" }.join(' OR ')}")
      say "#{table}: removed #{removed} rows without #{columns.join(' or ')}" if removed.positive?

      pairs = db.select_rows("SELECT #{key} FROM #{quoted} GROUP BY #{key} HAVING COUNT(*) > 1")
      say "#{table}: #{pairs.size} pairs listed more than once, kept once" if pairs.any?
      pairs.each do |a, b|
        match = "#{db.quote_column_name(columns[0])} = #{db.quote(a)} AND #{db.quote_column_name(columns[1])} = #{db.quote(b)}"
        # Both or neither: a failed insert must not leave the pair removed
        transaction do
          db.delete("DELETE FROM #{quoted} WHERE #{match}")
          db.insert("INSERT INTO #{quoted} (#{key}) VALUES (#{db.quote(a)}, #{db.quote(b)})")
        end
      end

      execute "ALTER TABLE #{quoted} ADD PRIMARY KEY (#{key})"
    end
  end

  # The keys go; deleted rows don't come back
  def down
    return if sqlite?

    KEYS.each_key do |table|
      next unless table_exists?(table) && connection.primary_keys(table).any?

      if connection.adapter_name.to_s.downcase.match?(/mysql|trilogy/)
        execute "ALTER TABLE #{connection.quote_table_name(table)} DROP PRIMARY KEY"
      else
        execute "ALTER TABLE #{connection.quote_table_name(table)} DROP CONSTRAINT #{connection.quote_column_name("#{table}_pkey")}"
      end
    end
  end

  private

  def sqlite?
    connection.adapter_name.to_s.downcase.include?('sqlite')
  end
end
