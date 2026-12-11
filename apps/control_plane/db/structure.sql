SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: experiments_reject_accepted_manifest_mutation(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.experiments_reject_accepted_manifest_mutation() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
  IF OLD.state = 'accepted' THEN
    RAISE EXCEPTION 'accepted manifests are immutable';
  END IF;
  IF TG_OP = 'UPDATE' THEN
    RETURN NEW;
  END IF;
  RETURN OLD;
END;
$$;


SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: ar_internal_metadata; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.ar_internal_metadata (
    key character varying NOT NULL,
    value character varying,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL
);


--
-- Name: audit_events; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.audit_events (
    id bigint NOT NULL,
    actor_id bigint,
    project_id bigint,
    action character varying NOT NULL,
    outcome character varying NOT NULL,
    resource_type character varying,
    resource_id character varying,
    ip_address character varying,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT audit_events_outcome_valid CHECK (((outcome)::text = ANY ((ARRAY['allowed'::character varying, 'denied'::character varying])::text[])))
);


--
-- Name: audit_events_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.audit_events_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: audit_events_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.audit_events_id_seq OWNED BY public.audit_events.id;


--
-- Name: experiments_artifacts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.experiments_artifacts (
    id bigint NOT NULL,
    run_id bigint NOT NULL,
    public_id uuid DEFAULT gen_random_uuid() NOT NULL,
    kind character varying NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    attempt_id bigint,
    expected_bytes bigint NOT NULL,
    expected_sha256 character varying(64) NOT NULL,
    byte_size bigint,
    sha256 character varying(64),
    storage_key character varying NOT NULL,
    measurement_boundary character varying,
    state character varying DEFAULT 'pending'::character varying NOT NULL,
    sealed_at timestamp(6) without time zone,
    rejected_reason character varying,
    CONSTRAINT artifacts_digest_sha256 CHECK (((sha256 IS NULL) OR ((sha256)::text ~ '^[0-9a-f]{64}$'::text))),
    CONSTRAINT artifacts_expected_bytes_positive CHECK ((expected_bytes > 0)),
    CONSTRAINT artifacts_expected_digest_sha256 CHECK (((expected_sha256)::text ~ '^[0-9a-f]{64}$'::text)),
    CONSTRAINT artifacts_sealed_timestamp CHECK ((((state)::text = 'sealed'::text) = (sealed_at IS NOT NULL))),
    CONSTRAINT artifacts_state_valid CHECK (((state)::text = ANY ((ARRAY['pending'::character varying, 'sealed'::character varying, 'rejected'::character varying])::text[])))
);


--
-- Name: experiments_artifacts_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.experiments_artifacts_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: experiments_artifacts_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.experiments_artifacts_id_seq OWNED BY public.experiments_artifacts.id;


--
-- Name: experiments_attempts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.experiments_attempts (
    id bigint NOT NULL,
    run_id bigint NOT NULL,
    public_id uuid DEFAULT gen_random_uuid() NOT NULL,
    sequence integer NOT NULL,
    state character varying DEFAULT 'pending'::character varying NOT NULL,
    lock_version integer DEFAULT 0 NOT NULL,
    started_at timestamp(6) without time zone,
    finished_at timestamp(6) without time zone,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT attempts_sequence_positive CHECK ((sequence > 0)),
    CONSTRAINT attempts_state_valid CHECK (((state)::text = ANY ((ARRAY['pending'::character varying, 'running'::character varying, 'succeeded'::character varying, 'failed'::character varying, 'cancelled'::character varying])::text[]))),
    CONSTRAINT attempts_time_order CHECK (((finished_at IS NULL) OR (started_at IS NULL) OR (finished_at >= started_at)))
);


--
-- Name: experiments_attempts_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.experiments_attempts_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: experiments_attempts_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.experiments_attempts_id_seq OWNED BY public.experiments_attempts.id;


--
-- Name: experiments_container_images; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.experiments_container_images (
    id bigint NOT NULL,
    project_id bigint NOT NULL,
    registry_credential_id bigint,
    public_id uuid NOT NULL,
    name character varying NOT NULL,
    repository character varying NOT NULL,
    description text,
    created_by_id bigint,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL
);


--
-- Name: experiments_container_images_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.experiments_container_images_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: experiments_container_images_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.experiments_container_images_id_seq OWNED BY public.experiments_container_images.id;


--
-- Name: experiments_deployments; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.experiments_deployments (
    id bigint NOT NULL,
    manifest_id bigint NOT NULL,
    series_id bigint,
    public_id uuid NOT NULL,
    machine_identity character varying NOT NULL,
    state character varying DEFAULT 'pending'::character varying NOT NULL,
    spec jsonb DEFAULT '{}'::jsonb NOT NULL,
    report jsonb DEFAULT '{}'::jsonb NOT NULL,
    error text,
    requested_by_id bigint,
    claimed_at timestamp(6) without time zone,
    finished_at timestamp(6) without time zone,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT experiments_deployments_state_valid CHECK (((state)::text = ANY ((ARRAY['pending'::character varying, 'deploying'::character varying, 'ready'::character varying, 'failed'::character varying, 'expired'::character varying])::text[])))
);


--
-- Name: experiments_deployments_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.experiments_deployments_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: experiments_deployments_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.experiments_deployments_id_seq OWNED BY public.experiments_deployments.id;


--
-- Name: experiments_manifests; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.experiments_manifests (
    id bigint NOT NULL,
    plan_id bigint NOT NULL,
    revision integer NOT NULL,
    schema_version character varying NOT NULL,
    canonicalization character varying DEFAULT 'RFC8785'::character varying NOT NULL,
    content jsonb NOT NULL,
    content_sha256 character varying(64) NOT NULL,
    state character varying DEFAULT 'draft'::character varying NOT NULL,
    accepted_at timestamp(6) without time zone,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT manifests_acceptance_timestamp CHECK ((((state)::text = 'accepted'::text) = (accepted_at IS NOT NULL))),
    CONSTRAINT manifests_canonicalization_valid CHECK (((canonicalization)::text = 'RFC8785'::text)),
    CONSTRAINT manifests_content_object CHECK ((jsonb_typeof(content) = 'object'::text)),
    CONSTRAINT manifests_digest_sha256 CHECK (((content_sha256)::text ~ '^[0-9a-f]{64}$'::text)),
    CONSTRAINT manifests_revision_positive CHECK ((revision > 0)),
    CONSTRAINT manifests_state_valid CHECK (((state)::text = ANY ((ARRAY['draft'::character varying, 'accepted'::character varying])::text[])))
);


--
-- Name: experiments_manifests_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.experiments_manifests_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: experiments_manifests_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.experiments_manifests_id_seq OWNED BY public.experiments_manifests.id;


--
-- Name: experiments_participant_events; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.experiments_participant_events (
    id bigint NOT NULL,
    attempt_id bigint NOT NULL,
    role character varying NOT NULL,
    machine_identity character varying NOT NULL,
    operation character varying NOT NULL,
    command_id character varying,
    source_utc timestamp(6) without time zone,
    received_at timestamp(6) without time zone NOT NULL,
    rtt_s double precision,
    payload jsonb DEFAULT '{}'::jsonb NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT participant_events_role_valid CHECK (((role)::text = ANY ((ARRAY['target'::character varying, 'collector'::character varying, 'load_generator'::character varying, 'control'::character varying])::text[]))),
    CONSTRAINT participant_events_rtt_nonnegative CHECK (((rtt_s IS NULL) OR (rtt_s >= (0)::double precision)))
);


--
-- Name: experiments_participant_events_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.experiments_participant_events_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: experiments_participant_events_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.experiments_participant_events_id_seq OWNED BY public.experiments_participant_events.id;


--
-- Name: experiments_plans; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.experiments_plans (
    id bigint NOT NULL,
    title character varying NOT NULL,
    public_id uuid DEFAULT gen_random_uuid() NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    project_id bigint,
    created_by_id bigint,
    CONSTRAINT plans_title_present CHECK ((length(btrim((title)::text)) > 0))
);


--
-- Name: experiments_plans_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.experiments_plans_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: experiments_plans_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.experiments_plans_id_seq OWNED BY public.experiments_plans.id;


--
-- Name: experiments_registry_credentials; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.experiments_registry_credentials (
    id bigint NOT NULL,
    project_id bigint NOT NULL,
    public_id uuid NOT NULL,
    name character varying NOT NULL,
    registry character varying NOT NULL,
    username character varying NOT NULL,
    token text NOT NULL,
    created_by_id bigint,
    last_used_at timestamp(6) without time zone,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL
);


--
-- Name: experiments_registry_credentials_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.experiments_registry_credentials_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: experiments_registry_credentials_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.experiments_registry_credentials_id_seq OWNED BY public.experiments_registry_credentials.id;


--
-- Name: experiments_results; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.experiments_results (
    id bigint NOT NULL,
    run_id bigint NOT NULL,
    attempt_id bigint NOT NULL,
    artifact_id bigint,
    public_id uuid DEFAULT gen_random_uuid() NOT NULL,
    measurement_outcome character varying NOT NULL,
    measurement_class character varying NOT NULL,
    observable character varying,
    boundary character varying,
    gross_energy_j double precision,
    analysis_method character varying NOT NULL,
    analysis_version character varying NOT NULL,
    content_sha256 character varying(64) NOT NULL,
    document jsonb NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT results_class_valid CHECK (((measurement_class)::text = ANY ((ARRAY['hardware_measured'::character varying, 'software_estimated'::character varying, 'simulated'::character varying, 'imported'::character varying])::text[]))),
    CONSTRAINT results_digest_sha256 CHECK (((content_sha256)::text ~ '^[0-9a-f]{64}$'::text)),
    CONSTRAINT results_document_object CHECK ((jsonb_typeof(document) = 'object'::text)),
    CONSTRAINT results_failed_has_no_energy CHECK ((((measurement_outcome)::text = 'failed'::text) = (gross_energy_j IS NULL))),
    CONSTRAINT results_outcome_valid CHECK (((measurement_outcome)::text = ANY ((ARRAY['valid'::character varying, 'partial'::character varying, 'failed'::character varying])::text[])))
);


--
-- Name: experiments_results_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.experiments_results_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: experiments_results_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.experiments_results_id_seq OWNED BY public.experiments_results.id;


--
-- Name: experiments_runs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.experiments_runs (
    id bigint NOT NULL,
    manifest_id bigint NOT NULL,
    public_id uuid DEFAULT gen_random_uuid() NOT NULL,
    repetition_index integer NOT NULL,
    state character varying DEFAULT 'pending'::character varying NOT NULL,
    lock_version integer DEFAULT 0 NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    series_id bigint,
    series_position integer,
    condition character varying DEFAULT 'load'::character varying NOT NULL,
    baseline_run_id bigint,
    request_index integer,
    CONSTRAINT runs_condition_valid CHECK (((condition)::text = ANY ((ARRAY['load'::character varying, 'baseline'::character varying, 'prime'::character varying])::text[]))),
    CONSTRAINT runs_repetition_positive CHECK ((repetition_index > 0)),
    CONSTRAINT runs_request_index_nonnegative CHECK (((request_index IS NULL) OR (request_index >= 0))),
    CONSTRAINT runs_state_valid CHECK (((state)::text = ANY ((ARRAY['pending'::character varying, 'active'::character varying, 'finished'::character varying, 'failed'::character varying, 'cancelled'::character varying])::text[])))
);


--
-- Name: experiments_runs_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.experiments_runs_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: experiments_runs_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.experiments_runs_id_seq OWNED BY public.experiments_runs.id;


--
-- Name: experiments_series; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.experiments_series (
    id bigint NOT NULL,
    manifest_id bigint NOT NULL,
    public_id uuid DEFAULT gen_random_uuid() NOT NULL,
    state character varying DEFAULT 'pending'::character varying NOT NULL,
    repetitions integer NOT NULL,
    baseline boolean DEFAULT false NOT NULL,
    plan jsonb DEFAULT '[]'::jsonb NOT NULL,
    "position" integer DEFAULT 0 NOT NULL,
    created_by_id bigint,
    cancel_requested boolean DEFAULT false NOT NULL,
    error character varying,
    started_at timestamp(6) without time zone,
    finished_at timestamp(6) without time zone,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    name character varying NOT NULL,
    label character varying,
    CONSTRAINT series_label_format CHECK (((label)::text ~ '^[a-z0-9][a-z0-9._-]{0,39}$'::text)),
    CONSTRAINT series_name_length CHECK ((char_length((name)::text) <= 80)),
    CONSTRAINT series_repetitions_positive CHECK ((repetitions > 0)),
    CONSTRAINT series_state_valid CHECK (((state)::text = ANY ((ARRAY['queued'::character varying, 'pending'::character varying, 'running'::character varying, 'finished'::character varying, 'failed'::character varying, 'cancelled'::character varying])::text[])))
);


--
-- Name: experiments_series_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.experiments_series_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: experiments_series_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.experiments_series_id_seq OWNED BY public.experiments_series.id;


--
-- Name: invitations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.invitations (
    id bigint NOT NULL,
    project_id bigint NOT NULL,
    invited_by_id bigint NOT NULL,
    accepted_by_id bigint,
    public_id uuid DEFAULT gen_random_uuid() NOT NULL,
    email_address character varying NOT NULL,
    role character varying NOT NULL,
    token_digest character varying(64) NOT NULL,
    expires_at timestamp(6) without time zone NOT NULL,
    accepted_at timestamp(6) without time zone,
    revoked_at timestamp(6) without time zone,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT invitations_digest_sha256 CHECK (((token_digest)::text ~ '^[0-9a-f]{64}$'::text)),
    CONSTRAINT invitations_role_valid CHECK (((role)::text = ANY ((ARRAY['viewer'::character varying, 'researcher'::character varying, 'project_maintainer'::character varying])::text[]))),
    CONSTRAINT invitations_single_outcome CHECK ((NOT ((accepted_at IS NOT NULL) AND (revoked_at IS NOT NULL))))
);


--
-- Name: invitations_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.invitations_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: invitations_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.invitations_id_seq OWNED BY public.invitations.id;


--
-- Name: mail_settings; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.mail_settings (
    id bigint NOT NULL,
    singleton boolean DEFAULT true NOT NULL,
    smtp_address character varying NOT NULL,
    smtp_port integer DEFAULT 587 NOT NULL,
    enable_starttls boolean DEFAULT true NOT NULL,
    smtp_username character varying,
    smtp_password text,
    smtp_authentication character varying,
    smtp_domain character varying,
    from_address character varying NOT NULL,
    updated_by_id bigint,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT mail_settings_authentication_valid CHECK (((smtp_authentication IS NULL) OR ((smtp_authentication)::text = ANY ((ARRAY['plain'::character varying, 'login'::character varying, 'cram_md5'::character varying])::text[])))),
    CONSTRAINT mail_settings_port_range CHECK (((smtp_port >= 1) AND (smtp_port <= 65535))),
    CONSTRAINT mail_settings_single_row CHECK (singleton)
);


--
-- Name: mail_settings_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.mail_settings_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: mail_settings_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.mail_settings_id_seq OWNED BY public.mail_settings.id;


--
-- Name: memberships; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.memberships (
    id bigint NOT NULL,
    user_id bigint NOT NULL,
    project_id bigint NOT NULL,
    role character varying NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT memberships_role_valid CHECK (((role)::text = ANY ((ARRAY['viewer'::character varying, 'researcher'::character varying, 'project_maintainer'::character varying, 'lab_operator'::character varying])::text[])))
);


--
-- Name: memberships_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.memberships_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: memberships_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.memberships_id_seq OWNED BY public.memberships.id;


--
-- Name: personal_access_tokens; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.personal_access_tokens (
    id bigint NOT NULL,
    user_id bigint NOT NULL,
    project_id bigint NOT NULL,
    name character varying NOT NULL,
    public_id uuid DEFAULT gen_random_uuid() NOT NULL,
    token_digest character varying(64) NOT NULL,
    scopes jsonb DEFAULT '[]'::jsonb NOT NULL,
    expires_at timestamp(6) without time zone NOT NULL,
    revoked_at timestamp(6) without time zone,
    last_used_at timestamp(6) without time zone,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT personal_tokens_digest_valid CHECK (((token_digest)::text ~ '^[0-9a-f]{64}$'::text)),
    CONSTRAINT personal_tokens_name_present CHECK ((length(btrim((name)::text)) > 0)),
    CONSTRAINT personal_tokens_scopes_array CHECK ((jsonb_typeof(scopes) = 'array'::text))
);


--
-- Name: personal_access_tokens_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.personal_access_tokens_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: personal_access_tokens_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.personal_access_tokens_id_seq OWNED BY public.personal_access_tokens.id;


--
-- Name: projects; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.projects (
    id bigint NOT NULL,
    name character varying NOT NULL,
    public_id uuid DEFAULT gen_random_uuid() NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT projects_name_present CHECK ((length(btrim((name)::text)) > 0))
);


--
-- Name: projects_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.projects_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: projects_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.projects_id_seq OWNED BY public.projects.id;


--
-- Name: resources_agent_assignments; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.resources_agent_assignments (
    id bigint NOT NULL,
    host_id bigint NOT NULL,
    lease_id bigint NOT NULL,
    attempt_ref character varying NOT NULL,
    role character varying NOT NULL,
    resource_refs jsonb DEFAULT '[]'::jsonb NOT NULL,
    ready_timeout_s double precision NOT NULL,
    state character varying DEFAULT 'pending'::character varying NOT NULL,
    claimed_at timestamp(6) without time zone,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT resources_agent_assignments_role_valid CHECK (((role)::text = ANY ((ARRAY['target'::character varying, 'collector'::character varying, 'load_generator'::character varying])::text[]))),
    CONSTRAINT resources_agent_assignments_state_valid CHECK (((state)::text = ANY ((ARRAY['pending'::character varying, 'claimed'::character varying, 'expired'::character varying])::text[])))
);


--
-- Name: resources_agent_assignments_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.resources_agent_assignments_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: resources_agent_assignments_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.resources_agent_assignments_id_seq OWNED BY public.resources_agent_assignments.id;


--
-- Name: resources_attempt_grants; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.resources_attempt_grants (
    id bigint NOT NULL,
    lease_id bigint NOT NULL,
    machine_identity character varying NOT NULL,
    role character varying NOT NULL,
    attempt_ref character varying NOT NULL,
    resource_refs jsonb DEFAULT '[]'::jsonb NOT NULL,
    operations jsonb DEFAULT '[]'::jsonb NOT NULL,
    token_digest character varying NOT NULL,
    expires_at timestamp(6) without time zone NOT NULL,
    state character varying DEFAULT 'active'::character varying NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    last_seen_at timestamp(6) without time zone,
    CONSTRAINT resources_attempt_grants_operations_array CHECK ((jsonb_typeof(operations) = 'array'::text)),
    CONSTRAINT resources_attempt_grants_refs_array CHECK ((jsonb_typeof(resource_refs) = 'array'::text)),
    CONSTRAINT resources_attempt_grants_role_valid CHECK (((role)::text = ANY ((ARRAY['target'::character varying, 'load_generator'::character varying, 'collector'::character varying, 'control'::character varying])::text[]))),
    CONSTRAINT resources_attempt_grants_state_valid CHECK (((state)::text = ANY ((ARRAY['active'::character varying, 'revoked'::character varying])::text[])))
);


--
-- Name: resources_attempt_grants_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.resources_attempt_grants_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: resources_attempt_grants_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.resources_attempt_grants_id_seq OWNED BY public.resources_attempt_grants.id;


--
-- Name: resources_channel_revisions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.resources_channel_revisions (
    id bigint NOT NULL,
    channel_id bigint NOT NULL,
    version integer NOT NULL,
    capability jsonb NOT NULL,
    recorded_at timestamp(6) without time zone NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT resources_channel_revisions_capability_object CHECK ((jsonb_typeof(capability) = 'object'::text)),
    CONSTRAINT resources_channel_revisions_version_positive CHECK ((version > 0))
);


--
-- Name: resources_channel_revisions_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.resources_channel_revisions_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: resources_channel_revisions_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.resources_channel_revisions_id_seq OWNED BY public.resources_channel_revisions.id;


--
-- Name: resources_channels; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.resources_channels (
    id bigint NOT NULL,
    instrument_id bigint NOT NULL,
    resource_id character varying NOT NULL,
    capability jsonb NOT NULL,
    version integer DEFAULT 1 NOT NULL,
    state character varying DEFAULT 'planned'::character varying NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT resources_channels_capability_object CHECK ((jsonb_typeof(capability) = 'object'::text)),
    CONSTRAINT resources_channels_resource_id_format CHECK (((resource_id)::text ~ '^reg:channel/[A-Za-z0-9_-]+$'::text)),
    CONSTRAINT resources_channels_state_valid CHECK (((state)::text = ANY ((ARRAY['planned'::character varying, 'commissioning'::character varying, 'available'::character varying, 'maintenance'::character varying, 'quarantined'::character varying, 'retired'::character varying])::text[]))),
    CONSTRAINT resources_channels_version_positive CHECK ((version > 0))
);


--
-- Name: resources_channels_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.resources_channels_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: resources_channels_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.resources_channels_id_seq OWNED BY public.resources_channels.id;


--
-- Name: resources_host_tokens; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.resources_host_tokens (
    id bigint NOT NULL,
    host_id bigint NOT NULL,
    public_id uuid NOT NULL,
    name character varying NOT NULL,
    token_digest character varying NOT NULL,
    created_by_id bigint,
    last_used_at timestamp(6) without time zone,
    revoked_at timestamp(6) without time zone,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT resources_host_tokens_digest_format CHECK (((token_digest)::text ~ '^[0-9a-f]{64}$'::text))
);


--
-- Name: resources_host_tokens_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.resources_host_tokens_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: resources_host_tokens_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.resources_host_tokens_id_seq OWNED BY public.resources_host_tokens.id;


--
-- Name: resources_hosts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.resources_hosts (
    id bigint NOT NULL,
    resource_id character varying NOT NULL,
    role character varying NOT NULL,
    capabilities jsonb DEFAULT '{}'::jsonb NOT NULL,
    state character varying DEFAULT 'planned'::character varying NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    agent_last_seen_at timestamp(6) without time zone,
    agent_info jsonb DEFAULT '{}'::jsonb NOT NULL,
    inventory jsonb DEFAULT '{}'::jsonb NOT NULL,
    inventory_at timestamp(6) without time zone,
    inventory_requested_at timestamp(6) without time zone,
    CONSTRAINT resources_hosts_agent_info_object CHECK ((jsonb_typeof(agent_info) = 'object'::text)),
    CONSTRAINT resources_hosts_capabilities_object CHECK ((jsonb_typeof(capabilities) = 'object'::text)),
    CONSTRAINT resources_hosts_inventory_object CHECK ((jsonb_typeof(inventory) = 'object'::text)),
    CONSTRAINT resources_hosts_resource_id_format CHECK (((resource_id)::text ~ '^reg:host/[A-Za-z0-9_-]+$'::text)),
    CONSTRAINT resources_hosts_role_valid CHECK (((role)::text = ANY ((ARRAY['target'::character varying, 'load_generator'::character varying, 'collector'::character varying, 'control'::character varying, 'other'::character varying])::text[]))),
    CONSTRAINT resources_hosts_state_valid CHECK (((state)::text = ANY ((ARRAY['planned'::character varying, 'commissioning'::character varying, 'available'::character varying, 'maintenance'::character varying, 'quarantined'::character varying, 'retired'::character varying])::text[])))
);


--
-- Name: resources_hosts_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.resources_hosts_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: resources_hosts_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.resources_hosts_id_seq OWNED BY public.resources_hosts.id;


--
-- Name: resources_instruments; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.resources_instruments (
    id bigint NOT NULL,
    host_id bigint NOT NULL,
    resource_id character varying NOT NULL,
    model character varying NOT NULL,
    serial character varying,
    driver character varying,
    calibration jsonb,
    state character varying DEFAULT 'planned'::character varying NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    connection jsonb DEFAULT '{}'::jsonb NOT NULL,
    CONSTRAINT resources_instruments_connection_object CHECK ((jsonb_typeof(connection) = 'object'::text)),
    CONSTRAINT resources_instruments_resource_id_format CHECK (((resource_id)::text ~ '^reg:instrument/[A-Za-z0-9_-]+$'::text)),
    CONSTRAINT resources_instruments_state_valid CHECK (((state)::text = ANY ((ARRAY['planned'::character varying, 'commissioning'::character varying, 'available'::character varying, 'maintenance'::character varying, 'quarantined'::character varying, 'retired'::character varying])::text[])))
);


--
-- Name: resources_instruments_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.resources_instruments_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: resources_instruments_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.resources_instruments_id_seq OWNED BY public.resources_instruments.id;


--
-- Name: resources_leases; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.resources_leases (
    id bigint NOT NULL,
    reservation_id bigint NOT NULL,
    fencing_token integer NOT NULL,
    state character varying DEFAULT 'active'::character varying NOT NULL,
    expires_at timestamp(6) without time zone NOT NULL,
    heartbeat_at timestamp(6) without time zone,
    recovery_outcome character varying,
    recovered_at timestamp(6) without time zone,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT resources_leases_fencing_positive CHECK ((fencing_token > 0)),
    CONSTRAINT resources_leases_recovery_outcome_valid CHECK (((recovery_outcome IS NULL) OR ((recovery_outcome)::text = ANY ((ARRAY['released'::character varying, 'quarantined'::character varying])::text[])))),
    CONSTRAINT resources_leases_state_valid CHECK (((state)::text = ANY ((ARRAY['active'::character varying, 'expired'::character varying, 'released'::character varying])::text[])))
);


--
-- Name: resources_leases_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.resources_leases_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: resources_leases_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.resources_leases_id_seq OWNED BY public.resources_leases.id;


--
-- Name: resources_reservations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.resources_reservations (
    id bigint NOT NULL,
    public_id uuid DEFAULT gen_random_uuid() NOT NULL,
    state character varying DEFAULT 'active'::character varying NOT NULL,
    held_by character varying,
    project_id bigint,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT resources_reservations_state_valid CHECK (((state)::text = ANY ((ARRAY['active'::character varying, 'released'::character varying, 'quarantined'::character varying])::text[])))
);


--
-- Name: resources_reservations_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.resources_reservations_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: resources_reservations_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.resources_reservations_id_seq OWNED BY public.resources_reservations.id;


--
-- Name: resources_resource_claims; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.resources_resource_claims (
    id bigint NOT NULL,
    reservation_id bigint NOT NULL,
    resource_ref character varying NOT NULL,
    released_at timestamp(6) without time zone,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT resources_resource_claims_ref_format CHECK (((resource_ref)::text ~ '^reg:[a-z_]+/[A-Za-z0-9_-]+$'::text))
);


--
-- Name: resources_resource_claims_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.resources_resource_claims_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: resources_resource_claims_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.resources_resource_claims_id_seq OWNED BY public.resources_resource_claims.id;


--
-- Name: schema_migrations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.schema_migrations (
    version character varying NOT NULL
);


--
-- Name: sessions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.sessions (
    id bigint NOT NULL,
    user_id bigint NOT NULL,
    ip_address character varying,
    user_agent character varying,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL
);


--
-- Name: sessions_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.sessions_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: sessions_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.sessions_id_seq OWNED BY public.sessions.id;


--
-- Name: users; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.users (
    id bigint NOT NULL,
    email_address character varying NOT NULL,
    password_digest character varying NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    lab_operator boolean DEFAULT false NOT NULL,
    system_admin boolean DEFAULT false NOT NULL,
    disabled_at timestamp(6) without time zone
);


--
-- Name: users_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.users_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: users_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.users_id_seq OWNED BY public.users.id;


--
-- Name: audit_events id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.audit_events ALTER COLUMN id SET DEFAULT nextval('public.audit_events_id_seq'::regclass);


--
-- Name: experiments_artifacts id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_artifacts ALTER COLUMN id SET DEFAULT nextval('public.experiments_artifacts_id_seq'::regclass);


--
-- Name: experiments_attempts id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_attempts ALTER COLUMN id SET DEFAULT nextval('public.experiments_attempts_id_seq'::regclass);


--
-- Name: experiments_container_images id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_container_images ALTER COLUMN id SET DEFAULT nextval('public.experiments_container_images_id_seq'::regclass);


--
-- Name: experiments_deployments id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_deployments ALTER COLUMN id SET DEFAULT nextval('public.experiments_deployments_id_seq'::regclass);


--
-- Name: experiments_manifests id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_manifests ALTER COLUMN id SET DEFAULT nextval('public.experiments_manifests_id_seq'::regclass);


--
-- Name: experiments_participant_events id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_participant_events ALTER COLUMN id SET DEFAULT nextval('public.experiments_participant_events_id_seq'::regclass);


--
-- Name: experiments_plans id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_plans ALTER COLUMN id SET DEFAULT nextval('public.experiments_plans_id_seq'::regclass);


--
-- Name: experiments_registry_credentials id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_registry_credentials ALTER COLUMN id SET DEFAULT nextval('public.experiments_registry_credentials_id_seq'::regclass);


--
-- Name: experiments_results id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_results ALTER COLUMN id SET DEFAULT nextval('public.experiments_results_id_seq'::regclass);


--
-- Name: experiments_runs id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_runs ALTER COLUMN id SET DEFAULT nextval('public.experiments_runs_id_seq'::regclass);


--
-- Name: experiments_series id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_series ALTER COLUMN id SET DEFAULT nextval('public.experiments_series_id_seq'::regclass);


--
-- Name: invitations id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.invitations ALTER COLUMN id SET DEFAULT nextval('public.invitations_id_seq'::regclass);


--
-- Name: mail_settings id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.mail_settings ALTER COLUMN id SET DEFAULT nextval('public.mail_settings_id_seq'::regclass);


--
-- Name: memberships id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.memberships ALTER COLUMN id SET DEFAULT nextval('public.memberships_id_seq'::regclass);


--
-- Name: personal_access_tokens id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.personal_access_tokens ALTER COLUMN id SET DEFAULT nextval('public.personal_access_tokens_id_seq'::regclass);


--
-- Name: projects id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.projects ALTER COLUMN id SET DEFAULT nextval('public.projects_id_seq'::regclass);


--
-- Name: resources_agent_assignments id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.resources_agent_assignments ALTER COLUMN id SET DEFAULT nextval('public.resources_agent_assignments_id_seq'::regclass);


--
-- Name: resources_attempt_grants id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.resources_attempt_grants ALTER COLUMN id SET DEFAULT nextval('public.resources_attempt_grants_id_seq'::regclass);


--
-- Name: resources_channel_revisions id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.resources_channel_revisions ALTER COLUMN id SET DEFAULT nextval('public.resources_channel_revisions_id_seq'::regclass);


--
-- Name: resources_channels id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.resources_channels ALTER COLUMN id SET DEFAULT nextval('public.resources_channels_id_seq'::regclass);


--
-- Name: resources_host_tokens id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.resources_host_tokens ALTER COLUMN id SET DEFAULT nextval('public.resources_host_tokens_id_seq'::regclass);


--
-- Name: resources_hosts id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.resources_hosts ALTER COLUMN id SET DEFAULT nextval('public.resources_hosts_id_seq'::regclass);


--
-- Name: resources_instruments id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.resources_instruments ALTER COLUMN id SET DEFAULT nextval('public.resources_instruments_id_seq'::regclass);


--
-- Name: resources_leases id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.resources_leases ALTER COLUMN id SET DEFAULT nextval('public.resources_leases_id_seq'::regclass);


--
-- Name: resources_reservations id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.resources_reservations ALTER COLUMN id SET DEFAULT nextval('public.resources_reservations_id_seq'::regclass);


--
-- Name: resources_resource_claims id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.resources_resource_claims ALTER COLUMN id SET DEFAULT nextval('public.resources_resource_claims_id_seq'::regclass);


--
-- Name: sessions id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sessions ALTER COLUMN id SET DEFAULT nextval('public.sessions_id_seq'::regclass);


--
-- Name: users id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.users ALTER COLUMN id SET DEFAULT nextval('public.users_id_seq'::regclass);


--
-- Name: ar_internal_metadata ar_internal_metadata_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ar_internal_metadata
    ADD CONSTRAINT ar_internal_metadata_pkey PRIMARY KEY (key);


--
-- Name: audit_events audit_events_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.audit_events
    ADD CONSTRAINT audit_events_pkey PRIMARY KEY (id);


--
-- Name: experiments_artifacts experiments_artifacts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_artifacts
    ADD CONSTRAINT experiments_artifacts_pkey PRIMARY KEY (id);


--
-- Name: experiments_attempts experiments_attempts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_attempts
    ADD CONSTRAINT experiments_attempts_pkey PRIMARY KEY (id);


--
-- Name: experiments_container_images experiments_container_images_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_container_images
    ADD CONSTRAINT experiments_container_images_pkey PRIMARY KEY (id);


--
-- Name: experiments_deployments experiments_deployments_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_deployments
    ADD CONSTRAINT experiments_deployments_pkey PRIMARY KEY (id);


--
-- Name: experiments_manifests experiments_manifests_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_manifests
    ADD CONSTRAINT experiments_manifests_pkey PRIMARY KEY (id);


--
-- Name: experiments_participant_events experiments_participant_events_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_participant_events
    ADD CONSTRAINT experiments_participant_events_pkey PRIMARY KEY (id);


--
-- Name: experiments_plans experiments_plans_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_plans
    ADD CONSTRAINT experiments_plans_pkey PRIMARY KEY (id);


--
-- Name: experiments_registry_credentials experiments_registry_credentials_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_registry_credentials
    ADD CONSTRAINT experiments_registry_credentials_pkey PRIMARY KEY (id);


--
-- Name: experiments_results experiments_results_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_results
    ADD CONSTRAINT experiments_results_pkey PRIMARY KEY (id);


--
-- Name: experiments_runs experiments_runs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_runs
    ADD CONSTRAINT experiments_runs_pkey PRIMARY KEY (id);


--
-- Name: experiments_series experiments_series_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_series
    ADD CONSTRAINT experiments_series_pkey PRIMARY KEY (id);


--
-- Name: invitations invitations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.invitations
    ADD CONSTRAINT invitations_pkey PRIMARY KEY (id);


--
-- Name: mail_settings mail_settings_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.mail_settings
    ADD CONSTRAINT mail_settings_pkey PRIMARY KEY (id);


--
-- Name: memberships memberships_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.memberships
    ADD CONSTRAINT memberships_pkey PRIMARY KEY (id);


--
-- Name: personal_access_tokens personal_access_tokens_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.personal_access_tokens
    ADD CONSTRAINT personal_access_tokens_pkey PRIMARY KEY (id);


--
-- Name: projects projects_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.projects
    ADD CONSTRAINT projects_pkey PRIMARY KEY (id);


--
-- Name: resources_agent_assignments resources_agent_assignments_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.resources_agent_assignments
    ADD CONSTRAINT resources_agent_assignments_pkey PRIMARY KEY (id);


--
-- Name: resources_attempt_grants resources_attempt_grants_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.resources_attempt_grants
    ADD CONSTRAINT resources_attempt_grants_pkey PRIMARY KEY (id);


--
-- Name: resources_channel_revisions resources_channel_revisions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.resources_channel_revisions
    ADD CONSTRAINT resources_channel_revisions_pkey PRIMARY KEY (id);


--
-- Name: resources_channels resources_channels_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.resources_channels
    ADD CONSTRAINT resources_channels_pkey PRIMARY KEY (id);


--
-- Name: resources_host_tokens resources_host_tokens_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.resources_host_tokens
    ADD CONSTRAINT resources_host_tokens_pkey PRIMARY KEY (id);


--
-- Name: resources_hosts resources_hosts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.resources_hosts
    ADD CONSTRAINT resources_hosts_pkey PRIMARY KEY (id);


--
-- Name: resources_instruments resources_instruments_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.resources_instruments
    ADD CONSTRAINT resources_instruments_pkey PRIMARY KEY (id);


--
-- Name: resources_leases resources_leases_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.resources_leases
    ADD CONSTRAINT resources_leases_pkey PRIMARY KEY (id);


--
-- Name: resources_reservations resources_reservations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.resources_reservations
    ADD CONSTRAINT resources_reservations_pkey PRIMARY KEY (id);


--
-- Name: resources_resource_claims resources_resource_claims_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.resources_resource_claims
    ADD CONSTRAINT resources_resource_claims_pkey PRIMARY KEY (id);


--
-- Name: schema_migrations schema_migrations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.schema_migrations
    ADD CONSTRAINT schema_migrations_pkey PRIMARY KEY (version);


--
-- Name: sessions sessions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sessions
    ADD CONSTRAINT sessions_pkey PRIMARY KEY (id);


--
-- Name: users users_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_pkey PRIMARY KEY (id);


--
-- Name: idx_on_attempt_id_received_at_0c338336ce; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_on_attempt_id_received_at_0c338336ce ON public.experiments_participant_events USING btree (attempt_id, received_at);


--
-- Name: idx_on_project_id_repository_5019682bcf; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_on_project_id_repository_5019682bcf ON public.experiments_container_images USING btree (project_id, repository);


--
-- Name: index_active_resource_claims_on_ref; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_active_resource_claims_on_ref ON public.resources_resource_claims USING btree (resource_ref) WHERE (released_at IS NULL);


--
-- Name: index_audit_events_on_actor_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_audit_events_on_actor_id ON public.audit_events USING btree (actor_id);


--
-- Name: index_audit_events_on_project_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_audit_events_on_project_id ON public.audit_events USING btree (project_id);


--
-- Name: index_audit_events_on_project_id_and_created_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_audit_events_on_project_id_and_created_at ON public.audit_events USING btree (project_id, created_at);


--
-- Name: index_experiments_artifacts_on_attempt_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_experiments_artifacts_on_attempt_id ON public.experiments_artifacts USING btree (attempt_id);


--
-- Name: index_experiments_artifacts_on_public_id; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_experiments_artifacts_on_public_id ON public.experiments_artifacts USING btree (public_id);


--
-- Name: index_experiments_artifacts_on_run_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_experiments_artifacts_on_run_id ON public.experiments_artifacts USING btree (run_id);


--
-- Name: index_experiments_artifacts_on_storage_key; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_experiments_artifacts_on_storage_key ON public.experiments_artifacts USING btree (storage_key);


--
-- Name: index_experiments_attempts_on_public_id; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_experiments_attempts_on_public_id ON public.experiments_attempts USING btree (public_id);


--
-- Name: index_experiments_attempts_on_run_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_experiments_attempts_on_run_id ON public.experiments_attempts USING btree (run_id);


--
-- Name: index_experiments_attempts_on_run_id_and_sequence; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_experiments_attempts_on_run_id_and_sequence ON public.experiments_attempts USING btree (run_id, sequence);


--
-- Name: index_experiments_container_images_on_project_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_experiments_container_images_on_project_id ON public.experiments_container_images USING btree (project_id);


--
-- Name: index_experiments_container_images_on_public_id; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_experiments_container_images_on_public_id ON public.experiments_container_images USING btree (public_id);


--
-- Name: index_experiments_container_images_on_registry_credential_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_experiments_container_images_on_registry_credential_id ON public.experiments_container_images USING btree (registry_credential_id);


--
-- Name: index_experiments_deployments_on_machine_identity_and_state; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_experiments_deployments_on_machine_identity_and_state ON public.experiments_deployments USING btree (machine_identity, state);


--
-- Name: index_experiments_deployments_on_manifest_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_experiments_deployments_on_manifest_id ON public.experiments_deployments USING btree (manifest_id);


--
-- Name: index_experiments_deployments_on_public_id; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_experiments_deployments_on_public_id ON public.experiments_deployments USING btree (public_id);


--
-- Name: index_experiments_deployments_on_series_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_experiments_deployments_on_series_id ON public.experiments_deployments USING btree (series_id);


--
-- Name: index_experiments_manifests_on_plan_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_experiments_manifests_on_plan_id ON public.experiments_manifests USING btree (plan_id);


--
-- Name: index_experiments_manifests_on_plan_id_and_revision; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_experiments_manifests_on_plan_id_and_revision ON public.experiments_manifests USING btree (plan_id, revision);


--
-- Name: index_experiments_participant_events_on_attempt_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_experiments_participant_events_on_attempt_id ON public.experiments_participant_events USING btree (attempt_id);


--
-- Name: index_experiments_plans_on_created_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_experiments_plans_on_created_by_id ON public.experiments_plans USING btree (created_by_id);


--
-- Name: index_experiments_plans_on_project_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_experiments_plans_on_project_id ON public.experiments_plans USING btree (project_id);


--
-- Name: index_experiments_plans_on_public_id; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_experiments_plans_on_public_id ON public.experiments_plans USING btree (public_id);


--
-- Name: index_experiments_registry_credentials_on_project_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_experiments_registry_credentials_on_project_id ON public.experiments_registry_credentials USING btree (project_id);


--
-- Name: index_experiments_registry_credentials_on_project_id_and_name; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_experiments_registry_credentials_on_project_id_and_name ON public.experiments_registry_credentials USING btree (project_id, name);


--
-- Name: index_experiments_registry_credentials_on_public_id; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_experiments_registry_credentials_on_public_id ON public.experiments_registry_credentials USING btree (public_id);


--
-- Name: index_experiments_results_on_artifact_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_experiments_results_on_artifact_id ON public.experiments_results USING btree (artifact_id);


--
-- Name: index_experiments_results_on_attempt_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_experiments_results_on_attempt_id ON public.experiments_results USING btree (attempt_id);


--
-- Name: index_experiments_results_on_public_id; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_experiments_results_on_public_id ON public.experiments_results USING btree (public_id);


--
-- Name: index_experiments_results_on_run_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_experiments_results_on_run_id ON public.experiments_results USING btree (run_id);


--
-- Name: index_experiments_runs_on_baseline_run_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_experiments_runs_on_baseline_run_id ON public.experiments_runs USING btree (baseline_run_id);


--
-- Name: index_experiments_runs_on_manifest_and_repetition; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_experiments_runs_on_manifest_and_repetition ON public.experiments_runs USING btree (manifest_id, repetition_index);


--
-- Name: index_experiments_runs_on_manifest_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_experiments_runs_on_manifest_id ON public.experiments_runs USING btree (manifest_id);


--
-- Name: index_experiments_runs_on_public_id; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_experiments_runs_on_public_id ON public.experiments_runs USING btree (public_id);


--
-- Name: index_experiments_runs_on_series_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_experiments_runs_on_series_id ON public.experiments_runs USING btree (series_id);


--
-- Name: index_experiments_series_on_label; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_experiments_series_on_label ON public.experiments_series USING btree (label);


--
-- Name: index_experiments_series_on_manifest_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_experiments_series_on_manifest_id ON public.experiments_series USING btree (manifest_id);


--
-- Name: index_experiments_series_on_public_id; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_experiments_series_on_public_id ON public.experiments_series USING btree (public_id);


--
-- Name: index_invitations_on_accepted_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_invitations_on_accepted_by_id ON public.invitations USING btree (accepted_by_id);


--
-- Name: index_invitations_on_invited_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_invitations_on_invited_by_id ON public.invitations USING btree (invited_by_id);


--
-- Name: index_invitations_on_project_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_invitations_on_project_id ON public.invitations USING btree (project_id);


--
-- Name: index_invitations_on_public_id; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_invitations_on_public_id ON public.invitations USING btree (public_id);


--
-- Name: index_invitations_on_token_digest; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_invitations_on_token_digest ON public.invitations USING btree (token_digest);


--
-- Name: index_invitations_open_per_project_email; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_invitations_open_per_project_email ON public.invitations USING btree (project_id, email_address) WHERE ((accepted_at IS NULL) AND (revoked_at IS NULL));


--
-- Name: index_mail_settings_on_singleton; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_mail_settings_on_singleton ON public.mail_settings USING btree (singleton);


--
-- Name: index_mail_settings_on_updated_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_mail_settings_on_updated_by_id ON public.mail_settings USING btree (updated_by_id);


--
-- Name: index_memberships_on_project_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_memberships_on_project_id ON public.memberships USING btree (project_id);


--
-- Name: index_memberships_on_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_memberships_on_user_id ON public.memberships USING btree (user_id);


--
-- Name: index_memberships_on_user_id_and_project_id; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_memberships_on_user_id_and_project_id ON public.memberships USING btree (user_id, project_id);


--
-- Name: index_participant_events_on_command; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_participant_events_on_command ON public.experiments_participant_events USING btree (attempt_id, role, command_id) WHERE (command_id IS NOT NULL);


--
-- Name: index_personal_access_tokens_on_project_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_personal_access_tokens_on_project_id ON public.personal_access_tokens USING btree (project_id);


--
-- Name: index_personal_access_tokens_on_public_id; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_personal_access_tokens_on_public_id ON public.personal_access_tokens USING btree (public_id);


--
-- Name: index_personal_access_tokens_on_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_personal_access_tokens_on_user_id ON public.personal_access_tokens USING btree (user_id);


--
-- Name: index_projects_on_public_id; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_projects_on_public_id ON public.projects USING btree (public_id);


--
-- Name: index_resources_agent_assignments_on_attempt_ref_and_role; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_resources_agent_assignments_on_attempt_ref_and_role ON public.resources_agent_assignments USING btree (attempt_ref, role);


--
-- Name: index_resources_agent_assignments_on_host_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_resources_agent_assignments_on_host_id ON public.resources_agent_assignments USING btree (host_id);


--
-- Name: index_resources_agent_assignments_on_host_id_and_state; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_resources_agent_assignments_on_host_id_and_state ON public.resources_agent_assignments USING btree (host_id, state);


--
-- Name: index_resources_agent_assignments_on_lease_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_resources_agent_assignments_on_lease_id ON public.resources_agent_assignments USING btree (lease_id);


--
-- Name: index_resources_attempt_grants_on_lease_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_resources_attempt_grants_on_lease_id ON public.resources_attempt_grants USING btree (lease_id);


--
-- Name: index_resources_attempt_grants_on_token_digest; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_resources_attempt_grants_on_token_digest ON public.resources_attempt_grants USING btree (token_digest);


--
-- Name: index_resources_channel_revisions_on_channel_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_resources_channel_revisions_on_channel_id ON public.resources_channel_revisions USING btree (channel_id);


--
-- Name: index_resources_channel_revisions_on_channel_id_and_version; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_resources_channel_revisions_on_channel_id_and_version ON public.resources_channel_revisions USING btree (channel_id, version);


--
-- Name: index_resources_channels_on_instrument_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_resources_channels_on_instrument_id ON public.resources_channels USING btree (instrument_id);


--
-- Name: index_resources_channels_on_resource_id; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_resources_channels_on_resource_id ON public.resources_channels USING btree (resource_id);


--
-- Name: index_resources_host_tokens_on_host_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_resources_host_tokens_on_host_id ON public.resources_host_tokens USING btree (host_id);


--
-- Name: index_resources_host_tokens_on_public_id; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_resources_host_tokens_on_public_id ON public.resources_host_tokens USING btree (public_id);


--
-- Name: index_resources_host_tokens_on_token_digest; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_resources_host_tokens_on_token_digest ON public.resources_host_tokens USING btree (token_digest);


--
-- Name: index_resources_hosts_on_resource_id; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_resources_hosts_on_resource_id ON public.resources_hosts USING btree (resource_id);


--
-- Name: index_resources_instruments_on_host_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_resources_instruments_on_host_id ON public.resources_instruments USING btree (host_id);


--
-- Name: index_resources_instruments_on_resource_id; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_resources_instruments_on_resource_id ON public.resources_instruments USING btree (resource_id);


--
-- Name: index_resources_leases_on_reservation_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_resources_leases_on_reservation_id ON public.resources_leases USING btree (reservation_id);


--
-- Name: index_resources_leases_on_reservation_id_and_fencing_token; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_resources_leases_on_reservation_id_and_fencing_token ON public.resources_leases USING btree (reservation_id, fencing_token);


--
-- Name: index_resources_reservations_on_project_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_resources_reservations_on_project_id ON public.resources_reservations USING btree (project_id);


--
-- Name: index_resources_reservations_on_public_id; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_resources_reservations_on_public_id ON public.resources_reservations USING btree (public_id);


--
-- Name: index_resources_resource_claims_on_reservation_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_resources_resource_claims_on_reservation_id ON public.resources_resource_claims USING btree (reservation_id);


--
-- Name: index_results_on_attempt_and_analysis_version; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_results_on_attempt_and_analysis_version ON public.experiments_results USING btree (attempt_id, analysis_method, analysis_version);


--
-- Name: index_series_one_active_per_manifest; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_series_one_active_per_manifest ON public.experiments_series USING btree (manifest_id) WHERE ((state)::text = ANY ((ARRAY['queued'::character varying, 'pending'::character varying, 'running'::character varying])::text[]));


--
-- Name: index_sessions_on_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_sessions_on_user_id ON public.sessions USING btree (user_id);


--
-- Name: index_users_on_email_address; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_users_on_email_address ON public.users USING btree (email_address);


--
-- Name: experiments_manifests experiments_accepted_manifest_immutable; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER experiments_accepted_manifest_immutable BEFORE DELETE OR UPDATE ON public.experiments_manifests FOR EACH ROW EXECUTE FUNCTION public.experiments_reject_accepted_manifest_mutation();


--
-- Name: resources_resource_claims fk_rails_03bc2085d9; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.resources_resource_claims
    ADD CONSTRAINT fk_rails_03bc2085d9 FOREIGN KEY (reservation_id) REFERENCES public.resources_reservations(id);


--
-- Name: personal_access_tokens fk_rails_08903b8f38; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.personal_access_tokens
    ADD CONSTRAINT fk_rails_08903b8f38 FOREIGN KEY (user_id) REFERENCES public.users(id);


--
-- Name: experiments_series fk_rails_0c038e487c; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_series
    ADD CONSTRAINT fk_rails_0c038e487c FOREIGN KEY (manifest_id) REFERENCES public.experiments_manifests(id);


--
-- Name: invitations fk_rails_0eadd567db; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.invitations
    ADD CONSTRAINT fk_rails_0eadd567db FOREIGN KEY (project_id) REFERENCES public.projects(id);


--
-- Name: personal_access_tokens fk_rails_1fbbab259d; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.personal_access_tokens
    ADD CONSTRAINT fk_rails_1fbbab259d FOREIGN KEY (project_id) REFERENCES public.projects(id);


--
-- Name: experiments_runs fk_rails_225c8af341; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_runs
    ADD CONSTRAINT fk_rails_225c8af341 FOREIGN KEY (series_id) REFERENCES public.experiments_series(id);


--
-- Name: experiments_registry_credentials fk_rails_2ce6c35ae0; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_registry_credentials
    ADD CONSTRAINT fk_rails_2ce6c35ae0 FOREIGN KEY (project_id) REFERENCES public.projects(id);


--
-- Name: resources_channel_revisions fk_rails_3938f353b2; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.resources_channel_revisions
    ADD CONSTRAINT fk_rails_3938f353b2 FOREIGN KEY (channel_id) REFERENCES public.resources_channels(id);


--
-- Name: resources_reservations fk_rails_3d77733db9; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.resources_reservations
    ADD CONSTRAINT fk_rails_3d77733db9 FOREIGN KEY (project_id) REFERENCES public.projects(id);


--
-- Name: invitations fk_rails_3d8c31759f; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.invitations
    ADD CONSTRAINT fk_rails_3d8c31759f FOREIGN KEY (accepted_by_id) REFERENCES public.users(id);


--
-- Name: resources_host_tokens fk_rails_4371a5f56f; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.resources_host_tokens
    ADD CONSTRAINT fk_rails_4371a5f56f FOREIGN KEY (host_id) REFERENCES public.resources_hosts(id);


--
-- Name: experiments_results fk_rails_4486bb5b3c; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_results
    ADD CONSTRAINT fk_rails_4486bb5b3c FOREIGN KEY (run_id) REFERENCES public.experiments_runs(id);


--
-- Name: experiments_manifests fk_rails_5849550ee6; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_manifests
    ADD CONSTRAINT fk_rails_5849550ee6 FOREIGN KEY (plan_id) REFERENCES public.experiments_plans(id);


--
-- Name: experiments_runs fk_rails_608e488f9b; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_runs
    ADD CONSTRAINT fk_rails_608e488f9b FOREIGN KEY (manifest_id) REFERENCES public.experiments_manifests(id);


--
-- Name: resources_attempt_grants fk_rails_64ebfcbdc8; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.resources_attempt_grants
    ADD CONSTRAINT fk_rails_64ebfcbdc8 FOREIGN KEY (lease_id) REFERENCES public.resources_leases(id);


--
-- Name: resources_leases fk_rails_65614f224a; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.resources_leases
    ADD CONSTRAINT fk_rails_65614f224a FOREIGN KEY (reservation_id) REFERENCES public.resources_reservations(id);


--
-- Name: sessions fk_rails_758836b4f0; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sessions
    ADD CONSTRAINT fk_rails_758836b4f0 FOREIGN KEY (user_id) REFERENCES public.users(id);


--
-- Name: experiments_container_images fk_rails_7596aa70da; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_container_images
    ADD CONSTRAINT fk_rails_7596aa70da FOREIGN KEY (project_id) REFERENCES public.projects(id);


--
-- Name: experiments_results fk_rails_7c922da426; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_results
    ADD CONSTRAINT fk_rails_7c922da426 FOREIGN KEY (artifact_id) REFERENCES public.experiments_artifacts(id);


--
-- Name: experiments_runs fk_rails_8896fe0ff1; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_runs
    ADD CONSTRAINT fk_rails_8896fe0ff1 FOREIGN KEY (baseline_run_id) REFERENCES public.experiments_runs(id);


--
-- Name: experiments_results fk_rails_8898c373a0; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_results
    ADD CONSTRAINT fk_rails_8898c373a0 FOREIGN KEY (attempt_id) REFERENCES public.experiments_attempts(id);


--
-- Name: experiments_plans fk_rails_92de41ae7e; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_plans
    ADD CONSTRAINT fk_rails_92de41ae7e FOREIGN KEY (project_id) REFERENCES public.projects(id);


--
-- Name: resources_agent_assignments fk_rails_9746d89992; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.resources_agent_assignments
    ADD CONSTRAINT fk_rails_9746d89992 FOREIGN KEY (host_id) REFERENCES public.resources_hosts(id);


--
-- Name: memberships fk_rails_99326fb65d; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.memberships
    ADD CONSTRAINT fk_rails_99326fb65d FOREIGN KEY (user_id) REFERENCES public.users(id);


--
-- Name: memberships fk_rails_9a720d61e2; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.memberships
    ADD CONSTRAINT fk_rails_9a720d61e2 FOREIGN KEY (project_id) REFERENCES public.projects(id);


--
-- Name: experiments_participant_events fk_rails_9e12a6a8d9; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_participant_events
    ADD CONSTRAINT fk_rails_9e12a6a8d9 FOREIGN KEY (attempt_id) REFERENCES public.experiments_attempts(id);


--
-- Name: experiments_artifacts fk_rails_a64bade71d; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_artifacts
    ADD CONSTRAINT fk_rails_a64bade71d FOREIGN KEY (attempt_id) REFERENCES public.experiments_attempts(id);


--
-- Name: resources_channels fk_rails_a797027345; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.resources_channels
    ADD CONSTRAINT fk_rails_a797027345 FOREIGN KEY (instrument_id) REFERENCES public.resources_instruments(id);


--
-- Name: experiments_container_images fk_rails_bba0b75c53; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_container_images
    ADD CONSTRAINT fk_rails_bba0b75c53 FOREIGN KEY (registry_credential_id) REFERENCES public.experiments_registry_credentials(id);


--
-- Name: experiments_deployments fk_rails_c31a00061f; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_deployments
    ADD CONSTRAINT fk_rails_c31a00061f FOREIGN KEY (series_id) REFERENCES public.experiments_series(id);


--
-- Name: resources_agent_assignments fk_rails_c69b0a8aa5; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.resources_agent_assignments
    ADD CONSTRAINT fk_rails_c69b0a8aa5 FOREIGN KEY (lease_id) REFERENCES public.resources_leases(id);


--
-- Name: resources_instruments fk_rails_d110331a43; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.resources_instruments
    ADD CONSTRAINT fk_rails_d110331a43 FOREIGN KEY (host_id) REFERENCES public.resources_hosts(id);


--
-- Name: invitations fk_rails_d799c974a1; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.invitations
    ADD CONSTRAINT fk_rails_d799c974a1 FOREIGN KEY (invited_by_id) REFERENCES public.users(id);


--
-- Name: experiments_attempts fk_rails_da04578d99; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_attempts
    ADD CONSTRAINT fk_rails_da04578d99 FOREIGN KEY (run_id) REFERENCES public.experiments_runs(id);


--
-- Name: audit_events fk_rails_dd1f3a471a; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.audit_events
    ADD CONSTRAINT fk_rails_dd1f3a471a FOREIGN KEY (actor_id) REFERENCES public.users(id);


--
-- Name: experiments_deployments fk_rails_e3caff4861; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_deployments
    ADD CONSTRAINT fk_rails_e3caff4861 FOREIGN KEY (manifest_id) REFERENCES public.experiments_manifests(id);


--
-- Name: experiments_plans fk_rails_e4af29160d; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_plans
    ADD CONSTRAINT fk_rails_e4af29160d FOREIGN KEY (created_by_id) REFERENCES public.users(id);


--
-- Name: experiments_artifacts fk_rails_e9fa8d8c63; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_artifacts
    ADD CONSTRAINT fk_rails_e9fa8d8c63 FOREIGN KEY (run_id) REFERENCES public.experiments_runs(id);


--
-- Name: audit_events fk_rails_f97ffa6043; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.audit_events
    ADD CONSTRAINT fk_rails_f97ffa6043 FOREIGN KEY (project_id) REFERENCES public.projects(id);


--
-- Name: mail_settings fk_rails_fb853f220a; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.mail_settings
    ADD CONSTRAINT fk_rails_fb853f220a FOREIGN KEY (updated_by_id) REFERENCES public.users(id);


--
-- PostgreSQL database dump complete
--

SET search_path TO "$user", public;

INSERT INTO "schema_migrations" (version) VALUES
('20261211160000'),
('20261209150000'),
('20261205090000'),
('20261204150000'),
('20261202150000'),
('20261202120000'),
('20261202090000'),
('20261201191529'),
('20261201183826'),
('20261201164440'),
('20261201163814'),
('20261201163008'),
('20261201163007'),
('20261201161701'),
('20261201132000'),
('20261201090011'),
('20261201090010'),
('20261201090009'),
('20261201090008'),
('20261201090007'),
('20261201090006'),
('20261201090005'),
('20261201090004'),
('20261201090003'),
('20261201090002'),
('20261201090001'),
('20261130155322'),
('20261130155319'),
('20261130155317'),
('20261130155314'),
('20261130155312'),
('20261130155309'),
('20261130155307'),
('20261130155142'),
('20261130155141'),
('20261130153632'),
('20261130153629'),
('20261130153627'),
('20261130153616');

