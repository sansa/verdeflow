require "test_helper"

# A project's registry logins and images (#65): the token is write-only and
# encrypted, only maintainers manage logins, and images resolve tags to digests.
class ContainerImagesTest < ActionDispatch::IntegrationTest
  PASSWORD = "a-very-long-secret".freeze

  setup do
    @maintainer = User.create!(email_address: "img-maint@example.test", password: PASSWORD)
    @researcher = User.create!(email_address: "img-res@example.test", password: PASSWORD)
    @project = Project.create!(name: "Image lab")
    Membership.create!(user: @maintainer, project: @project, role: "project_maintainer")
    Membership.create!(user: @researcher, project: @project, role: "researcher")
    RegistryClient.test_http = lambda do |_method, uri, headers|
      next [ 200, {}, { token: "t" }.to_json ] if uri.path == "/token"
      next [ 401, { "www-authenticate" => 'Bearer realm="https://ghcr.io/token",service="ghcr.io"' }, "" ] unless headers["Authorization"]
      uri.path.end_with?("/tags/list") ? [ 200, {}, { tags: %w[v1] }.to_json ] : [ 200, { "docker-content-digest" => "sha256:#{'d' * 64}" }, "" ]
    end
  end

  teardown { RegistryClient.test_http = nil }

  def body = JSON.parse(response.body)

  def login(user)
    get api_csrf_path
    @csrf = JSON.parse(response.body).fetch("csrf_token")
    post api_session_path, params: { email_address: user.email_address, password: PASSWORD }, headers: { "X-CSRF-Token" => @csrf }, as: :json
    assert_response :created
  end

  def send_json(method, path, params = {})
    public_send(method, path, params: params, headers: { "X-CSRF-Token" => @csrf }, as: :json)
  end

  test "a maintainer adds a login; its token is encrypted and never returned" do
    login(@maintainer)
    send_json(:post, api_project_registry_credentials_path(@project.public_id),
      name: "GitHub", registry: "https://GHCR.io/", username: "sansa", token: "ghp_supersecret")
    assert_response :created
    assert_equal "ghcr.io", body.dig("credential", "registry")
    refute_includes response.body, "ghp_supersecret"

    raw = Experiments::RegistryCredential.connection.select_value("SELECT token FROM experiments_registry_credentials")
    refute_includes raw, "ghp_supersecret", "stored encrypted"
    assert_equal "ghp_supersecret", Experiments::RegistryCredential.last.readable_token

    get api_project_registry_credentials_path(@project.public_id)
    refute_includes response.body, "ghp_supersecret"
    assert body["can_manage"]
  end

  test "a researcher cannot manage logins but adds images" do
    login(@researcher)
    send_json(:post, api_project_registry_credentials_path(@project.public_id), name: "x", registry: "ghcr.io", username: "u", token: "t")
    assert_response :forbidden

    send_json(:post, api_project_images_path(@project.public_id), name: "PetClinic", repository: "ghcr.io/sansa/petclinic-rest")
    assert_response :created
  end

  test "an image resolves a tag to a pinned digest with its login, and lists tags" do
    credential = Experiments::RegistryCredential.create!(project: @project, name: "GitHub", registry: "ghcr.io", username: "sansa", token: "t")
    image = Experiments::ContainerImage.create!(project: @project, name: "PetClinic", repository: "ghcr.io/sansa/petclinic-rest", registry_credential: credential)
    login(@researcher)
    get resolve_api_project_image_path(@project.public_id, image.public_id, tag: "v1")
    assert_response :ok
    assert_equal "ghcr.io/sansa/petclinic-rest@sha256:#{'d' * 64}", body["reference"]
    assert credential.reload.last_used_at

    get tags_api_project_image_path(@project.public_id, image.public_id)
    assert_equal %w[v1], body["tags"]
  end

  test "an image's login must be for its registry and project" do
    other = Experiments::RegistryCredential.create!(project: @project, name: "Hub", registry: "docker.io", username: "u", token: "t")
    login(@researcher)
    send_json(:post, api_project_images_path(@project.public_id), name: "App", repository: "ghcr.io/sansa/app", registry_credential_id: other.public_id)
    assert_response :unprocessable_entity
    assert_match "is for docker.io", body["details"].join
  end
end
