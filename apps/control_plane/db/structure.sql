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
-- Name: experiments_plans; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.experiments_plans (
    id bigint NOT NULL,
    title character varying NOT NULL,
    public_id uuid DEFAULT gen_random_uuid() NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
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
    CONSTRAINT runs_repetition_positive CHECK ((repetition_index > 0)),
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
-- Name: schema_migrations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.schema_migrations (
    version character varying NOT NULL
);


--
-- Name: experiments_attempts id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_attempts ALTER COLUMN id SET DEFAULT nextval('public.experiments_attempts_id_seq'::regclass);


--
-- Name: experiments_manifests id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_manifests ALTER COLUMN id SET DEFAULT nextval('public.experiments_manifests_id_seq'::regclass);


--
-- Name: experiments_plans id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_plans ALTER COLUMN id SET DEFAULT nextval('public.experiments_plans_id_seq'::regclass);


--
-- Name: experiments_runs id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_runs ALTER COLUMN id SET DEFAULT nextval('public.experiments_runs_id_seq'::regclass);


--
-- Name: ar_internal_metadata ar_internal_metadata_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ar_internal_metadata
    ADD CONSTRAINT ar_internal_metadata_pkey PRIMARY KEY (key);


--
-- Name: experiments_attempts experiments_attempts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_attempts
    ADD CONSTRAINT experiments_attempts_pkey PRIMARY KEY (id);


--
-- Name: experiments_manifests experiments_manifests_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_manifests
    ADD CONSTRAINT experiments_manifests_pkey PRIMARY KEY (id);


--
-- Name: experiments_plans experiments_plans_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_plans
    ADD CONSTRAINT experiments_plans_pkey PRIMARY KEY (id);


--
-- Name: experiments_runs experiments_runs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_runs
    ADD CONSTRAINT experiments_runs_pkey PRIMARY KEY (id);


--
-- Name: schema_migrations schema_migrations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.schema_migrations
    ADD CONSTRAINT schema_migrations_pkey PRIMARY KEY (version);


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
-- Name: index_experiments_manifests_on_plan_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_experiments_manifests_on_plan_id ON public.experiments_manifests USING btree (plan_id);


--
-- Name: index_experiments_manifests_on_plan_id_and_revision; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_experiments_manifests_on_plan_id_and_revision ON public.experiments_manifests USING btree (plan_id, revision);


--
-- Name: index_experiments_plans_on_public_id; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_experiments_plans_on_public_id ON public.experiments_plans USING btree (public_id);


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
-- Name: experiments_manifests experiments_accepted_manifest_immutable; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER experiments_accepted_manifest_immutable BEFORE DELETE OR UPDATE ON public.experiments_manifests FOR EACH ROW EXECUTE FUNCTION public.experiments_reject_accepted_manifest_mutation();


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
-- Name: experiments_attempts fk_rails_da04578d99; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.experiments_attempts
    ADD CONSTRAINT fk_rails_da04578d99 FOREIGN KEY (run_id) REFERENCES public.experiments_runs(id);


--
-- PostgreSQL database dump complete
--

SET search_path TO "$user", public;

INSERT INTO "schema_migrations" (version) VALUES
('20261130153632'),
('20261130153629'),
('20261130153627'),
('20261130153616');
