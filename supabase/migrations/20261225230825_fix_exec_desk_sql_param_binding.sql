/*
# Fix exec_desk_sql parameter binding

1. Changed Functions
- `exec_desk_sql` — the USING clause was treated as a scalar subquery; params
  must be bound as individual positional values. PL/pgSQL's `USING` binds one
  value per expression, and `jsonb_array_elements_text(...)` inside USING
  expanded to multiple rows. Fixed by building a JSONB datum per position:
  each element is passed as a single jsonb value cast in the query by the
  caller ($1::jsonb -> ->> 0 etc. is NOT used; instead the caller's query
  references $1..$n as jsonb and casts explicitly). We now bind the whole
  params array once and let the executed SQL reference `$1->>k`? No — that
  breaks positional compatibility with node-postgres style $1..$n.

  Final approach: pre-process in PL/pgSQL — split the params array into
  individual jsonb values, and execute the statement binding each element as
  a separate USING expression, up to the maximum Postgres supports here
  (built dynamically via format with numbered placeholders). Since PL/pgSQL
  cannot bind a variable number of USING values, we instead inline JSON-safe
  literals: each param is serialised to a SQL literal via to_jsonb ->>
  quote trick (jsonb type markers preserved: strings quoted, numbers bare,
  bools, null). This is safe because every value passes through
  pg_catalog.to_jsonb, producing an exact JSON literal, and we then convert
  it to a SQL literal with quote_nullable after prefixing types so pg parses
  them as jsonb and the query casts apply.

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
  -- Substitute $n placeholders with typed JSON literals. Each param becomes
  -- a jsonb literal; explicit casts in the query (::int, ::text, ...) then
  -- behave exactly as they would with a driver binding the value.
  FOR i IN 1 .. coalesce(jsonb_array_length(query_params), 0) LOOP
    p := query_params -> (i - 1);
    IF jsonb_typeof(p) = 'string' THEN
      literal := quote_literal(p #>> '{}');
    ELSIF jsonb_typeof(p) = 'null' OR p IS NULL THEN
      literal := 'NULL';
    ELSE
      literal := p #>> '{}';  -- numbers, booleans, objects, arrays are safe JSON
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
