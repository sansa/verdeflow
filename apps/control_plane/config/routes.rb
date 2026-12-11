Rails.application.routes.draw do
  get "up" => "rails/health#show", as: :rails_health_check

  namespace :api do
    get :csrf, to: "csrf#show"
    resource :session, only: %i[show create destroy]
    resources :password_resets, only: %i[create]
    # The reset token travels in the body, never the URL path.
    post "password_reset/complete", to: "password_resets#complete", as: :password_reset_complete
    # The signed-in user's own account.
    get "account/sessions", to: "account#sessions", as: :account_sessions
    delete "account/sessions/:id", to: "account#end_session", as: :account_session
    patch "account/password", to: "account#update_password", as: :account_password
    # An invitee accepts before having an account; the secret travels in the body.
    post "invitation/lookup", to: "invitation_acceptances#show", as: :invitation_lookup
    post "invitation/accept", to: "invitation_acceptances#create", as: :invitation_accept
    resources :projects, only: %i[index show create] do
      resources :personal_access_tokens, only: %i[index create destroy], param: :token_id
      resources :memberships, only: %i[index create update destroy]
      resources :invitations, only: %i[index create destroy]
      # Container images the project runs, and the registry logins that pull them (#65).
      resources :registry_credentials, only: %i[index create update destroy], param: :credential_id
      resources :images, only: %i[index create update destroy], param: :image_id, controller: "container_images" do
        get :tags, on: :member
        get :resolve, on: :member
      end
      resources :plans, only: %i[index show create], param: :plan_id do
        get :runs, on: :member, to: "runs#plan_index"
        # A VerdeFlow-branded PDF report of the plan and its manifests.
        get :report, to: "reports#plan"
      end
      resources :manifests, only: %i[index show create update destroy], param: :manifest_id do
        post :accept, on: :member
        get :export, on: :member
        # A VerdeFlow-branded PDF report of the manifest.
        get :report, to: "reports#manifest"
        resources :runs, only: %i[index create], param: :run_id
        resources :series, only: %i[index create], param: :series_id
        # Deploy the manifest's target image on its machine (#65), and its deployment history.
        resources :deployments, only: %i[index create], param: :deployment_id
      end
      get "series/queue", to: "series#queue", as: :series_queue
      post "series/:series_id/cancel", to: "series#cancel", as: :series_cancel
      patch "series/:series_id", to: "series#update", as: :series_update
      resources :runs, only: %i[show update], param: :run_id do
        post :execute, on: :member
        get :agent_events, on: :member
        get :coordination, on: :member
        resources :artifacts, only: %i[index create], param: :artifact_id
        resources :results, only: %i[index create], param: :result_id
      end
      resources :artifacts, only: %i[show], param: :artifact_id do
        post :seal, on: :member
      end
      resources :results, only: %i[show], param: :result_id
    end

    # Installation administration (system admins).
    namespace :admin do
      resources :users, only: %i[index update]
      resource :mail_settings, only: %i[show update destroy] do
        post :test, action: :send_test
      end
    end

    # Lab-global instrument registry: read the commissioned device catalog; manage
    # it as a lab operator / system admin.
    namespace :registry do
      get :devices, to: "devices#index"
      resources :hosts, only: %i[create show], param: :slug do
        # Ask the host's device agent to report its inventory again.
        post :refresh, on: :member
        # Retire the machine: revoke its tokens, retire its instruments.
        post :decommission, on: :member
        # Add a source the agent detected (pi5_pmic, powerjoular, ...) as an instrument.
        post "sources/:kind", on: :member, to: "hosts#commission_source", as: :commission_source
        # Device-agent tokens (vf-agent --daemon): created once, revocable.
        resources :tokens, only: %i[create destroy], controller: "host_tokens"
      end
      resources :instruments, only: %i[create]
      resources :channels, only: %i[create] do
        post :transition, on: :collection
      end
    end

    # Agent-facing surface, authenticated by an attempt grant (not a human token).
    namespace :agent do
      post "attempts/:attempt_id/events", to: "events#create", as: :attempt_events
      get "attempts/:attempt_id/measurement_spec", to: "measurements#spec", as: :attempt_measurement_spec
      get "attempts/:attempt_id/load_spec", to: "load_specs#show", as: :attempt_load_spec
      post "attempts/:attempt_id/measurements", to: "measurements#create", as: :attempt_measurements
      post "device/heartbeat", to: "devices#heartbeat", as: :device_heartbeat
      post "device/deployments/:deployment_id", to: "devices#deployment_report", as: :device_deployment
    end
  end
end
