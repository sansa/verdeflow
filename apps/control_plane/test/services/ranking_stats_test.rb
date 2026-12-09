require "test_helper"

# The Ruby port of the UI statistics (apps/ui/src/stats.ts) must give the same
# numbers; these are the UI tests' reference values (stats.test.ts).
class RankingStatsTest < ActiveSupport::TestCase
  test "t distribution matches the UI and tables" do
    assert_in_delta 0.5, RankingStats.t_cdf(0, 5), 1e-10
    assert_in_delta 2.228, RankingStats.t_quantile(0.975, 10), 1e-3
    assert_in_delta 4.303, RankingStats.t_quantile(0.975, 2), 1e-3
    assert_in_delta 1.962, RankingStats.t_quantile(0.975, 1000), 1e-3
    assert_in_delta 0.975, RankingStats.t_cdf(2.228, 10), 1e-3
  end

  test "summarize and Welch match the UI" do
    s = RankingStats.summarize([ 2, 4, 6 ])
    assert_equal [ 3, 4.0, 2.0 ], s.values_at(:n, :mean, :sd)
    assert_in_delta 4.303 * (2 / Math.sqrt(3)), s[:ci95], 1e-3
    assert_nil RankingStats.summarize([ 5 ])[:ci95]

    d = RankingStats.welch([ 9, 9.5, 10.5, 11 ], [ 7, 7.5, 8.5, 9 ])
    assert_in_delta(-2, d[:diff], 1e-10)
    assert_in_delta 6, d[:df], 1e-6
    half = 2.447 * Math.sqrt(0.8333 / 4 + 0.8333 / 4)
    assert_in_delta(-2 - half, d[:lo], 1e-2)
    assert_in_delta(-2 + half, d[:hi], 1e-2)
    assert_operator d[:p], :<, 0.05
    assert_nil RankingStats.welch([ 1 ], [ 2, 3 ])
  end

  test "median and MAD outliers match the UI" do
    assert_equal 2, RankingStats.median([ 3, 1, 2 ])
    assert_equal 2.5, RankingStats.median([ 4, 1, 3, 2 ])
    assert_nil RankingStats.median([])
    assert_equal [ 0 ], RankingStats.outlier_indices([ 140.2, 19.1, 23.0, 21.4, 18.3 ])
    assert_equal [], RankingStats.outlier_indices([ 3.92, 3.62, 3.77, 3.84, 3.54 ])
    assert_equal [], RankingStats.outlier_indices([ 1, 2, 99 ])
    assert_equal [], RankingStats.outlier_indices([ 5, 5, 5, 5, 9 ])
  end
end
