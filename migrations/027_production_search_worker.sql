-- Private derived search worker only; originals and legacy runtime unchanged.
BEGIN;
CREATE ROLE genesis_prod_search_worker NOLOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
CREATE ROLE genesis_prod_search_picker NOLOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
GRANT USAGE ON SCHEMA genesis TO genesis_prod_search_worker,genesis_prod_search_picker;
GRANT EXECUTE ON FUNCTION genesis.current_owner() TO genesis_prod_search_worker,genesis_prod_search_picker;
GRANT EXECUTE ON FUNCTION genesis.prod_lock_active_owner(uuid) TO genesis_prod_search_picker;
GRANT SELECT(owner_id,state) ON genesis.accounts TO genesis_prod_search_picker;
GRANT SELECT(owner_id,session_id,state,next_attempt_at) ON genesis.search_jobs TO genesis_prod_search_picker;
CREATE POLICY search_picker_active ON genesis.accounts FOR SELECT TO genesis_prod_search_picker USING(state='active');
CREATE POLICY search_picker_pending ON genesis.search_jobs FOR SELECT TO genesis_prod_search_picker USING(state='pending');
ALTER TABLE genesis.search_jobs ADD COLUMN rebuild_requested_at timestamptz CHECK(rebuild_requested_at IS NULL OR isfinite(rebuild_requested_at));
GRANT UPDATE(rebuild_requested_at) ON genesis.search_jobs TO genesis_app;
CREATE INDEX search_job_global_due_idx ON genesis.search_jobs(next_attempt_at,owner_id,session_id) WHERE state='pending';

-- Global scheduler cannot choose a caller-supplied owner or read manuscripts.
CREATE FUNCTION genesis.prod_next_search_owner() RETURNS uuid
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,genesis,pg_temp AS $$
 SELECT job.owner_id FROM genesis.search_jobs job
 JOIN genesis.accounts account ON account.owner_id=job.owner_id
 WHERE job.state='pending' AND account.state='active' AND job.next_attempt_at<=clock_timestamp()
 ORDER BY job.next_attempt_at,job.owner_id,job.session_id LIMIT 1
$$;
-- Scoped lock only, preserves the existing owner-before-job sequence.
CREATE FUNCTION genesis.prod_lock_search_owner() RETURNS boolean
LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,genesis,pg_temp AS $$
 SELECT COALESCE(genesis.prod_lock_active_owner(genesis.current_owner()),false)
$$;
GRANT CREATE ON SCHEMA genesis TO genesis_prod_search_picker;
ALTER FUNCTION genesis.prod_next_search_owner() OWNER TO genesis_prod_search_picker;
ALTER FUNCTION genesis.prod_lock_search_owner() OWNER TO genesis_prod_search_picker;
REVOKE CREATE ON SCHEMA genesis FROM genesis_prod_search_picker;
REVOKE ALL ON FUNCTION genesis.prod_next_search_owner(),genesis.prod_lock_search_owner() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION genesis.prod_next_search_owner(),genesis.prod_lock_search_owner() TO genesis_prod_search_worker;

CREATE POLICY search_worker_source ON genesis.originals FOR SELECT TO genesis_prod_search_worker
 USING(owner_id=genesis.current_owner());
GRANT SELECT(owner_id,session_id,original_utf8,original_sha256,utf16_units) ON genesis.originals TO genesis_prod_search_worker;
CREATE POLICY search_worker_jobs ON genesis.search_jobs TO genesis_prod_search_worker
 USING(owner_id=genesis.current_owner()) WITH CHECK(owner_id=genesis.current_owner());
GRANT SELECT(owner_id,session_id,state,attempts,next_attempt_at,last_error),
 UPDATE(state,attempts,next_attempt_at,last_error) ON genesis.search_jobs TO genesis_prod_search_worker;
CREATE POLICY search_worker_projection ON genesis.search_projection TO genesis_prod_search_worker
 USING(owner_id=genesis.current_owner()) WITH CHECK(owner_id=genesis.current_owner());
CREATE POLICY search_worker_chunks ON genesis.search_chunks TO genesis_prod_search_worker
 USING(owner_id=genesis.current_owner()) WITH CHECK(owner_id=genesis.current_owner());
GRANT SELECT,INSERT,DELETE ON genesis.search_projection,genesis.search_chunks TO genesis_prod_search_worker;
COMMIT;
