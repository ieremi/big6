class AddSourceAlsoToGames < ActiveRecord::Migration[8.1]
  def change
    # Other printed sources that have the same game ([{ "citation", "url" }]),
    # when the game comes from one of them (SourceGameImport).
    add_column :games, :source_also, :jsonb
  end
end
