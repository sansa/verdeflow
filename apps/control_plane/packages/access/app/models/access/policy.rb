class Access::Policy
  ROLE_SCOPES = {
    "viewer" => %w[experiments:read artifacts:read],
    "researcher" => %w[experiments:read experiments:write artifacts:read],
    "project_maintainer" => %w[experiments:read experiments:write artifacts:read],
    "lab_operator" => %w[experiments:read artifacts:read]
  }.freeze

  def initialize(user, project)
    @user = user
    @project = project
  end

  def permits_scope?(scope)
    return false unless @user && @project
    return false if @user.disabled?
    return true if @user.system_admin? && PersonalAccessToken::SCOPES.include?(scope)

    ROLE_SCOPES.fetch(membership&.role, []).include?(scope)
  end

  def permits_any?(scopes)
    scopes.any? { |scope| permits_scope?(scope) }
  end

  def manage_members?
    return false if @user.nil? || @user.disabled?

    @user.system_admin? || membership&.role == "project_maintainer"
  end

  # The user's role in this project, or nil when not a member.
  def role
    membership&.role
  end

  # Changes any plan in the project, not only the user's own.
  def manage_experiments?
    return false if @user.nil? || @user.disabled?

    @user.system_admin? || membership&.role == "project_maintainer"
  end

  def operate_lab?
    @user&.lab_operator? && membership&.role == "lab_operator"
  end

  private
    def membership
      @membership ||= Membership.find_by(user: @user, project: @project)
    end
end
