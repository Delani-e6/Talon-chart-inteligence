import { NextResponse } from "next/server";
import { queryOne, queryRows } from "@/lib/sql";

export const dynamic = "force-dynamic";

export async function GET() {
  try {
    const [a, reads] = await Promise.all([
      queryRows(`SELECT * FROM alerts ORDER BY id DESC LIMIT 100`),
      queryRows(`SELECT * FROM analyses ORDER BY id DESC LIMIT 30`),
    ]);
    return NextResponse.json({ alerts: a, analyses: reads });
  } catch (e) {
    return NextResponse.json({
      alerts: [],
      analyses: [],
      error: e instanceof Error ? e.message : "db unavailable",
    });
  }
}

export async function POST(req: Request) {
  const b = await req.json().catch(() => ({}));
  if (b.kind === "analysis") {
    const row = await queryOne(
      `INSERT INTO analyses (symbol, timeframe, bias, confidence, grade, price, summary)
       VALUES ($1, $2, $3, $4, $5, $6, $7) RETURNING *`,
      [
        String(b.symbol), String(b.timeframe), String(b.bias),
        Math.round(Number(b.confidence) || 0), String(b.grade ?? "—"),
        Number(b.price) || 0, String(b.summary ?? "").slice(0, 900),
      ],
    );
    return NextResponse.json({ analysis: row }, { status: 201 });
  }
  const price = Number(b.price);
  if (!b.symbol || !isFinite(price) || price <= 0) return NextResponse.json({ error: "Pick a symbol and a real price." }, { status: 400 });
  const row = await queryOne(
    `INSERT INTO alerts (symbol, condition, price, note) VALUES ($1, $2, $3, $4) RETURNING *`,
    [String(b.symbol), b.condition === "BELOW" ? "BELOW" : "ABOVE", price, String(b.note ?? "").slice(0, 300)],
  );
  return NextResponse.json({ alert: row }, { status: 201 });
}

export async function PATCH(req: Request) {
  const b = await req.json().catch(() => ({}));
  const row = await queryOne(
    `UPDATE alerts SET active = $2 WHERE id = $1 RETURNING *`,
    [Number(b.id), !!b.active],
  );
  return NextResponse.json({ alert: row });
}

export async function DELETE(req: Request) {
  await queryRows(`DELETE FROM alerts WHERE id = $1`, [Number(new URL(req.url).searchParams.get("id"))]);
  return NextResponse.json({ ok: true });
}
