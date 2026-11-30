ENV["RAILS_ENV"] ||= "test"
require_relative "../config/environment"
require "rails/test_help"

module ActiveSupport
  class TestCase
    # The full suite runs in a few seconds single-process. Forked parallel
    # workers add per-worker setup across the four databases (primary, cache,
    # queue, cable) and do not compose with the non-transactional, multi-
    # connection reservation concurrency test. Keep tests single-process until
    # the suite is large enough that parallelization is worth making compatible.
    parallelize(workers: :number_of_processors, threshold: 128)

    # Setup all fixtures in test/fixtures/*.yml for all tests in alphabetical order.
    fixtures :all

    # Add more helper methods to be used by all tests here...
  end
end
