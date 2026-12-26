// Direct Postgres pool — only created when DATABASE_URL is configured.
// Deployments without a reachable Postgres route the app's SQL through the
// Supabase sql-executor bridge instead (see src/lib/sql.ts).

const databaseUrl = process.env.DATABASE_URL;

const globalForDb = globalThis as typeof globalThis & {
  __talonPool?: import("pg").Pool;
};

function getPool(): import("pg").Pool {
  if (globalForDb.__talonPool) return globalForDb.__talonPool;
  if (!databaseUrl) {
    throw new Error("DATABASE_URL is required for direct database access");
  }
  const { Pool } = require("pg") as typeof import("pg");
  const { drizzle } = require("drizzle-orm/node-postgres") as typeof import("drizzle-orm/node-postgres");
  const pool = new Pool({
    connectionString: databaseUrl,
    // Small, bounded pool: avoids connection storms from parallel market/agent
    // requests and lets idle clients exit instead of lingering.
    max: 5,
    idleTimeoutMillis: 30_000,
    connectionTimeoutMillis: 5_000,
    maxUses: 7_500,
  });
  // Never crash the server on an idle-client error; log once per process.
  pool.on("error", (err) => console.error("[db] idle client error:", err.message));
  globalForDb.__talonPool = pool;
  return drizzle(pool) as unknown as import("pg").Pool;
}

export const db = new Proxy({} as ReturnType<typeof import("drizzle-orm/node-postgres").drizzle>, {
  get(_t, prop) {
    const d = getPool() as unknown as { [k: string]: unknown };
    const v = d[prop as string];
    return typeof v === "function" ? v.bind(d) : v;
  },
});

export function getRawPool(): import("pg").Pool {
  if (!databaseUrl) throw new Error("DATABASE_URL is required for direct database access");
  const p = globalForDb.__talonPool;
  if (p) return p;
  getPool();
  return globalForDb.__talonPool!;
}

// Back-compat: libraries importing `pool` get a lazy proxy too.
export const pool = new Proxy({} as import("pg").Pool, {
  get(_t, prop) {
    const p = getRawPool();
    const v = p[prop as keyof import("pg").Pool];
    return typeof v === "function" ? (v as (...a: unknown[]) => unknown).bind(p) : v;
  },
});
