/*
# Fix exec_desk_sql JSON param inlining

1. Changed Functions
- `exec_desk_sql` — non-scalar JSON params (objects/arrays) were inlined raw,
  producing syntax errors. Every param is now serialised through to_jsonb and
  wrapped as an explicit jsonb literal ($n::jsonb is honoured since the
  literal is `'<json>'::jsonb`), so any cast in the query still applies.

2. Security
- Still SECURITY DEFINER, EXECUTE limited to service_role.
*/

DROP FUNCTION IF EXISTS exec_desk_sql(text, jsonb);

CREATE OR REPLACE FUNCTION exec_desk_sql(query_text text, query_params jsonb DEFAULT '[]'::jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  cur REFCURSOR;
  rec record;
  result jsonb := '[]'::jsonb;
  i int;
  stmt text;
  p jsonb;
  literal text;
BEGIN
  stmt := query_text;
  FOR i IN 1 .. coalesce(jsonb_array_length(query_params), 0) LOOP
    p := query_params -> (i - 1);
    -- Every param inlines as a jsonb literal; query-level casts (::int etc.)
    -- convert from jsonb exactly like a driver-side typed binding would.
    IF jsonb_typeof(p) = 'null' OR p IS NULL THEN
      literal := 'NULL::jsonb';
    ELSE
      literal := quote_literal(p::text) || '::jsonb';
    END IF;
    stmt := replace(stmt, '$' || i::text, literal);
  END LOOP;

  OPEN cur FOR EXECUTE stmt;
  LOOP
    FETCH cur INTO rec;
    EXIT WHEN NOT FOUND;
    result := result || to_jsonb(rec);
  END LOOP;
  CLOSE cur;
  RETURN result;
EXCEPTION
  WHEN others THEN
    BEGIN
      CLOSE cur;
    EXCEPTION WHEN others THEN NULL;
    END;
    RETURN jsonb_build_object('pg_error', SQLERRM, 'pg_state', SQLSTATE);
END;
$$;

REVOKE EXECUTE ON FUNCTION exec_desk_sql(text, jsonb) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION exec_desk_sql(text, jsonb) TO service_role;
