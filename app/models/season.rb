class Season < ApplicationRecord
    has_many :games

    # Newest season first: within a year autumn comes before spring, which
    # ordering by term (a string) would get the wrong way round.
    scope :newest_first, -> { order(Arel.sql("seasons.year DESC, CASE seasons.term WHEN 'autumn' THEN 1 ELSE 0 END DESC")) }

    TERM_LABELS = { "spring" => "春季", "autumn" => "秋季" }.freeze

    def term_ja
        TERM_LABELS.fetch(term, term)
    end

    def title
        "#{year}年#{term_ja}"
    end

    # Seasons ranked the usual way, by 勝ち点 (best-of-three cards won) and then
    # 勝率: from 1950, the formats before it having varied, but not 2020 and 2021
    # (a one-game round, then two-game cards scored in points, which the
    # standings here don't follow).
    POINTS_SEASONS = [ [ 2020, "spring" ], [ 2020, "autumn" ], [ 2021, "spring" ], [ 2021, "autumn" ] ].freeze
    FIRST_YEAR_RANKED = 1950

    def ranked?
        year >= FIRST_YEAR_RANKED && !points_season?
    end

    # One of POINTS_SEASONS, which Standings ranks by points (a win 1, a draw 0.5).
    def points_season?
        POINTS_SEASONS.include?([ year, term ])
    end

    # The seasons with no league games because of the war: the league was
    # dissolved in 1943 and played again from 1946 spring (『立教大学野球部史』
    # p. 157, リーグ解散). Their pages say so rather than that nothing is recorded.
    WARTIME_YEARS = (1943..1945)
    NOT_HELD_FOR_WAR = "戦争のため行われなかった（1943年に連盟が解散し、1946年春季にリーグ戦が再開した）。"

    def not_held_for_war?
        WARTIME_YEARS.cover?(year)
    end

    # Why the season had no league games, or nil.
    def not_held_reason
        NOT_HELD_FOR_WAR if not_held_for_war?
    end

    # Seasons that were played but have no games here, because the printed
    # source (『立教大学野球部史』, the only one before Scorebook's 1938) has
    # only 立教's games and 立教 didn't take part. The label goes in the season
    # list, the sentence in the season's summary.
    ABSENT_SEASONS = {
        [ 1932, "spring" ] => {
            label: "立教は渡米のため不参加",
            summary: "立教が渡米していて出場しなかった。このサイトの1937年以前の試合は立教大学野球部史による立教の試合だけなので、この季の試合はない。"
        }
    }.freeze

    # Why the season has no games here, for the season list, or nil.
    def no_games_label
        return "戦争のため行われず" if not_held_for_war?

        ABSENT_SEASONS.dig([ year, term ], :label)
    end

    # The same, as the sentence the season's summary gives, or nil.
    def no_games_summary
        not_held_reason || ABSENT_SEASONS.dig([ year, term ], :summary)
    end

    # The season before this one (spring before autumn, the year's autumn before
    # the next spring), without the large Scorebook columns.
    def previous
        year_before, term_before = term == "autumn" ? [ year, "spring" ] : [ year - 1, "autumn" ]
        Season.select(:id, :year, :term).find_by(year: year_before, term: term_before)
    end

    # Whether games (a season's) are only one club's, from its history (a printed
    # source, SourceGameImport): one university is in every game. The site then
    # doesn't have all of the season's games, so nothing is worked out from them as
    # if it did (standings, tags, title odds). A season taken whole from a book
    # of every club's games (『六大学野球全集』) is not: it is worked out like any.
    def self.only_one_club?(games)
        games.any?(&:source_citation) && games.map { |game| [ game.team0_id, game.team1_id ] }.reduce(:&).any?
    end

    # The same for this season's games.
    def only_one_club?
        Season.only_one_club?(games.select(:id, :team0_id, :team1_id, :source_citation).to_a)
    end

    # The printed 勝敗表 (SourceGameImport) when the site has only one club's
    # games, so its standings are the book's, not worked out from them; else nil.
    def printed_standings
        source_standings if only_one_club?
    end

    def finished?
        return true if scorebook_games.blank?

        scorebook_games.none? { |g| g["gameStatus"] == "試合前" }
    end

    # O(1) after the first call per season (memoized), instead of every
    # caller doing its own O(n) Array#find over the season's full cached
    # box-score list — this is on a hot path (called per game on pages that
    # render many games at once, like the all-games ICS export).
    def scorebook_game(scorebook_game_id)
        return nil if scorebook_game_id.nil?

        @scorebook_games_by_id ||= (scorebook_games || []).index_by { |g| g["id"] }
        @scorebook_games_by_id[scorebook_game_id]
    end
end
