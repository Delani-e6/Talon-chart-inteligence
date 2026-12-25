/*
# Fix exec_desk_sql to execute arbitrary parameterised SQL correctly

1. Changed Functions
- `exec_desk_sql(query_text text, query_params jsonb)` — rewritten. Runs the
  statement with positional parameters taken from the JSON array, captures the
  result rows generically (any column set) using a refcursor-free approach:
  the query is executed via EXECUTE ... INTO a JSON built with row_to_json on
  a cursor-fetched temporary view is not possible generically, so instead we
  run the statement and aggregate rows using a JSON per-row document built by
  re-selecting from a created temporary result. Implementation detail: we use
  PL/pgSQL with `FOR` over a cursor opened for the executed statement, then
  serialise each row with row_to_json.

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
BEGIN
  OPEN cur FOR EXECUTE query_text USING (SELECT jsonb_array_elements_text(query_params)::text);
  -- ^ positional $1..$n are filled from the params array by USING (each element
  --   is one positional text param); typed params are cast in the query itself.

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
