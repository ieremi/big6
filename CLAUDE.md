# CLAUDE.md

A Rails 8.1 site (plus a JSON Web API) for the Tokyo Big6 Baseball League (東京六大学野球): every game since 1925, seasons and standings, head-to-head matchups, players and their stats, rankings, and generated OG images. Most of the data comes from scraping outside sources. The UI text is Japanese, and so are many stored values (for example the game statuses).

## Stack

- Ruby 3.4 (`.ruby-version`), Rails 8.1, PostgreSQL, Puma
- Hotwire: Turbo plus Stimulus through importmap. There is no JS build step or `package.json`; Stimulus controllers are in `app/javascript/controllers/`.
- Propshaft assets and a single stylesheet, `app/assets/stylesheets/application.css`
- Solid Queue, Solid Cache and Solid Cable. Each one uses its own database in production.
- `ruby-vips` (through `image_processing`) renders the OG images. Japanese text needs a CJK font, which both Dockerfiles install (`fonts-ipafont-gothic`).
- Nokogiri and `Net::HTTP` for the scrapers. There is no HTTP client gem.
- Minitest with YAML fixtures. RuboCop uses `rubocop-rails-omakase`.

## Commands

```sh
bin/setup --skip-server          # install gems, prepare the DB (the devcontainer runs this)
bin/dev                          # = bin/rails server
bin/rails test                   # the whole suite (~415 tests, runs in parallel)
bin/rails test test/models/game_test.rb:42
bin/rubocop                      # add -a to autocorrect
bin/ci                           # everything in config/ci.rb: rubocop, audits, brakeman, tests, seeds
bin/rails runner script/big6/<script>.rb   # data import and maintenance (see below)
```

In the devcontainer, `DB_HOST=postgres` points `config/database.yml` at the compose Postgres (user and password are `postgres`). `db/seeds.rb` creates the 6 universities and every Season from 1925 through 2026, plus 1922 spring to 1924 autumn (before the league of six, for games from printed sources). Games, players and stats are not seeded; they come from the import scripts.

## Domain model

- **University**: the 6 teams. Views and the API refer to them by `slug` (`waseda keio meiji hosei tokyo rikkio`; Rikkyo's slug is spelled **`rikkio`**). `position` sets the display order. Colours and initials are constants in the model.
- **Season**: `year` plus `term` (`spring` or `autumn`). It holds large JSONB caches of the raw Scorebook data (`scorebook_data`, `scorebook_games`, tens to hundreds of KB per season). Don't load them in bulk: use `LiteSeasonPreload` or `select` only the columns you need.
- **Game**: `team0` and `team1` (team0 = top/visitor as Scorebook records it), `game_number` (the round: 1回戦, 2回戦, ...), scores, attendance, weather, video URL, and `league_official_data` (JSONB, a provisional box score from big6.gr.jp).
  - `game_status` is an enum whose stored values are Japanese: `scheduled 試合前`, `in_progress 試合中`, `finished 試合終了`, `cancelled 中止`, `no_game ノーゲーム`.
  - A game that wasn't held (`not_held?`) has **no `game_number`** and no score; a `before_validation` callback clears the number. `Game.record_cancellation` is the single path for recording one.
  - A game Scorebook doesn't have can come from a transcription of a printed source (`db/sources`, `SourceGameImport`, `script/big6/import_source_game.rb`). It has `source_citation` and `source_url` (shown on the game page, and as `source` in the API) and its line score in `source_scoreboard`, in Scorebook's own shape, which `GameScoreboard` falls back to. A season whose games are all one club's (`Season.only_one_club?`, a club history's) shows the printed table as its standings page and API (`Season#printed_standings`) and its summary says so, while tags and title odds are left out. A book of every club's games (`season.complete` in its files, 『六大学野球全集』) makes the season whole and worked out like any other; a game it shares with a club history keeps the history's figures and lists the second book in `source_also` (`source.also` in the API).
  - `counted_in_stats: false` marks the playoffs. They are shown but left out of player totals and rankings. Scorebook's 優勝決定戦 have no `playoff`; a printed source's game outside the league table has its name there (1928 autumn's 3位決定戦), numbered as the pair's next round for its URL. `Game#title_playoff?` tells the title playoff apart (whose winner `SeasonChampion` and friends take as champion), and `round_name` / `round_title` write a round (「2回戦」, 「第2回戦」) or the playoff's name: use them rather than formatting `game_number`.
- **Player**: from Scorebook's 名鑑. Keyed by `scorebook_id`, which is also the id used in `/players/:id` URLs and the API. The table also holds staff (監督, 部長, ...), not just players.
  - `league_official_id` is the player's ID on big6.gr.jp (`AK23UT0`, see `docs/league-site-player-id.md`). `LeagueOfficialPlayerLink` sets it when a scraped box score first shows the player, by reading the player's page there (full name, entry year and high school are shown only while the player is enrolled). `LeagueOfficialLineup` matches provisional lineups by it, and falls back to guessing from the short name, high school and entry year.
- **GameMember** (roster per game, 2021 onward), **BattingLine**, **PitchingLine** (per-game box score; innings are stored as `outs`).
- **PrimeMinisterTerm** and **GdpPerCapitaYear**: reference data shown on season pages (from Wikidata and the World Bank).

Most of `app/models/` is plain Ruby rather than ActiveRecord: scrapers and importers, view-model calculators (`Standings`, `ChampionshipOdds`, `TitleRace`, `TeamStrength`, `SeasonChampion`, `StreakRecords`, `NextGameDay`, `TeamStats`, `CardOrders`, `StandingsOrders`, `ScheduleConventions`, `Matchup`, `TeamRecord`, `PlayerStats`, `PlayerRanking`, `PlayerSearch`, `SeasonWeeks`, `GameScoreboard`, ...) and OG image renderers (`OgImage` subclasses; `OgImages` is the shared entry point for both the site and the API). Every class opens with a comment explaining why it exists. Read that comment before changing the class.

## Data sources and syncing

| Source | Classes | What it provides |
|---|---|---|
| big6scorebook.jp (the canonical source) | `ScorebookSync`, `PlayerSync`, `GameStatsImport`, `GameMemberImport`, `script/big6/scorebook/*`, `script/big6/game.rb` | games, scores, innings, players, box scores, rosters |
| big6.gr.jp (the official league site) | `LeagueOfficialScheduleScraper`, `LeagueOfficialGameScraper` (read back by `LeagueOfficialScoreboard` and `LeagueOfficialLineup`) | newly added 3回戦 games, cancellations, provisional box scores and lineups before Scorebook publishes |
| sportsbull.jp | `SportsbullVideoScraper` | full-match replay links (2023 onward) |
| JMA (気象庁) | `JmaWeatherScraper` | daily Tokyo weather |
| Wikidata, World Bank | `ReferenceDataSync` | Prime Ministers, GDP per capita |

Recurring jobs (`config/recurring.yml`, production only):
- `SyncRecentGamesJob` runs hourly. It covers games from the last 3 days: schedule, videos, weather, Scorebook, provisional data and player box scores.
- `RefreshLiveScoreboardsJob` runs every 5 minutes. It does nothing unless a game is under way or due to have started. From 45 minutes before a game's start it also reads the game's page on the league site (not Scorebook), for the starting lineup.
- `CheckScorebookStatsJob` runs every 20 minutes from 1:00 to 4:40 Tokyo time. Each run checks 40 players' batting lines against their Scorebook player pages, oldest check first. It records the results in `scorebook_stats_player_checks` and `scorebook_stats_differences` and changes nothing else.

Production runs the Solid Queue supervisor inside Puma (`SOLID_QUEUE_IN_PUMA`).

`docs/` holds notes, in Japanese, for **people building software on Tokyo Big6 baseball data**. It is not written for developers of this site. It covers how the data sources (big6.gr.jp, Scorebook, this site's Web API) behave, since none of them documents it, and what to watch out for. The notes don't link to this site's code or to GitHub. The first page covers the URL of big6.gr.jp's game pages.
- When you learn something new about a source, add or update a page there, noting the date it was checked.
- The site publishes `docs/` unchanged at `/developers`. `DeveloperDoc` renders the Markdown with commonmarker, turning `*.md` links into site links. A link to any other repository path is rendered as plain text.
- A new page is `docs/<lowercase-and-hyphens>.md`, and appears at `/developers/<name>`. Link between pages by their `.md` file names.

Scorebook is the source of truth. Provisional data from the league site must never overwrite or regress what Scorebook already has; several recent fixes guarded against exactly that. Scorebook's own data also has known errors, which are corrected at import time: `script/big6/known_game_number_overrides.rb`, `known_team_corrections.rb`, and the round relabelling for replays in `ScorebookSync`.

The scripts in `script/big6/` are run with `bin/rails runner`, and each one documents its env vars in its header. The main ones:
- `full_sync.rb` runs the Scorebook season import in the right order. `FROM_YEAR` and `SEASON_LIMIT` split it into batches.
- `import_players.rb` must run before `import_game_members.rb` and `import_game_stats.rb`.
- `import_game_stats.sh` restarts the stats import each time `MemoryGuard` stops it with exit code 75.
- `update_cancelled_games.rb` and `update_reference_data.rb`.
- `check_scorebook_stats.rb` reports what `CheckScorebookStatsJob` has found and exits with status 1 if there are differences not marked known. `CHECK=1 IDS=…` checks those players immediately. `MARK_KNOWN=1` marks the current new differences as known once they have been reviewed.
- Scripts named `fix_*`, `delete_*` and `backfill_*` are one-off data fixes.

## Routes and controllers

- HTML pages: `/games` (search, plus per-team browsing at `/games/:team`), `/seasons/:year/:term` (plus `/standings`), `/seasons/card_orders`, `/seasons/standings_orders`, `/seasons/conventions`, `/matchups/:team0/:team1[/:year[/:term[/:game_number]]]` (a single game page is a matchup URL), `/universities/:slug`, `/players`, `/players/:id`, `/rankings/:kind`, `/articles` (読み物: `Article` lists them, each at `/articles/:slug` with its own view; the draft ones read `db/articles/draft_<year>.yml` through `DraftEntrants`).
- Almost every page has a sibling `.../og.png` route that renders its OG image.
- Seasons and games also serve `.ics` calendars (`IcsCalendar`, `IcsGameEvent`). `/sitemap.xml` is a sitemap index of `/sitemaps/{pages,games,players}.xml`. `/llms.txt` (`LlmsController`, llmstxt.org format) describes the site, its URL layout, the API and the MCP server for AI assistants; keep it in step when those change.
- The Web API lives under `/api/v1/*` (`Api::V1::BaseController < ActionController::API`). Games are identified by `year/term/team0/team1/round`, never by database id. The API is documented in the page at `/api/docs` (`app/views/api_docs/show.html.erb`, which includes a live sandbox) and, for machines such as ChatGPT GPT Actions, in OpenAPI 3.0 at `config/openapi.yml` (served as `/api/v1/openapi.json`; a test checks it covers exactly the JSON routes). The MCP server at `/mcp` (`Big6Mcp`, the `mcp` gem, stateless Streamable HTTP, no auth) turns each operation of that spec into a read-only tool that GETs the API inside the app, so it follows the spec with no code of its own. **Update both whenever you change the API.**
- The players page and the players API share `PlayerSearch`; the rankings page and the rankings API share `PlayerRanking`. Keep filtering and sorting logic in those models, not in the controllers.
  - Their defaults differ on purpose. The rankings page matches the league's own rankings: the latest season, the league's minimum (`PlayerRanking::LEAGUE`: the team's games × 3.1 plate appearances or × 2 innings, counting only games whose box score is in so it stays in step with the totals while Scorebook lags; see `docs/league-site-qualifying.md`) and batters ranked by batting average (`order_by: "average"`). The API keeps its original defaults (career unless a season is given, 40 or 10, OPS) so existing callers aren't changed; `minimum=league&sort=average` gives the page's result.
- Tables can be sorted by up to three columns (clicking a heading makes it the first key and moves the others down), on the server (`SortOrder` read from comma-separated `sort` and `direction` params; `GameSortable`, `SortableHelper`, `PlayerSearch`, `PlayerRanking`) and in the browser (`sortable_table_controller.js`). Sort and filter state has to survive form resubmits (hidden fields).

## Sign-in and admin pages

- Sign-in is Google only, through OmniAuth (`config/initializers/omniauth.rb`). **For now only admins can sign in.** Accounts that aren't allowed are refused, and nothing about them is saved in the DB.
- `LoginPolicy` decides who may sign in:
  - `ADMIN_EMAILS` (comma-separated, verified addresses only) lists the admins.
  - `OPEN_LOGIN=1` lets anyone sign in as an ordinary user. This switch exists for later, when sign-in opens to the public.
- The data is split across two tables: `users` (with an `admin` flag that is reset from `ADMIN_EMAILS` at every sign-in) and `identities` (provider + uid), so more sign-in providers can be added later.
- The admin pages live under `Admin::` and inherit from `Admin::BaseController` (`require_admin`, plus `X-Robots-Tag: noindex`). Public pages have no links to `/login` or `/admin`, and `robots.txt` disallows both.
- In development, OmniAuth's `developer` strategy (enter an email address) is also enabled, so you can sign in without Google. `ADMIN_EMAILS` still applies.
- Tests use OmniAuth's test mode (`OmniAuth.config.mock_auth`). Integration tests can sign in with `sign_in` from `test_helper.rb` (`admin: false` signs in an ordinary user).
- **Games data check** (`GameDataCheck`, `/admin/game_checks`): this runs sanity checks over the `games` table only, with no network access, and changes nothing. It flags:
  - a university with two games on one day
  - a game whose two sides are the same university
  - a university playing a different opponent within 2 days
  - a series with repeated or missing round numbers
  - a series with games after one side already has 2 wins
  - a series that ended with neither side at 2 wins
  - a season whose number of pairings is wrong
  - a past game still 試合前 or 試合中
  - a game finished with the league site's score though its page doesn't show it over (`LeagueOfficialGameScraper.over?`)
  - a game over on both whose score isn't the league page's runs

  Many findings are legitimate exceptions (the schedules of the 1940s, playoffs, replays). An admin marks those as reviewed (`GameCheckReview`, keyed like the finding), and reviewed findings are hidden from the list. The 2020 seasons (`SPECIAL_FORMATS`) are excluded from the series and opponent checks.
- **Server errors** (`ServerError`, `/admin/server_errors`): production has no error tracker, so the `ServerErrorRecorder` middleware (`lib/middleware/`, inserted in `config/application.rb`) records each request that ends in a 500 (not the 4xx Rails answers for a missing record and so on). Requests failing the same way (exception class, controller action, first app backtrace line) share one counted row, with the latest request's path, user agent and backtrace. An admin deletes a row once fixed. Recording never fails the request; if it can't write, it only logs.
- **Fix suggestions** (`FixSuggestion` / `FixSuggestionLine`, `/admin/suggestions`):
  - When `CheckScorebookStatsJob` reads a player's Scorebook page, it looks for lines filed under the wrong game. If the line's university is neither side of the game, it guesses that the line belongs to that university's game on the same day (`misfiled_lines`). A game whose two sides are the same university is listed for review (`same_team_game`).
  - A suggestion collects its lines from each player's page as the job checks them. Players on the guessed game's roster are checked first, so the whole team's lines arrive sooner.
  - `FixSuggestion#line_states` reports, for each line, whether it is already in the guessed game (imported, with matching or different values), added by applying, or still to add. A suggestion whose every line is already there with the same values has nothing to fix; only Scorebook's player page is wrong. `classify!` moves such a suggestion from `pending` to **`not_needed` (対応不要)**, and back to `pending` if a missing line turns up. The job reclassifies at the start of every run and whenever it adds lines. It never touches approved or discarded suggestions.
  - Sometimes the player's Scorebook page also has a line on the same day filed under the player's own university's game (`FixSuggestion.twin_of`, stored as `twin_scorebook_game_id`). In that case the misfiled line isn't a missing line: it's a box score from some other game that has strayed in. Such lines are never applied. When every line of a suggestion is like this (`stray?`), it is shown as 「別の試合の成績の紛れ込み（要確認）」.
  - An admin approves or discards each suggestion, and can send any decision back to pending. The nightly job never recreates a suggestion with the same key, even after it has been discarded.
  - Approving doesn't change any stats. The stats change only when an admin presses **"成績に反映"** (`FixSuggestion#apply!`) on an approved suggestion. That adds its lines as `BattingLine`s of the guessed game, with `fix_suggestion_id` set, skipping players who already have a line in that game. `unapply!` removes those lines again. While lines are applied, the decision can't be changed.
  - Applying also publishes an `Announcement` (a notice, one per suggestion) about the fix. The admin can edit its title and body in the apply form. Applying again updates the same notice (its `published_at` stays), and `unapply!` deletes it. The home page shows the latest 3 notices and `/news` lists them all.
  - **Winning and losing pitchers** (kind `pitcher_decisions`, `PitcherDecisions`): Scorebook sometimes has a game's win and loss the wrong way round (the win on a pitcher of the side that lost). `GameStatsImport` stores them as Scorebook has them. Each run of `CheckScorebookStatsJob` looks for such games in our pitching lines (no network) and makes a suggestion for each. Applying an approved one moves each decision to the side it belongs to (the pitcher stays the same) and publishes the notice. Importing the game again keeps the decisions moved. `unapply!` imports the game again from Scorebook. Once Scorebook has the decisions right, an undecided suggestion becomes `not_needed`.
  - When `GameStatsImport` re-imports a game, it keeps lines that have a `fix_suggestion_id`. The exception is when Scorebook's game page now has that player's own line: then the imported line replaces the suggestion's line.

## Performance constraints

Production is a single Render instance with 1 CPU and 2 GB (`render.yaml`, plan `1c-2g`, Singapore), shared by web, jobs and one-off scripts. In late November 2026 memory sat around 30% and CPU around 3%, yet up to about 13% of a day's requests were 502s from Render's proxy (they never reach the app, so `ServerError` doesn't see them). The likely bottleneck is Puma's few threads (`RAILS_MAX_THREADS`, default 3, one process) waiting on the database, not memory or CPU. The database is a small plan (0.1 CPU). Most of the traffic then was AI crawlers (GPTBot, Amazonbot, meta-externalagent) walking `/players` through endless filter × sort combinations, each a cache miss. So `robots.txt` disallows `/players?`, `/games?` and any `sort=`/`direction=` query, and the filter and sort links are `rel="nofollow"`. A new link that adds query parameters to a listing should be too. Keep that in mind:
- Avoid N+1 queries and loading JSONB in bulk. Several classes accept preloaded `games:` or `universities:` for this reason.
- Expensive pages cache their results in `Rails.cache` (sitemap, matchups, ICS, season tags, rankings, player-search counts). Any cache key must vary with every parameter that affects the result. The test environment uses `:null_store`.
- Long scripts should use `MemoryGuard`.
- `config/deploy.yml` and `.kamal/` are leftovers from the Rails template. Deployment is on Render, using the production `Dockerfile`.

## Conventions

- Match the existing comment style: explanatory prose comments above classes and methods that say *why*, often with the Japanese term alongside.
- Commit messages have an imperative, sentence-case subject with no prefix and describe the behaviour from the user's point of view (e.g. "Keep showing the provisional lineup after a game finishes, not just while in progress"). Longer changes get a body explaining the reasoning.
- Tests: `test_helper.rb` provides `stub_method(object, name, callable)`, because Minitest 6 dropped `minitest/mock`. Scraper and sync tests stub the HTTP-fetching methods this way; tests make no real network calls.
- The app's time zone is UTC, but games are played in Tokyo. Code that needs Tokyo dates uses `ActiveSupport::TimeZone["Asia/Tokyo"]` explicitly (see `RefreshLiveScoreboardsJob`).
  - Known flaky test: `test/jobs/refresh_live_scoreboards_job_test.rb:51` builds its games with `Date.current`, which is the UTC date. The test therefore fails between 15:00 and 24:00 UTC, when the Tokyo date is already the next day.
- `bin/rubocop` currently reports some existing offenses. Don't add new ones.
