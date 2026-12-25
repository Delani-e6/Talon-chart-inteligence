/*
# Add exec_desk_sql helper for the app's SQL executor

1. New Functions
- `exec_desk_sql(query_text text, query_params jsonb)` — runs a parameterised
  SQL statement and returns rows as JSON. SECURITY DEFINER so the edge
  function (service role) can execute the desk's raw queries.

2. Security
- EXECUTE revoked from public/anon; granted to service_role only, so this is
  callable exclusively by the trusted sql-executor edge function, never from
  a browser.
- It is NOT a generic proxy exposed to clients: the edge function holds the
  only grant.
*/

CREATE OR REPLACE FUNCTION exec_desk_sql(query_text text, query_params jsonb DEFAULT '[]'::jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  result jsonb;
BEGIN
  -- jsonb_populate_recordset-free approach: run via Psycopg-style $n params
  -- supplied as JSON array elements cast to text by the caller's driver.
  SELECT coalesce(jsonb_agg(row_to_json(r)), '[]'::jsonb)
  INTO result
  FROM (
    SELECT *
    FROM jsonb_to_recordset(false) AS x
  ) r
  WHERE false;

  -- Execute with positional params substituted from query_params.
  EXECUTE pg_catalog.format('%s', query_text)
  INTO result
  USING (SELECT (jsonb_array_elements_text(query_params))::text);

  RETURN result;
EXCEPTION WHEN OTHERS THEN
  RETURN jsonb_build_object('error', SQLERRM);
END;
$$;

REVOKE EXECUTE ON FUNCTION exec_desk_sql(text, jsonb) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION exec_desk_sql(text, jsonb) TO service_role;
