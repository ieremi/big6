require "test_helper"

class SourceGameImportTest < ActiveSupport::TestCase
  FILE = Rails.root.join("db/sources/rikkyo_yakyubushi_1981/1924_autumn.yml")

  setup do
    @season = Season.create!(year: 1924, term: "autumn")
    @hosei = University.create!(name: "Hosei University", short_name: "法大", slug: "hosei", position: 14)
    @rikkio = University.create!(name: "Rikkio University", short_name: "立大", slug: "rikkio", position: 16)
    @keio = University.create!(name: "Keio University", short_name: "慶大", slug: "keio", position: 12)
  end

  test "adds the game with its result, round and the source cited" do
    game = SourceGameImport.call(FILE, played_on: Date.new(1924, 9, 24))

    assert_equal [ @season, @rikkio, @hosei, 7, 2, 1, "finished" ],
      [ game.season, game.team0, game.team1, game.team0_score, game.team1_score, game.game_number, game.game_status ]
    assert_equal "立教大学野球部 編『立教大学野球部史』（1981年）pp. 29–31", game.source_citation
    assert_equal "https://dl.ndl.go.jp/pid/12172714/1/37", game.source_url
    assert_nil game.scorebook_game_id
  end

  test "stores the line score in Scorebook's shape, so the scoreboard shows it" do
    game = SourceGameImport.call(FILE, played_on: Date.new(1924, 9, 24))
    scoreboard = GameScoreboard.new(game)

    assert_equal 1..9, scoreboard.innings
    assert_equal %w[0 0 3 0 0 0 4 0 0], scoreboard.innings.map { |n| scoreboard.top_runs(n) }
    assert_equal %w[2 0 0 0 0 0 0 0 0], scoreboard.innings.map { |n| scoreboard.bottom_runs(n) }
    assert_equal [ 7, 2 ], [ scoreboard.top_total, scoreboard.bottom_total ]
    assert_equal [ "池袋", "4", "5" ], [ scoreboard.stadium, scoreboard.top_hits, scoreboard.bottom_hits ]
  end

  test "gives a bottom half not played as X, and the errors where the box score has them" do
    game = SourceGameImport.call(FILE, played_on: Date.new(1924, 10, 24))
    scoreboard = GameScoreboard.new(game)

    assert_equal [ @rikkio, @keio, 2, 7 ], [ game.team0, game.team1, game.team0_score, game.team1_score ]
    assert_equal "X", scoreboard.bottom_runs(9)
    assert_equal [ "4", "1" ], [ scoreboard.top_errors, scoreboard.bottom_errors ]
  end

  test "updates the same game when run again" do
    first = SourceGameImport.call(FILE, played_on: Date.new(1924, 9, 24))
    again = SourceGameImport.call(FILE, played_on: Date.new(1924, 9, 24))

    assert_equal first, again
    assert_equal 1, Game.where(season: @season).count
  end

  test "refuses a date with no game in the file" do
    assert_raises(ArgumentError) { SourceGameImport.call(FILE, played_on: Date.new(1924, 9, 25)) }
  end

  test "adds every game of a file that has a line score, and the printed standings" do
    University.create!(name: "Waseda University", short_name: "早大", slug: "waseda", position: 13)
    University.create!(name: "Meiji University", short_name: "明大", slug: "meiji", position: 15)

    games, skipped = SourceGameImport.season(FILE)

    assert_equal 8, games.size
    assert_empty skipped
    table = @season.reload.source_standings
    assert_equal "立教大学野球部 編『立教大学野球部史』（1981年）pp. 29–31", table["citation"]
    assert_equal %w[waseda keio meiji rikkio hosei], table["rows"].map { |row| row["university"] }
    assert_equal({ "university" => "rikkio", "games" => 8, "wins" => 2, "losses" => 6, "draws" => 0, "points" => nil, "average" => ".250",
      "cells" => { "waseda" => "0", "keio" => "0", "meiji" => "0", "rikkio" => "：", "hosei" => "2" } }, table["rows"][3])
    assert @season.only_one_club?
  end

  test "imports both games printed on one day and a playoff, and refuses to pick one of the day's two by date" do
    Season.create!(year: 1928, term: "autumn")
    %w[waseda tokyo].each.with_index(20) { |slug, position| University.create!(name: slug, short_name: slug, slug: slug, position: position) }
    path = file_fixture("rikkyo_yakyubushi_1981/playoff_and_same_day.yml")

    games, skipped = SourceGameImport.season(path)

    assert_equal [ %w[hosei rikkio], %w[tokyo rikkio], %w[rikkio waseda] ], games.map { |game| [ game.team0.slug, game.team1.slug ] }
    assert_empty skipped
    playoff = games.last
    # Not counted, named in place of a round, numbered after the pair's games (none here) for its page's URL.
    assert_equal [ "3位決定戦", false, 1, "3位決定戦" ], [ playoff.playoff, playoff.counted_in_stats, playoff.game_number, playoff.round_name ]
    assert_not playoff.title_playoff?
    assert_raises(ArgumentError) { SourceGameImport.call(path, played_on: Date.new(1928, 10, 17)) }

    SourceGameImport.call(path, played_on: Date.new(1928, 11, 6)) # again: the same game, the same number
    assert_equal [ 1, 1 ], [ Game.where(playoff: "3位決定戦").count, playoff.reload.game_number ]
  end

  test "skips the games of a file with no line score" do
    season = Season.create!(year: 1928, term: "spring")
    %w[waseda tokyo meiji].each.with_index(20) { |slug, position| University.create!(name: slug, short_name: slug, slug: slug, position: position) }

    games, skipped = SourceGameImport.season(file_fixture("rikkyo_yakyubushi_1981/without_line_scores.yml"))

    assert_equal 1, games.size
    assert_equal [ Date.new(1928, 5, 5) ], skipped
    assert_nil season.reload.source_standings
  end

  test "keeps the file's discrepancies about the game with it, and none for a game without" do
    Season.create!(year: 1930, term: "spring")
    file = Rails.root.join("db/sources/rikkyo_yakyubushi_1981/1930_spring.yml")

    second = SourceGameImport.call(file, played_on: Date.new(1930, 4, 17)) # games[1], 法政2回戦
    first = SourceGameImport.call(file, played_on: Date.new(1930, 4, 16))

    assert_equal 1, second.source_notes.size
    assert_match "法政2回戦の法政の回ごとの得点", second.source_notes.first
    assert_nil first.source_notes
  end

  test "keeps what the book says of how the game went" do
    Season.create!(year: 1929, term: "spring")
    file = Rails.root.join("db/sources/rikkyo_yakyubushi_1981/1929_spring.yml")

    game = SourceGameImport.call(file, played_on: Date.new(1929, 5, 11)) # 慶應1回戦

    assert_equal "雨のため七回コールドゲーム", game.source_remark
    assert_nil SourceGameImport.call(file, played_on: Date.new(1929, 5, 12)).source_remark
  end
  test "fills in a season from a book of every club's games, keeping the games already taken from the club's history" do
    season = Season.create!(year: 1927, term: "spring")
    University.create!(name: "Meiji University", short_name: "明大", slug: "meiji", position: 15)
    tokyo = University.create!(name: "Tokyo University", short_name: "東大", slug: "tokyo", position: 17)
    SourceGameImport.season(Rails.root.join("db/sources/rikkyo_yakyubushi_1981/1927_spring.yml"))
    assert season.only_one_club?

    games, skipped = SourceGameImport.season(Rails.root.join("db/sources/rokudaigaku_yakyu_zenshu_1931/1927_spring.yml"))

    assert_equal [ 26, [] ], [ games.size, skipped ]
    assert_equal 26, Game.where(season: season).count
    assert_not season.only_one_club?

    # 立教's 法政決勝 (5/10): the history's figures and citation, the 全集 as well, and where they disagree.
    rikkyo_game = Game.find_by!(season: season, played_on: Date.new(1927, 5, 10))
    assert_match "立教大学野球部史", rikkyo_game.source_citation
    assert_equal [ "庄野義信 編『六大学野球全集』中巻（改造社、1931年）p. 536" ], rikkyo_game.source_also.map { |source| source["citation"] }
    assert_match "中野", rikkyo_game.source_notes.last
    assert_equal %w[日付 スコア], rikkyo_game.source_also.first["agrees"] # no line score read in the 全集; its 球場 differs
    both = Game.find_by!(season: season, played_on: Date.new(1927, 5, 8)) # 法立2回戦: its line score in both
    assert_equal %w[日付 スコア 球場 回ごとの得点], both.source_also.first["agrees"]

    # Not 立教's: from the 全集, cited by its page.
    other = Game.find_by!(season: season, played_on: Date.new(1927, 4, 23), team0: tokyo)
    assert_equal [ "庄野義信 編『六大学野球全集』中巻（改造社、1931年）p. 512", 2, 4 ], [ other.source_citation, other.team0_score, other.team1_score ]

    # 慶法1回戦: its page is missing from the scan, so no line score, sides as the score lists them.
    unknown = Game.find_by!(season: season, played_on: Date.new(1927, 5, 17), team0: @keio)
    assert_equal [ @hosei, 1, 0 ], [ unknown.team1, unknown.team0_score, unknown.team1_score ]
    assert_empty GameScoreboard.new(unknown).innings.to_a

    # Again: nothing doubled.
    SourceGameImport.season(Rails.root.join("db/sources/rokudaigaku_yakyu_zenshu_1931/1927_spring.yml"))
    assert_equal 26, Game.where(season: season).count
    assert_equal 1, rikkyo_game.reload.source_also.size
  end

  test "takes a game the club history has on another day (same_as) as the same game" do
    season = Season.create!(year: 1928, term: "autumn")
    University.create!(name: "Waseda University", short_name: "早大", slug: "waseda", position: 13)
    University.create!(name: "Meiji University", short_name: "明大", slug: "meiji", position: 15)
    tokyo = University.create!(name: "Tokyo University", short_name: "東大", slug: "tokyo", position: 17)
    SourceGameImport.season(Rails.root.join("db/sources/rikkyo_yakyubushi_1981/1928_autumn.yml"))

    SourceGameImport.season(Rails.root.join("db/sources/rokudaigaku_yakyu_zenshu_1931/1928_autumn.yml"))

    assert_equal 35, Game.where(season: season).count
    first = Game.find_by!(season: season, team0: tokyo, team1: @rikkio, game_number: 1)
    assert_equal Date.new(1928, 10, 17), first.played_on # the club history's, as printed
    assert_equal %w[スコア 球場], first.source_also.first["agrees"] # not 日付
    assert_match "十月二十五日", first.source_notes.last
  end
end
