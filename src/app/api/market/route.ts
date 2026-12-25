import { NextResponse } from "next/server";
import { getMarket, getTickers, getCandles } from "@/lib/market";
import { INSTRUMENTS, TIMEFRAMES, analyze, isMarketCategory, resolveSymbol } from "@/lib/engine";

export const dynamic = "force-dynamic";

// Allow longer server execution for full-universe scans (30 instruments).
export const maxDuration = 30;

const okTf = (s: string | null) => (TIMEFRAMES.some((t) => t.id === s) ? s! : "5m");

// Short-lived in-memory scan cache: a full 30-market scan is expensive
// (30 × fetch + analyze), so reuse it across desk tabs/polls for ~10s.
const SCAN_CACHE = new Map<string, { at: number; data: unknown }>();
const SCAN_TTL_MS = 10_000;

function cachedJson(data: unknown, sMaxAge: number, extra?: Record<string, unknown>) {
  return NextResponse.json(extra ? { ...(data as object), ...extra } : data, {
    headers: {
      "Cache-Control": `public, s-maxage=${sMaxAge}, stale-while-revalidate=${sMaxAge * 3}`,
    },
  });
}

function trim(a: ReturnType<typeof analyze>) {
  const { series, ...rest } = a;
  void series;
  return rest;
}

export async function GET(req: Request) {
  const q = new URL(req.url).searchParams;
  const mode = q.get("mode") ?? "market";
  const rawCat = q.get("category");
  const category = isMarketCategory(rawCat) ? rawCat : "all";

  try {
    if (mode === "tickers") return cachedJson(await getTickers(category), 5);

    if (mode === "mtf") {
      const symbol = resolveSymbol(q.get("symbol"));
      const rows = await Promise.all(
        TIMEFRAMES.map(async (tf) => {
          const { candles, source } = await getCandles(symbol, tf.id, 240);
          const a = analyze(candles, symbol, tf.id);
          return {
            timeframe: tf.id,
            role: tf.role,
            source,
            score: a.score,
            confidence: a.confidence,
            bias: a.bias,
            lean: a.lean,
            regime: a.regime,
            rsi: a.ind.rsi,
            adx: a.ind.adx,
            vwapDist: a.ind.vwapDist,
            structure: a.structure.label,
            deltaPct: a.ind.deltaPct,
            grade: a.grade,
          };
        }),
      );
      return cachedJson({ symbol, rows }, 5);
    }

    if (mode === "scan") {
      const interval = okTf(q.get("interval"));
      const cacheKey = `${interval}:${category}`;
      const hit = SCAN_CACHE.get(cacheKey);
      if (hit && Date.now() - hit.at < SCAN_TTL_MS) {
        return cachedJson(hit.data, 10);
      }
      const universe = category === "all" ? INSTRUMENTS : INSTRUMENTS.filter((i) => i.category === category);
      const rows = await Promise.all(
        universe.map(async (inst) => {
          const { candles, source } = await getCandles(inst.symbol, interval, 260);
          const a = analyze(candles, inst.symbol, interval);
          const lookback = candles[Math.max(0, candles.length - 25)].c;
          return {
            ...trim(a),
            source,
            provider: inst.provider,
            category: inst.category,
            hasOrderBook: inst.hasOrderBook,
            label: inst.label,
            short: inst.short,
            name: inst.name,
            change: ((a.price - lookback) / Math.max(lookback, 1e-9)) * 100,
            spark: candles.slice(-36).map((c) => c.c),
          };
        }),
      );
      rows.sort((x, y) => y.confidence - x.confidence);
      const sources = Array.from(new Set(rows.map((r) => r.source)));
      const payload = {
        interval,
        category,
        totalUniverse: INSTRUMENTS.length,
        rows,
        scannedAt: Date.now(),
        sources,
        source: sources.join(" + ") || "SIM",
      };
      SCAN_CACHE.set(cacheKey, { at: Date.now(), data: payload });
      // Bound memory: keep only the most recent interval × category combos.
      if (SCAN_CACHE.size > 12) {
        const oldest = SCAN_CACHE.keys().next().value;
        if (oldest) SCAN_CACHE.delete(oldest);
      }
      return cachedJson(payload, 10);
    }

    const symbol = resolveSymbol(q.get("symbol"));
    const interval = okTf(q.get("interval"));
    const limit = Math.min(1000, Math.max(120, Number(q.get("limit")) || 320));
    return cachedJson(await getMarket(symbol, interval, limit), 3);
  } catch (e) {
    return NextResponse.json({ error: e instanceof Error ? e.message : "Market feed unavailable" }, { status: 500 });
  }
}
