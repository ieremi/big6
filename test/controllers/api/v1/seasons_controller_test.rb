require "test_helper"

class Api::V1::SeasonsControllerTest < ActionDispatch::IntegrationTest
  test "lists the seasons newest first, autumn before spring within a year" do
    Season.create!(year: 2025, term: "autumn")

    get "/api/v1/seasons"

    assert_equal [ [ 2026, "autumn" ], [ 2026, "spring" ], [ 2025, "autumn" ] ], response.parsed_body.map { |season| season.values_at("year", "term") }
  end

  test "gives why a wartime season had no games, and null for the others" do
    Season.create!(year: 1944, term: "spring")

    get "/api/v1/seasons"

    by_title = response.parsed_body.index_by { |season| season["title"] }
    assert_match "戦争のため", by_title.fetch("1944年春季")["not_held_reason"]
    assert_nil by_title.fetch("2026年春季")["not_held_reason"]

    get "/api/v1/seasons/1944/spring"

    assert_match "戦争のため", response.parsed_body["not_held_reason"]
    assert_equal [], response.parsed_body["games"]
  end
end
