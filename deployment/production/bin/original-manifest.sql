-- Run at the same PostgreSQL snapshot as pg_dump to compare exact originals.
COPY (
    SELECT owner_id, session_id, encode(sha256(original_utf8), 'hex'), octet_length(original_utf8)
    FROM genesis.originals
    ORDER BY owner_id, session_id
) TO STDOUT WITH (FORMAT csv);
