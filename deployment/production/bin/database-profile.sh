# Keep connection and marker values tied to an explicit profile.
readonly runtime_profile=${MT_PROD_DB_PROFILE-stage}
case "$runtime_profile" in
    stage)
        readonly runtime_database=mt_genesis_production_stage
        readonly runtime_marker=MINIMALTYPE_PRODUCTION_STAGE_ONLY
        ;;
    production)
        readonly runtime_database=mt_genesis_production
        readonly runtime_marker=MINIMALTYPE_PRODUCTION
        ;;
    *) echo 'Unknown database profile.' >&2; exit 1 ;;
esac
