import { NextResponse } from "next/server";
import { queryOne, queryRows } from "@/lib/sql";
import { roundTripCostRate } from "@/lib/engine";
import { getAgentConfig } from "@/lib/agents/db";
import { evaluateRiskGuard } from "@/lib/agents/risk";
import { enqueueLearningReflect } from "@/lib/agents/learning";
import { instrument } from "@/lib/engine";

export const dynamic = "force-dynamic";

type TradeRow = {
  id: number; symbol: string; side: string; timeframe: string; entry: number; stop: number; target: number;
  quantity: number; risk_amount: number; status: string; exit_price: number | null; pnl: number | null;
  r_multiple: number | null; confidence: number; grade: string; thesis: string; notes: string;
  created_at: string; closed_at: string | null;
};

function toTrade(r: TradeRow) {
  return {
    id: r.id, symbol: r.symbol, side: r.side, timeframe: r.timeframe, entry: r.entry, stop: r.stop,
    target: r.target, quantity: r.quantity, riskAmount: r.risk_amount, status: r.status,
    exitPrice: r.exit_price, pnl: r.pnl, rMultiple: r.r_multiple, confidence: r.confidence,
    grade: r.grade, thesis: r.thesis, notes: r.notes, createdAt: r.created_at, closedAt: r.closed_at,
  };
}

export async function GET() {
  try {
    const rows = await queryRows<TradeRow>(
      `SELECT * FROM trades ORDER BY id DESC LIMIT 200`,
    );
    return NextResponse.json({ trades: rows.map(toTrade) });
  } catch (e) {
    return NextResponse.json({ trades: [], error: e instanceof Error ? e.message : "db unavailable" });
  }
}

export async function POST(req: Request) {
  const b = await req.json().catch(() => ({}));
  const entry = Number(b.entry), stop = Number(b.stop), target = Number(b.target);
  if (!b.symbol || ![entry, stop, target].every((n) => isFinite(n) && n > 0) || entry === stop) {
    return NextResponse.json({ error: "Symbol, entry, stop and target are required — and the stop can't equal the entry." }, { status: 400 });
  }
  const nextStatus = b.status === "PLANNED" ? "PLANNED" : "OPEN";
  // Risk guard: no new exposure while a stand-down is active or a hard limit is breached.
  if (nextStatus === "OPEN") {
    try {
      const config = await getAgentConfig();
      const guard = await evaluateRiskGuard(config, {
        intent: "open_trade",
        symbol: String(b.symbol),
        riskAmount: Number(b.riskAmount) || 0,
        actor: "human",
      });
      if (guard.decision === "veto") {
        return NextResponse.json(
          { error: `Risk guard veto: ${guard.reasons.join("; ")}`, risk: guard },
          { status: 409 },
        );
      }
    } catch (err) {
      console.warn("[agents] risk guard unavailable for trade gate:", err instanceof Error ? err.message : err);
    }
  }
  const row = await queryOne<TradeRow>(
    `INSERT INTO trades (symbol, side, timeframe, entry, stop, target, quantity, risk_amount, status, confidence, grade, thesis, notes)
     VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13)
     RETURNING *`,
    [
      String(b.symbol),
      b.side === "SHORT" ? "SHORT" : "LONG",
      String(b.timeframe ?? "5m"),
      entry, stop, target,
      Number(b.quantity) || 0,
      Number(b.riskAmount) || 0,
      nextStatus,
      Math.round(Number(b.confidence) || 0),
      String(b.grade ?? "—"),
      String(b.thesis ?? "").slice(0, 900),
      String(b.notes ?? "").slice(0, 900),
    ],
  );
  if (!row) return NextResponse.json({ error: "Could not save the trade." }, { status: 500 });
  return NextResponse.json({ trade: toTrade(row) }, { status: 201 });
}

export async function PATCH(req: Request) {
  const b = await req.json().catch(() => ({}));
  const id = Number(b.id);
  const t = await queryOne<TradeRow>(`SELECT * FROM trades WHERE id = $1`, [id]);
  if (!t) return NextResponse.json({ error: "Trade not found" }, { status: 404 });
  if (b.action === "activate") {
    try {
      const config = await getAgentConfig();
      const guard = await evaluateRiskGuard(config, { intent: "open_trade", symbol: t.symbol, riskAmount: t.risk_amount, actor: "human" });
      if (guard.decision === "veto") {
        return NextResponse.json({ error: `Risk guard veto: ${guard.reasons.join("; ")}`, risk: guard }, { status: 409 });
      }
    } catch (err) {
      console.warn("[agents] risk guard unavailable for trade activation:", err instanceof Error ? err.message : err);
    }
    const row = await queryOne<TradeRow>(`UPDATE trades SET status = 'OPEN' WHERE id = $1 RETURNING *`, [id]);
    return NextResponse.json({ trade: row ? toTrade(row) : toTrade({ ...t, status: "OPEN" }) });
  }
  if (b.action === "notes") {
    const row = await queryOne<TradeRow>(
      `UPDATE trades SET notes = $2 WHERE id = $1 RETURNING *`,
      [id, String(b.notes ?? "").slice(0, 900)],
    );
    return NextResponse.json({ trade: row ? toTrade(row) : toTrade(t) });
  }
  const exitPrice = Number(b.exitPrice);
  if (!isFinite(exitPrice) || exitPrice <= 0) return NextResponse.json({ error: "Enter a valid exit price." }, { status: 400 });
  const dir = t.side === "LONG" ? 1 : -1;
  const risk = Math.abs(t.entry - t.stop);
  const fees = t.quantity * t.entry * roundTripCostRate(t.symbol);
  const pnl = (exitPrice - t.entry) * dir * t.quantity - fees;
  const rMultiple = risk ? ((exitPrice - t.entry) * dir) / risk : 0;
  const closedAt = new Date();
  const notes = b.notes !== undefined ? String(b.notes).slice(0, 900) : t.notes;
  const row = await queryOne<TradeRow>(
    `UPDATE trades SET status = 'CLOSED', exit_price = $2, pnl = $3, r_multiple = $4, closed_at = $5, notes = $6
     WHERE id = $1 RETURNING *`,
    [id, exitPrice, pnl, rMultiple, closedAt.toISOString(), notes],
  );

  // Queue post-mortem reflection after every loss or premature/manual exit.
  // This is async + deduped, and cannot alter this close, any order, or Risk Guard.
  const missedTarget = t.side === "LONG" ? exitPrice < t.target : exitPrice > t.target;
  if (pnl < 0 || missedTarget) {
    const inst = instrument(t.symbol);
    const riskAmount = Math.max(Math.abs(t.entry - t.stop) * (t.quantity || 0), 1e-6);
    const costR = fees / riskAmount;
    const failureCode = costR >= 0.25 ? "spread_drag" : pnl < 0 && Math.abs(rMultiple) >= 0.85 ? "spike_stopout" : undefined;
    void enqueueLearningReflect({
      sourceType: "trade_loss",
      entityType: "trade",
      entityId: t.id,
      symbol: t.symbol,
      timeframe: t.timeframe,
      feedSource: inst.provider === "binance" ? "BINANCE" : inst.provider === "deriv" ? "DERIV" : inst.provider === "yahoo" ? "YAHOO" : "SIM",
      rootCause: pnl < 0
        ? `Paper ${t.side.toLowerCase()} closed at ${exitPrice} for ${pnl.toFixed(2)} after ${rMultiple.toFixed(2)}R; planned target was ${t.target}.`
        : `Paper ${t.side.toLowerCase()} was closed at ${exitPrice} before its target ${t.target}; take-profit was not reached.`,
      failureCode,
      confidence: pnl < 0 ? 0.72 : 0.52,
      evidence: {
        tradeId: t.id,
        side: t.side,
        entry: t.entry,
        stop: t.stop,
        target: t.target,
        exitPrice,
        pnl,
        rMultiple,
        quantity: t.quantity,
        feeCost: fees,
        costR,
        missedTarget,
        confidence: t.confidence,
        grade: t.grade,
        closedAt: closedAt.toISOString(),
      },
    }).catch((err) => console.warn("[learning] trade reflection enqueue failed:", err instanceof Error ? err.message : err));
  }
  return NextResponse.json({ trade: row ? toTrade(row) : toTrade(t) });
}

export async function DELETE(req: Request) {
  const id = Number(new URL(req.url).searchParams.get("id"));
  await queryRows(`DELETE FROM trades WHERE id = $1`, [id]);
  return NextResponse.json({ ok: true });
}
