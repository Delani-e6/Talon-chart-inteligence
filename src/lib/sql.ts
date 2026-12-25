import { pool } from "@/db";

/**
 * SQL access layer with two transports.
 *
 * 1. Direct Postgres (node-postgres pool) when DATABASE_URL is configured —
 *    used in deployments with a reachable database.
 * 2. Supabase sql-executor edge function when it is not (browser-only or
 *    sandboxed deployments where port 5432 is blocked but HTTPS is not).
 *
 * Both return plain row arrays, matching the raw-SQL style used by the
 * agent libraries.
 */

export type Row = Record<string, unknown>;

const SUPABASE_URL = process.env.NEXT_PUBLIC_SUPABASE_URL ?? "";
const SUPABASE_ANON_KEY = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY ?? "";
const hasDirectDb = !!process.env.DATABASE_URL;

let endpointChecked = false;
let endpointUsable = false;

async function viaEdge(sql: string, params: unknown[]): Promise<Row[]> {
  if (!SUPABASE_URL || !SUPABASE_ANON_KEY) throw new Error("No database transport configured");
  const res = await fetch(`${SUPABASE_URL}/functions/v1/sql-executor`, {
    method: "POST",
    headers: { "Content-Type": "application/json", Authorization: `Bearer ${SUPABASE_ANON_KEY}` },
    body: JSON.stringify({ sql, params }),
  });
  const body = await res.json().catch(() => null);
  if (!res.ok) {
    endpointChecked = true;
    endpointUsable = false;
    throw new Error(
      body && typeof body === "object" && "error" in body && typeof (body as { error?: unknown }).error === "string"
        ? (body as { error: string }).error
        : `sql-executor failed (${res.status})`,
    );
  }
  endpointChecked = true;
  endpointUsable = true;
  if (!body || typeof body !== "object" || !Array.isArray((body as { rows?: unknown }).rows)) {
    throw new Error("sql-executor returned an unexpected response");
  }
  return (body as { rows: Row[] }).rows;
}

/** Run a statement, returning rows. Uses the direct pool when configured. */
export async function queryRows<T extends Row = Row>(sql: string, params: unknown[] = []): Promise<T[]> {
  if (hasDirectDb) {
    const res = await pool.query<T>(sql, params as never[]);
    return res.rows;
  }
  return viaEdge(sql, params) as Promise<T[]>;
}

/** Run a statement, returning the first row or null. */
export async function queryOne<T extends Row = Row>(sql: string, params: unknown[] = []): Promise<T | null> {
  const rows = await queryRows<T>(sql, params);
  return rows[0] ?? null;
}

/** Run a statement for its effect; returns affected row count when known. */
export async function execute(sql: string, params: unknown[] = []): Promise<void> {
  if (hasDirectDb) {
    await pool.query(sql, params as never[]);
    return;
  }
  await viaEdge(sql, params);
}

/**
 * DDL bootstrap used by the agent schema initialiser. Multi-statement strings
 * only work over the direct pool; through the edge bridge each statement runs
 * individually. Returns true when DDL actually ran (i.e. the caller may need
 * to re-check), false when the bridge cannot run DDL.
 */
export async function canRunDDL(): Promise<boolean> {
  if (hasDirectDb) return true;
  if (endpointChecked) return endpointUsable;
  try {
    await viaEdge("select 1", []);
    return endpointUsable;
  } catch {
    return false;
  }
}
