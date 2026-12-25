/*
# Fix exec_desk_sql cast compatibility

1. Changed Functions
- `exec_desk_sql` — queries cast params to native types (::text,
  ::timestamptz, ::int, ...) which jsonb does not implicitly cast to. Params
  are now inlined as native JSON literals: JSON strings become SQL strings,
  numbers stay bare, booleans bare, null becomes NULL, and objects/arrays
  become '<json>'::jsonb. This matches node-postgres binding semantics for
  every cast the desk's queries use.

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
    CASE jsonb_typeof(p)
      WHEN 'null' THEN literal := 'NULL';
      WHEN 'string' THEN literal := quote_literal(p #>> '{}');
      WHEN 'number' THEN literal := p #>> '{}';
      WHEN 'boolean' THEN literal := p #>> '{}';
      ELSE literal := quote_literal(p::text) || '::jsonb';  -- objects & arrays
    END CASE;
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
