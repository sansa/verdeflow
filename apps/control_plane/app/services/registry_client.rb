# A minimal OCI distribution (registry v2) client: list an image's tags and
# resolve a tag to its digest, with the registries' bearer-token flow (GitHub
# Container Registry, Docker Hub, and others that follow it). Logging in with
# a project's registry credential also checks that its token works.
#
#   RegistryClient.new.digest(RegistryClient::Reference.parse("ghcr.io/sansa/app:v1"), credential)
#   # => "sha256:…" (for a multi-arch image, the index digest: each machine pulls its own architecture)
require "net/http"

class RegistryClient
  class Error < StandardError; end
  class Unauthorized < Error; end
  class NotFound < Error; end

  TIMEOUT_S = 10
  MANIFEST_TYPES = [
    "application/vnd.oci.image.index.v1+json",
    "application/vnd.docker.distribution.manifest.list.v2+json",
    "application/vnd.oci.image.manifest.v1+json",
    "application/vnd.docker.distribution.manifest.v2+json"
  ].join(", ")

  # registry/path:tag or registry/path@sha256:…; a bare name is a Docker Hub
  # image (postgres:16 -> docker.io/library/postgres:16).
  Reference = Struct.new(:registry, :path, :tag, :digest) do
    def self.parse(text)
      ref = text.to_s.strip
      digest = nil
      ref, digest = ref.split("@", 2) if ref.include?("@")
      name, tag = ref, nil
      if (i = ref.rindex(":")) && !ref[i..].include?("/")
        name, tag = ref[0...i], ref[(i + 1)..]
      end
      first, rest = name.split("/", 2)
      if rest.nil? || !(first.include?(".") || first.include?(":") || first == "localhost")
        registry, path = "docker.io", (rest ? name : "library/#{name}")
      else
        registry, path = first, rest
      end
      raise ArgumentError, "not an image reference: #{text}" if path.blank?

      new(registry.downcase, path.downcase, tag || (digest ? nil : "latest"), digest)
    end

    def repository = "#{registry}/#{path}"
    def api_host = registry == "docker.io" ? "registry-1.docker.io" : registry
    def to_s = repository + (tag ? ":#{tag}" : "") + (digest ? "@#{digest}" : "")
    def pinned(digest) = "#{repository}@#{digest}"
  end

  # http: ->(method, uri, headers) -> [status, headers(lowercase keys), body];
  # tests pass a fake.
  # Tests set a fake transport here (minitest 6 has no stubbing).
  class << self
    attr_accessor :test_http
  end

  def initialize(http: self.class.test_http || method(:request))
    @http = http
  end

  def tags(ref, credential = nil)
    status, _, body = get(ref, "/v2/#{ref.path}/tags/list", credential)
    check!(status, ref)
    Array(JSON.parse(body)["tags"]).sort_by { |t| [ t == "latest" ? 0 : 1, t ] }
  end

  def digest(ref, credential = nil)
    return ref.digest if ref.digest

    status, headers, = get(ref, "/v2/#{ref.path}/manifests/#{ref.tag}", credential, method: "HEAD",
      extra: { "Accept" => MANIFEST_TYPES })
    check!(status, ref)
    headers["docker-content-digest"].presence || raise(Error, "#{ref} has no digest in the registry's answer")
  end

  private
    def get(ref, path, credential, method: "GET", extra: {})
      uri = URI("https://#{ref.api_host}#{path}")
      status, headers, body = @http.call(method, uri, extra)
      return [ status, headers, body ] unless status == 401

      token = bearer_token(headers["www-authenticate"], credential, ref)
      @http.call(method, uri, extra.merge("Authorization" => "Bearer #{token}"))
    end

    # Bearer realm="https://ghcr.io/token",service="ghcr.io",scope="repository:owner/app:pull"
    def bearer_token(challenge, credential, ref)
      params = challenge.to_s.scan(/(\w+)="([^"]*)"/).to_h
      raise Unauthorized, "#{ref.registry} asked for a login it does not describe" if params["realm"].blank?

      uri = URI(params["realm"])
      uri.query = URI.encode_www_form({ service: params["service"],
                                        scope: params["scope"] || "repository:#{ref.path}:pull" }.compact)
      headers = {}
      if credential
        secret = credential.readable_token or raise Unauthorized, "the token for #{credential.name} cannot be read; enter it again"
        headers["Authorization"] = "Basic #{Base64.strict_encode64("#{credential.username}:#{secret}")}"
      end
      status, _, body = @http.call("GET", uri, headers)
      raise Unauthorized, "#{ref.registry} refused the login#{credential ? " #{credential.name}" : ' (anonymous)'}" if [ 401, 403 ].include?(status)
      raise Error, "#{ref.registry} token service answered HTTP #{status}" unless status == 200

      doc = JSON.parse(body)
      doc["token"] || doc["access_token"] || raise(Error, "#{ref.registry} gave no token")
    end

    def check!(status, ref)
      return if status == 200
      raise NotFound, "#{ref} was not found (or the login cannot see it)" if status == 404
      raise Unauthorized, "#{ref.registry} refused access to #{ref.repository}" if [ 401, 403 ].include?(status)

      raise Error, "#{ref.registry} answered HTTP #{status}"
    end

    def request(method, uri, headers)
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = uri.scheme == "https"
      http.open_timeout = http.read_timeout = TIMEOUT_S
      klass = method == "HEAD" ? Net::HTTP::Head : Net::HTTP::Get
      response = http.request(klass.new(uri, headers))
      [ response.code.to_i, response.each_header.to_h, response.body.to_s ]
    rescue Net::OpenTimeout, Net::ReadTimeout, SocketError, SystemCallError, OpenSSL::SSL::SSLError => e
      raise Error, "#{uri.host} is unreachable: #{e.message}"
    end
end
