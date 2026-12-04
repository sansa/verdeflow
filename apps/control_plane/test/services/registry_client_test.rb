require "test_helper"

class RegistryClientTest < ActiveSupport::TestCase
  Ref = RegistryClient::Reference

  test "references parse to registry, path, and tag; a bare name is a Docker Hub image" do
    assert_equal [ "docker.io", "library/postgres", "16", nil ], Ref.parse("postgres:16").to_a
    assert_equal [ "ghcr.io", "sansa/petclinic-rest", "v1", nil ], Ref.parse("ghcr.io/sansa/petclinic-rest:v1").to_a
    assert_equal [ "localhost:5000", "app", "latest", nil ], Ref.parse("localhost:5000/app").to_a
    assert_equal "registry-1.docker.io", Ref.parse("mariadb:11").api_host
    pinned = Ref.parse("ghcr.io/sansa/app@sha256:#{'a' * 64}")
    assert_nil pinned.tag
    assert_equal "sha256:#{'a' * 64}", pinned.digest
  end

  # A fake registry: anonymous requests get a bearer challenge; the token
  # service accepts the right basic login; manifests answer with a digest.
  def fake_registry(user: "sansa", token: "ghp_secret", digest: "sha256:#{'b' * 64}")
    calls = []
    http = lambda do |method, uri, headers|
      calls << [ method, uri.to_s, headers ]
      if uri.path == "/token"
        ok = headers["Authorization"] == "Basic #{Base64.strict_encode64("#{user}:#{token}")}"
        next ok ? [ 200, {}, { token: "bearer-1" }.to_json ] : [ 401, {}, "" ]
      end
      next [ 401, { "www-authenticate" => 'Bearer realm="https://ghcr.io/token",service="ghcr.io",scope="repository:sansa/app:pull"' }, "" ] unless headers["Authorization"] == "Bearer bearer-1"
      next [ 200, { "docker-content-digest" => digest }, "" ] if uri.path.include?("/manifests/")
      next [ 200, {}, { tags: %w[v2 latest v1] }.to_json ] if uri.path.end_with?("/tags/list")

      [ 404, {}, "" ]
    end
    [ http, calls ]
  end

  def credential(token: "ghp_secret")
    Experiments::RegistryCredential.new(name: "gh", registry: "ghcr.io", username: "sansa", token: token)
  end

  test "a tag resolves to its digest through the bearer-token flow, with the project's login" do
    http, calls = fake_registry
    digest = RegistryClient.new(http: http).digest(Ref.parse("ghcr.io/sansa/app:v1"), credential)
    assert_equal "sha256:#{'b' * 64}", digest
    assert_equal %w[HEAD GET HEAD], calls.map(&:first)
    assert_includes calls[1][1], "scope=repository%3Asansa%2Fapp%3Apull"
    assert_includes calls.last[2]["Accept"], "application/vnd.oci.image.index.v1+json"
  end

  test "tags are listed, latest first" do
    http, = fake_registry
    assert_equal %w[latest v1 v2], RegistryClient.new(http: http).tags(Ref.parse("ghcr.io/sansa/app"), credential)
  end

  test "a wrong token or a missing login is refused clearly" do
    http, = fake_registry
    error = assert_raises(RegistryClient::Unauthorized) { RegistryClient.new(http: http).digest(Ref.parse("ghcr.io/sansa/app:v1"), credential(token: "nope")) }
    assert_match "refused the login gh", error.message
    assert_raises(RegistryClient::Unauthorized) { RegistryClient.new(http: http).digest(Ref.parse("ghcr.io/sansa/app:v1")) }
  end

  test "a pinned reference needs no lookup" do
    assert_equal "sha256:#{'c' * 64}", RegistryClient.new(http: ->(*) { flunk }).digest(Ref.parse("ghcr.io/x/y@sha256:#{'c' * 64}"))
  end
end
