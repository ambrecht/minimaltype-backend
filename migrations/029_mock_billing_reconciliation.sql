-- Mock-only verified-result entitlement state; no provider integration,
-- public webhook, checkout, payment or real customer provisioning.
BEGIN;
CREATE TABLE genesis.prod_mock_billing_customers (
 customer_ref bytea PRIMARY KEY CHECK(octet_length(customer_ref)=32),
 owner_id uuid UNIQUE NOT NULL REFERENCES genesis.accounts(owner_id) ON DELETE CASCADE,
 applied_version bigint NOT NULL DEFAULT 0 CHECK(applied_version BETWEEN 0 AND 1000000000),
 expected_valid_until timestamptz NOT NULL CHECK(isfinite(expected_valid_until)),
 scope text NOT NULL DEFAULT 'synthetic-only' CHECK(scope='synthetic-only')
);
CREATE TABLE genesis.prod_mock_billing_events (
 event_id uuid PRIMARY KEY,
 customer_ref bytea NOT NULL REFERENCES genesis.prod_mock_billing_customers(customer_ref) ON DELETE CASCADE,
 version bigint NOT NULL CHECK(version BETWEEN 1 AND 1000000000),
 payload_sha256 bytea NOT NULL CHECK(octet_length(payload_sha256)=32),
 source text NOT NULL CHECK(source IN ('webhook','reconcile')),
 state text NOT NULL CHECK(state IN ('grant','revoke')),
 requested_valid_until timestamptz,
 result text NOT NULL CHECK(result IN ('applied','ignored')),
 committed_at timestamptz NOT NULL CHECK(isfinite(committed_at)),
 CHECK((state='grant')=(requested_valid_until IS NOT NULL)),
 CHECK(requested_valid_until IS NULL OR isfinite(requested_valid_until))
);
CREATE INDEX prod_mock_billing_events_customer_idx ON genesis.prod_mock_billing_events(customer_ref,event_id);
GRANT CREATE ON SCHEMA genesis TO genesis_prod_storage_owner;
ALTER TABLE genesis.prod_mock_billing_customers OWNER TO genesis_prod_storage_owner;
ALTER TABLE genesis.prod_mock_billing_events OWNER TO genesis_prod_storage_owner;
REVOKE CREATE ON SCHEMA genesis FROM genesis_prod_storage_owner;
REVOKE ALL ON genesis.prod_mock_billing_customers,genesis.prod_mock_billing_events FROM PUBLIC;

CREATE ROLE genesis_prod_mock_billing_writer NOLOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
CREATE ROLE genesis_prod_mock_billing_api NOLOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;
GRANT USAGE ON SCHEMA genesis TO genesis_prod_mock_billing_writer,genesis_prod_mock_billing_api;
GRANT SELECT(customer_ref,owner_id,applied_version,expected_valid_until,scope),
 UPDATE(applied_version,expected_valid_until) ON genesis.prod_mock_billing_customers TO genesis_prod_mock_billing_writer;
GRANT SELECT,INSERT ON genesis.prod_mock_billing_events TO genesis_prod_mock_billing_writer;
GRANT SELECT(owner_id,entitlement,valid_until),UPDATE(valid_until) ON genesis.entitlements TO genesis_prod_mock_billing_writer;
GRANT EXECUTE ON FUNCTION genesis.prod_lock_active_owner(uuid) TO genesis_prod_mock_billing_writer;
CREATE POLICY mock_billing_source_scope ON genesis.entitlements TO genesis_prod_mock_billing_writer
 USING(entitlement='cloud_sync' AND EXISTS(SELECT 1 FROM genesis.prod_mock_billing_customers c WHERE c.owner_id=entitlements.owner_id AND c.scope='synthetic-only'))
 WITH CHECK(entitlement='cloud_sync' AND EXISTS(SELECT 1 FROM genesis.prod_mock_billing_customers c WHERE c.owner_id=entitlements.owner_id AND c.scope='synthetic-only'));

-- Trusted *mock verifier result* only. The caller must verify raw-body
-- signature and freshness first. The durable mapping is operator-fixture
-- provisioned; raw event never supplies an owner or entitlement selector.
CREATE FUNCTION genesis.prod_apply_mock_billing(
 presented_customer bytea,presented_event uuid,presented_version bigint,payload_digest bytea,
 presented_source text,presented_state text,presented_deadline timestamptz
) RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,genesis,pg_temp AS $$
DECLARE
 selected_owner uuid;
 mapping record;
 prior_event record;
 observed_at timestamptz;
 current_deadline timestamptz;
 effective_deadline timestamptz;
 outcome text;
BEGIN
 IF presented_customer IS NULL OR octet_length(presented_customer)<>32 OR presented_event IS NULL
    OR presented_version IS NULL OR presented_version NOT BETWEEN 1 AND 1000000000
    OR payload_digest IS NULL OR octet_length(payload_digest)<>32
    OR presented_source IS NULL OR presented_source NOT IN ('webhook','reconcile')
    OR presented_state IS NULL OR presented_state NOT IN ('grant','revoke')
    OR ((presented_state='grant')<>(presented_deadline IS NOT NULL))
    OR (presented_deadline IS NOT NULL AND NOT isfinite(presented_deadline))
    OR current_setting('transaction_isolation') IS DISTINCT FROM 'read committed'
 THEN RETURN NULL; END IF;
 SELECT c.owner_id INTO selected_owner FROM genesis.prod_mock_billing_customers c
  WHERE c.customer_ref=presented_customer AND c.scope='synthetic-only';
 IF NOT FOUND THEN RETURN NULL; END IF;
 IF NOT genesis.prod_lock_active_owner(selected_owner) THEN RETURN NULL; END IF;
 SELECT c.applied_version,c.expected_valid_until INTO mapping FROM genesis.prod_mock_billing_customers c
  WHERE c.owner_id=selected_owner AND c.customer_ref=presented_customer AND c.scope='synthetic-only' FOR UPDATE;
 IF NOT FOUND THEN RETURN NULL; END IF;
 SELECT e.valid_until INTO current_deadline FROM genesis.entitlements e
  WHERE e.owner_id=selected_owner AND e.entitlement='cloud_sync' FOR UPDATE;
 -- No overwrite of an independent/manual entitlement or missing source.
 IF NOT FOUND OR current_deadline IS DISTINCT FROM mapping.expected_valid_until THEN RETURN NULL; END IF;
 observed_at:=clock_timestamp();
 IF presented_deadline IS NOT NULL AND (presented_deadline>observed_at+interval '31 days' OR presented_deadline<observed_at-interval '31 days')
 THEN RETURN NULL; END IF;
 SELECT e.customer_ref,e.version,e.payload_sha256,e.source,e.state,e.requested_valid_until INTO prior_event
  FROM genesis.prod_mock_billing_events e WHERE e.event_id=presented_event;
 IF FOUND THEN
   IF (prior_event.customer_ref,prior_event.version,prior_event.payload_sha256,prior_event.source,prior_event.state,prior_event.requested_valid_until)
      IS NOT DISTINCT FROM (presented_customer,presented_version,payload_digest,presented_source,presented_state,presented_deadline)
   THEN RETURN 'replayed'; ELSE RETURN NULL; END IF;
 END IF;
 IF presented_version=mapping.applied_version THEN RETURN NULL; END IF;
 IF (SELECT count(*) FROM (SELECT 1 FROM genesis.prod_mock_billing_events e WHERE e.customer_ref=presented_customer LIMIT 1000) bounded)>=1000
 THEN RETURN NULL; END IF;
 outcome:=CASE WHEN presented_version<mapping.applied_version THEN 'ignored' ELSE 'applied' END;
 INSERT INTO genesis.prod_mock_billing_events(event_id,customer_ref,version,payload_sha256,source,state,requested_valid_until,result,committed_at)
 VALUES(presented_event,presented_customer,presented_version,payload_digest,presented_source,presented_state,presented_deadline,outcome,observed_at)
 ON CONFLICT(event_id) DO NOTHING;
 IF NOT FOUND THEN
   -- Another owner may have won the global mock event ID. No state was
   -- changed before this insertion; never transfer entitlement authority.
   SELECT e.customer_ref,e.version,e.payload_sha256,e.source,e.state,e.requested_valid_until INTO prior_event
    FROM genesis.prod_mock_billing_events e WHERE e.event_id=presented_event;
   IF FOUND AND (prior_event.customer_ref,prior_event.version,prior_event.payload_sha256,prior_event.source,prior_event.state,prior_event.requested_valid_until)
      IS NOT DISTINCT FROM (presented_customer,presented_version,payload_digest,presented_source,presented_state,presented_deadline)
   THEN RETURN 'replayed'; ELSE RETURN NULL; END IF;
 END IF;
 IF outcome='applied' THEN
   effective_deadline:=CASE WHEN presented_state='grant' THEN presented_deadline ELSE LEAST(current_deadline,observed_at) END;
   UPDATE genesis.entitlements SET valid_until=effective_deadline
    WHERE owner_id=selected_owner AND entitlement='cloud_sync' AND valid_until=current_deadline;
   IF NOT FOUND THEN RAISE EXCEPTION 'mock entitlement scope changed'; END IF;
   UPDATE genesis.prod_mock_billing_customers SET applied_version=presented_version,expected_valid_until=effective_deadline
    WHERE owner_id=selected_owner AND customer_ref=presented_customer AND applied_version=mapping.applied_version;
   IF NOT FOUND THEN RAISE EXCEPTION 'mock subscription scope changed'; END IF;
 END IF;
 RETURN outcome;
END $$;
GRANT CREATE ON SCHEMA genesis TO genesis_prod_mock_billing_writer;
ALTER FUNCTION genesis.prod_apply_mock_billing(bytea,uuid,bigint,bytea,text,text,timestamptz) OWNER TO genesis_prod_mock_billing_writer;
REVOKE CREATE ON SCHEMA genesis FROM genesis_prod_mock_billing_writer;
REVOKE ALL ON FUNCTION genesis.prod_apply_mock_billing(bytea,uuid,bigint,bytea,text,text,timestamptz) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION genesis.prod_apply_mock_billing(bytea,uuid,bigint,bytea,text,text,timestamptz) TO genesis_prod_mock_billing_api;
COMMIT;
