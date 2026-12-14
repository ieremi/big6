# Adds a game from a transcription of a printed source (db/sources, e.g. the
# club history 『立教大学野球部史』) to the site: a game Scorebook doesn't have.
# The game gets its result and round from the transcription, its line score,
# ground and hits in the shape of Scorebook's own game data
# (Game#source_scoreboard, which GameScoreboard shows), and the citation, so the
# game page and the API say where it comes from.
#
# Only the game itself is added: no players or batting lines, since the
# players of those years aren't in Scorebook's 名鑑 and many transcribed box
# scores give only names. Running it again updates the same game.
#
# A club's history has only that club's games, so a season imported this way
# is partial (Season#only_one_club?): its standings are the printed table
# (Season#printed_standings), not worked out from the games.
#
# A book of every club's games (『六大学野球全集』, whose files say
# season.complete) fills in the season's other games. A game already taken
# from another book (立教's, from its history) keeps that book's figures and
# citation, and gets this one in source_also, so the game page names both. A
# game whose sides aren't known (its page missing from the scan) is still
# added, so the season is whole, without a line score.
class SourceGameImport
  # The book each directory of db/sources transcribes, as it is cited.
  CITATIONS = {
    "rikkyo_yakyubushi_1981" => "立教大学野球部 編『立教大学野球部史』（1981年）",
    "rokudaigaku_yakyu_zenshu_1931" => "庄野義信 編『六大学野球全集』中巻（改造社、1931年）"
  }.freeze

  # path: a transcription file, e.g. db/sources/rikkyo_yakyubushi_1981/1924_autumn.yml.
  # played_on: the date of the game to add from it.
  def self.call(path, played_on:)
    new(path).call(played_on: played_on)
  end

  # Every game of the file that has a line score, and the season's standings
  # (勝敗表) as printed (Season#source_standings). A game with no line score is
  # skipped: which side batted first isn't known. A game outside the league's
  # table (playoff, such as 1928 autumn's 3位決定戦) is added too, not counted
  # in stats and named by its playoff (Game#playoff). Returns the games added
  # and the dates skipped.
  def self.season(path)
    new(path).season
  end

  # A line_score's runs inning by inning: one character an inning ("x" for a
  # bottom half not played), or an inning of ten or more in parentheses, as
  # "000 (11)00 100" (1930 spring's 帝大).
  def self.innings(line)
    line.delete(" ").scan(/\(\d+\)|[0-9x]/i).map { |runs| runs.delete("()") }
  end

  def initialize(path)
    @path = Pathname(path)
    @data = YAML.safe_load_file(@path, permitted_classes: [ Date ])
  end

  def season
    added, skipped = @data["games"].partition { |entry| sides_known?(entry) || complete? }
    games = added.map { |entry| import(entry) }
    find_season.update!(source_standings: standings) if @data["standings"]
    [ games, skipped.map { |entry| entry["date"] } ]
  end

  # The game on played_on. A day with two games in the file (a misprinted date,
  # as 1928 autumn's 帝大1回戦) is refused: import the whole file instead.
  def call(played_on:)
    entries = @data["games"].select { |game| game["date"] == played_on }
    raise ArgumentError, "#{@path}: no game on #{played_on}" if entries.empty?
    raise ArgumentError, "#{@path}: #{entries.size} games on #{played_on}; import the whole file" if entries.size > 1

    import(entries.first)
  end

  private

  def import(entry)
    played_on = entry["date"]
    raise ArgumentError, "#{@path}: the game on #{played_on} has no line score, so its home and away sides aren't known" unless sides_known?(entry) || complete?

    season = find_season
    # Sides unknown: in the order the file gives the score.
    top, bottom = (sides_known?(entry) ? entry.values_at("top", "bottom") : entry["score"].keys).map { |slug| University.find_by!(slug: slug) }

    pair = [ top.id, bottom.id ]
    # same_as: the date another book (the club history) gives the same game, where the two disagree.
    game = Game.find_by(season: season, played_on: entry["same_as"] || played_on, team0_id: pair, team1_id: pair)
    return also_in_this_book(game, entry) if game && !game.source_citation.to_s.start_with?(book)

    game ||= Game.new(season: season, played_on: played_on)
    game.update!(
      team0: top,
      team1: bottom,
      game_number: entry["round"] || next_round(game, top, bottom),
      playoff: entry["playoff"],
      counted_in_stats: !entry["playoff"],
      team0_score: entry.dig("score", top.slug),
      team1_score: entry.dig("score", bottom.slug),
      game_status: "試合終了",
      source_citation: citation(entry),
      source_url: @data.dig("source", "ndl_url"),
      source_scoreboard: scoreboard(entry),
      source_notes: notes(entry).presence,
      source_remark: entry["note"]
    )
    game
  end

  # A game the site has from another source: this book only adds its citation
  # (Game#source_also), with what the two have the same (agrees: 日付 unless the
  # file says the other book has the game on another day, same_as, then スコア,
  # 球場 and 回ごとの得点 where this book gives them), and its notes of discrepancies, which the game page
  # shows. A Scorebook game is left alone.
  def also_in_this_book(game, entry)
    return game if game.source_citation.blank?

    also = Array(game.source_also).reject { |source| source["citation"].start_with?(book) }
    game.update!(
      source_also: also + [ { "citation" => citation(entry), "url" => @data.dig("source", "ndl_url"), "agrees" => agreements(game, entry) } ],
      source_notes: (Array(game.source_notes) + notes(entry)).uniq.presence
    )
    game
  end

  # What this book's entry has the same as the game: 日付, スコア, 球場 and
  # 回ごとの得点 (both sides, inning by inning), each only where both have it.
  def agreements(game, entry)
    board = game.source_scoreboard || {}
    score = entry["score"] || {}
    agrees = []
    agrees << "日付" if game.played_on == entry["date"]
    agrees << "スコア" if score[game.team0.slug] == game.team0_score && score[game.team1.slug] == game.team1_score
    agrees << "球場" if entry["venue"].present? && entry["venue"] == board["stadium"]
    agrees << "回ごとの得点" if entry["line_score"] && same_innings?(game, entry, board)
    agrees
  end

  def same_innings?(game, entry, board)
    { "Top" => game.team0.slug, "Bottom" => game.team1.slug }.all? do |half, slug|
      innings = self.class.innings(entry.dig("line_score", slug).to_s).map { |runs| runs == "x" ? "X" : runs }
      printed = (1..).lazy.map { |inning| board["runs#{inning}#{half}"] }.take_while(&:itself).to_a
      innings.any? && innings == printed
    end
  end

  def sides_known?(entry)
    entry["top"] && entry["bottom"]
  end

  # Whether the file has every game of its season (season.complete), not
  # only one club's.
  def complete?
    @data.dig("season", "complete") == true
  end

  def book
    CITATIONS.fetch(@path.dirname.basename.to_s)
  end

  # The notes of the file's discrepancies about this game (where: games[i] or
  # games[i].<something>), in the file's order.
  def notes(entry)
    index = @data["games"].index { |game| game.equal?(entry) }
    Array(@data["discrepancies"]).select { |d| d["where"].to_s.match?(/\Agames\[#{index}\](\.|\z)/) }.map { |d| d["note"] }
  end

  # A playoff's number: the pair's next in the season after its games (the
  # URL of a game page names its round), as Scorebook numbers its 優勝決定戦
  # after the pair's three games (2024 autumn's 明大-早大 is a 4回戦).
  def next_round(game, top, bottom)
    others = Game.where(season: game.season, team0_id: [ top.id, bottom.id ], team1_id: [ top.id, bottom.id ]).where.not(id: game.id)
    others.maximum(:game_number).to_i + 1
  end

  def find_season
    Season.find_by!(year: @data.dig("season", "year"), term: @data.dig("season", "term"))
  end

  # The printed 勝敗表, in its own order: for each university the games, wins,
  # losses, draws, 勝ち点 (in the tables that have it) and 勝率 as printed, and
  # its cell against each opponent ("2", "1△", "×" for no games, "：" or "×"
  # for itself), with the citation.
  def standings
    table = @data["standings"]
    opponents, columns = table.values_at("opponents", "columns")
    rows = table["teams"].map do |slug, row|
      stats = columns.zip(row.last(columns.size)).to_h
      {
        "university" => slug,
        "games" => row.first,
        "wins" => stats.fetch("wins"),
        "losses" => table.dig("losses", slug),
        "draws" => stats.fetch("draws", 0),
        "points" => stats["points"],
        "average" => stats.fetch("average"),
        "cells" => opponents.zip(row[1, opponents.size]).to_h
      }
    end
    { "citation" => citation(nil), "url" => @data.dig("source", "ndl_url"), "opponents" => opponents, "self_mark" => table["self_mark"], "rows" => rows }
  end

  # The book and its pages: the game's own page where the file gives one,
  # else the file's.
  def citation(entry)
    pages = (entry&.dig("page") || @data.dig("source", "pages")).to_s
    "#{book}#{pages.match?(/\D/) ? "pp. " : "p. "}#{pages.tr("-", "–")}"
  end

  # Scorebook's keys: runs per inning as strings, "X" for a bottom half not
  # played, and the hits and errors totals where the box score gives them.
  def scoreboard(entry)
    detail = { "stadium" => entry["venue"] }
    { "Top" => entry["top"], "Bottom" => entry["bottom"] }.each do |half, team|
      self.class.innings(entry.dig("line_score", team).to_s).each.with_index(1) do |runs, inning|
        detail["runs#{inning}#{half}"] = runs == "x" ? "X" : runs
      end

      if (totals = entry.dig("totals", team))
        detail["hitsTotal#{half}"] = totals[1].to_s
        detail["errorsTotal#{half}"] = totals[4].to_s
      elsif (totals = entry.dig("lineup_totals", team))
        detail["hitsTotal#{half}"] = totals[1].to_s
      end
    end
    detail.compact
  end
end
