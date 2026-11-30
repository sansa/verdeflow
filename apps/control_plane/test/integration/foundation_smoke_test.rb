require "test_helper"
require "timeout"

class FoundationSmokeTest < ActionDispatch::IntegrationTest
  test "Rails boots and responds to its health endpoint" do
    get rails_health_check_path
    assert_response :success
  end

  test "Solid Cache persists a value" do
    key = "foundation-smoke-#{SecureRandom.uuid}"
    Rails.cache.write(key, "ok")
    assert_equal "ok", Rails.cache.read(key)
  ensure
    Rails.cache.delete(key) if key
  end

  test "Solid Queue accepts a job" do
    assert_difference "SolidQueue::Job.count", 1 do
      FoundationSmokeJob.perform_later
    end
  end

  test "Solid Cable stores a broadcast" do
    channel = "foundation-smoke-#{SecureRandom.uuid}"
    ActionCable.server.broadcast(channel, { status: "ok" })
    Timeout.timeout(5) do
      sleep 0.01 until SolidCable::Message.where(channel: channel).exists?
    end
    assert_equal 1, SolidCable::Message.where(channel: channel).count
  end
end
