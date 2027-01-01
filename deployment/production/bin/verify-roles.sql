-- Fail closed: exact direct memberships, no switching/admin, no legacy logins.
DO $$ BEGIN
    IF (SELECT count(*) FROM pg_roles WHERE rolname IN ('prod_stage_app','prod_stage_bearer','prod_stage_entry','prod_stage_search')
        AND rolcanlogin AND rolinherit AND NOT (rolsuper OR rolbypassrls OR rolcreaterole OR rolcreatedb OR rolreplication)) <> 4
    OR (SELECT count(*) FROM pg_roles WHERE rolname IN ('genesis_app','genesis_prod_context_api','genesis_prod_entry_api','genesis_prod_lifecycle_api','genesis_prod_bearer_api','genesis_prod_search_worker')
        AND NOT (rolcanlogin OR rolsuper OR rolbypassrls OR rolcreaterole OR rolcreatedb OR rolreplication)) <> 6
    OR EXISTS (SELECT 1 FROM pg_roles WHERE rolcanlogin AND rolname NOT IN ('prod_stage_admin','prod_stage_app','prod_stage_bearer','prod_stage_entry','prod_stage_search'))
    OR EXISTS (SELECT 1 FROM pg_auth_members m JOIN pg_roles u ON u.oid=m.member JOIN pg_roles g ON g.oid=m.roleid
        WHERE u.rolname IN ('prod_stage_app','prod_stage_bearer','prod_stage_entry','prod_stage_search')
          AND (m.admin_option OR NOT m.inherit_option OR m.set_option OR NOT ((u.rolname,g.rolname) IN
            (('prod_stage_app','genesis_app'),('prod_stage_app','genesis_prod_context_api'),('prod_stage_bearer','genesis_prod_bearer_api'),('prod_stage_entry','genesis_prod_entry_api'),('prod_stage_entry','genesis_prod_lifecycle_api'),('prod_stage_search','genesis_prod_search_worker')))))
    OR (SELECT count(*) FROM pg_auth_members m JOIN pg_roles u ON u.oid=m.member
        WHERE u.rolname IN ('prod_stage_app','prod_stage_bearer','prod_stage_entry','prod_stage_search')) <> 6
    OR EXISTS (SELECT 1 FROM pg_roles WHERE rolname LIKE 'mt_context_%')
    OR EXISTS (SELECT 1 FROM pg_auth_members m JOIN pg_roles u ON u.oid=m.member
        WHERE u.rolname IN ('genesis_app','genesis_prod_context_api','genesis_prod_entry_api','genesis_prod_lifecycle_api','genesis_prod_bearer_api','genesis_prod_search_worker'))
    OR EXISTS (SELECT 1 FROM pg_auth_members m JOIN pg_roles u ON u.oid=m.member OR u.oid=m.roleid
       WHERE u.rolname IN ('genesis_prod_mock_billing_api','genesis_prod_mock_billing_writer'))
    OR has_function_privilege('prod_stage_app','genesis.prod_apply_mock_billing(bytea,uuid,bigint,bytea,text,text,timestamptz)','EXECUTE')
    OR has_function_privilege('prod_stage_entry','genesis.prod_apply_mock_billing(bytea,uuid,bigint,bytea,text,text,timestamptz)','EXECUTE')
    OR has_function_privilege('prod_stage_bearer','genesis.prod_apply_mock_billing(bytea,uuid,bigint,bytea,text,text,timestamptz)','EXECUTE')
    OR EXISTS (SELECT 1 FROM genesis.alpha_owner)
    THEN RAISE EXCEPTION 'Unexpected stage role authority or legacy owner'; END IF;
END $$;
