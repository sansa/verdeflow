require "test_helper"

# Deploying the software under test from a project's images (#65): tags are
# pinned to digests when the manifest is written; a deployment is handed to the
# target machine's device agent with the registry login it needs, and the
# agent reports it ready or failed.
class DeploymentsTest < ActionDispatch::IntegrationTest
  PASSWORD = "a-very-long-secret".freeze
  APP_DIGEST = "sha256:#{'a' * 64}".freeze
  DB_DIGEST = "sha256:#{'b' * 64}".freeze

  setup do
    @user = User.create!(email_address: "dep-res@example.test", password: PASSWORD)
    @project = Project.create!(name: "Deploy lab")
    Membership.create!(user: @user, project: @project, role: "researcher")
    _, @write = PersonalAccessToken.issue!(user: @user, project: @project, name: "CLI",
      scopes: %w[experiments:read experiments:write], expires_at: 1.day.from_now)
    @credential = Experiments::RegistryCredential.create!(project: @project, name: "GitHub", registry: "ghcr.io",
      username: "sansa", token: "ghp_secret")
    Experiments::ContainerImage.create!(project: @project, name: "PetClinic", repository: "ghcr.io/sansa/petclinic-rest",
      registry_credential: @credential)
    @host = Resources::Host.create!(resource_id: "reg:host/pi-01", role: "target", state: "available")
    _, @device_token = Resources::HostToken.issue!(host: @host, name: "pi")
    @plan = Experiments::Plan.create!(project: @project, title: "Deploy plan", created_by_id: @user.id)
    RegistryClient.test_http = lambda do |_method, uri, headers|
      next [ 200, {}, { token: "t" }.to_json ] if uri.path == "/token"
      next [ 401, { "www-authenticate" => %(Bearer realm="https://#{uri.host}/token",service="#{uri.host}") }, "" ] unless headers["Authorization"]
      digest = uri.path.include?("petclinic") ? APP_DIGEST : uri.path.include?("postgres") ? DB_DIGEST : "sha256:#{'c' * 64}"
      uri.path.include?("missing") ? [ 404, {}, "" ] : [ 200, { "docker-content-digest" => digest }, "" ]
    end
  end

  teardown { RegistryClient.test_http = nil }

  def body = JSON.parse(response.body)
  def auth = { "Authorization" => "Bearer #{@write}" }

  def content(target_over = {})
    { "target" => { "repository" => "ghcr.io/sansa/petclinic-rest", "tag" => "d0-d3", "ports" => [ 9966 ],
                    "env" => { "SPRING_PROFILES_ACTIVE" => "postgres" },
                    "readiness" => { "kind" => "http", "port" => 9966, "path" => "/petclinic/actuator/health" },
                    "dependencies" => [ { "name" => "db", "repository" => "docker.io/library/postgres", "tag" => "16",
                                          "env" => { "POSTGRES_PASSWORD" => "petclinic" }, "added_latency_ms" => 1 } ] }.merge(target_over),
      "resources" => { "target" => "reg:host/pi-01" },
      "schema_version" => "0.1.0", "method" => { "measurement_window_s" => 5 },
      "measurement" => { "instruments" => [ { "kind" => "simulated", "schema_version" => "1.0.0", "config" => { "power_w" => 10 } } ] } }
  end

  def create_manifest(doc = content)
    post api_project_manifests_path(@project.public_id), params: { plan_id: @plan.public_id, schema_version: "0.1.0", content: doc },
      headers: auth, as: :json
  end

  def accepted_manifest
    create_manifest
    assert_response :created
    manifest = Experiments::Manifest.find(body.dig("manifest", "id"))
    manifest.accept!
    manifest
  end

  def heartbeat
    post api_agent_device_heartbeat_path, params: { info: {} }, headers: { "Authorization" => "Bearer #{@device_token}" }, as: :json
    assert_response :ok
    body
  end

  test "writing a manifest pins the target and its dependencies to digests" do
    create_manifest
    assert_response :created
    target = Experiments::Manifest.find(body.dig("manifest", "id")).content["target"]
    assert_equal APP_DIGEST, target["image_ref"]
    assert_equal "d0-d3", target["tag"]
    assert_equal DB_DIGEST, target.dig("dependencies", 0, "image_ref")
    assert @credential.reload.last_used_at, "the project's login was used for its private image"
  end

  test "an image that cannot be resolved is refused with the reason" do
    create_manifest(content("repository" => "ghcr.io/sansa/missing", "tag" => "v9"))
    assert_response :unprocessable_entity
    assert_equal "image_not_resolved", body["error"]
    assert_match "ghcr.io/sansa/missing:v9", body["details"].first
  end

  test "a deployment is handed to the target machine's agent with the login it needs, once" do
    manifest = accepted_manifest
    post api_project_manifest_deployments_path(@project.public_id, manifest.id), headers: auth, as: :json
    assert_response :created
    assert_equal "pending", body.dig("deployment", "state")
    refute_includes response.body, "ghp_secret"

    deployments = heartbeat["deployments"]
    assert_equal 1, deployments.size
    d = deployments.first
    assert_equal [ { "registry" => "ghcr.io", "username" => "sansa", "token" => "ghp_secret" } ], d["logins"]
    services = d.dig("compose", "services")
    assert_equal "ghcr.io/sansa/petclinic-rest@#{APP_DIGEST}", services.dig("app", "image")
    assert_equal [ "9966:9966" ], services.dig("app", "ports")
    assert_equal [ "db" ], services.dig("app", "depends_on")
    assert_equal "docker.io/library/postgres@#{DB_DIGEST}", services.dig("db", "image")
    assert_equal "service:db", services.dig("db-latency", "network_mode")
    assert_match "netem delay 1ms", services.dig("db-latency", "command").first
    assert_equal "http", d.dig("readiness", "kind")
    refute Experiments::Deployment.last.spec.to_json.include?("ghp_secret"), "the stored spec holds no token"

    assert_empty heartbeat["deployments"], "handed over once"
  end

  test "the agent reports a deployment ready; a finished deployment takes no more reports" do
    manifest = accepted_manifest
    deployment = DeploymentRunner.start!(manifest)
    id = heartbeat["deployments"].first["id"]
    post api_agent_device_deployment_path(id), params: { state: "ready", report: { "app" => { "image" => "x", "state" => "running" } } },
      headers: { "Authorization" => "Bearer #{@device_token}" }, as: :json
    assert_response :ok
    assert_equal "ready", deployment.reload.state
    assert_equal "running", deployment.report.dig("app", "state")
    assert_equal deployment, DeploymentRunner.wait!(deployment)

    post api_agent_device_deployment_path(id), params: { state: "failed" }, headers: { "Authorization" => "Bearer #{@device_token}" }, as: :json
    assert_response :conflict
  end

  test "another machine's token cannot report on the deployment" do
    manifest = accepted_manifest
    deployment = DeploymentRunner.start!(manifest)
    other = Resources::Host.create!(resource_id: "reg:host/other", role: "target", state: "available")
    _, other_token = Resources::HostToken.issue!(host: other, name: "o")
    post api_agent_device_deployment_path(deployment.public_id), params: { state: "ready" },
      headers: { "Authorization" => "Bearer #{other_token}" }, as: :json
    assert_response :not_found
  end

  test "a deployment that fails, or is never picked up, stops the series with the reason" do
    manifest = accepted_manifest
    failed = DeploymentRunner.start!(manifest)
    failed.update!(state: "failed", error: "pull access denied")
    error = assert_raises(DeploymentRunner::Error) { DeploymentRunner.wait!(failed) }
    assert_match "pull access denied", error.message

    stale = DeploymentRunner.start!(manifest)
    error = assert_raises(DeploymentRunner::Error) { DeploymentRunner.wait!(stale, timeout: 0.seconds) }
    assert_match "never picked up by the machine", error.message
  end

  test "a machine without a device agent cannot be deployed to" do
    @host.tokens.each(&:revoke!)
    manifest = accepted_manifest
    post api_project_manifest_deployments_path(@project.public_id, manifest.id), headers: auth, as: :json
    assert_response :unprocessable_entity
    assert_match "has no device agent", body["detail"]
  end
end
