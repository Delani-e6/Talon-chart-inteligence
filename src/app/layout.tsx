import type { Metadata } from "next";
import type { ReactNode } from "react";
import { JetBrains_Mono, Plus_Jakarta_Sans } from "next/font/google";
import "./globals.css";

// Institutional trading-desk type system.
// Plus Jakarta Sans — crisp modern UI, labels, navigation and verdict headlines.
const jakarta = Plus_Jakarta_Sans({
  subsets: ["latin"],
  weight: ["400", "500", "600", "700", "800"],
  variable: "--font-jakarta",
  display: "swap",
});

// JetBrains Mono — tabular lining figures for live prices, PnL, R-multiples and timestamps.
const jetbrainsMono = JetBrains_Mono({
  subsets: ["latin"],
  weight: ["400", "500", "600", "700"],
  variable: "--font-jbmono",
  display: "swap",
});

export const metadata: Metadata = {
  title: "TALON — AI Scalper & Trading Analyst Engine",
  description:
    "Live charts, a seven-engine confluence score, pullback trade plans with stops and targets, risk sizing, backtesting and a paper journal. It also knows how to say no trade.",
};

export default function RootLayout({ children }: { children: ReactNode }) {
  return (
    <html lang="en" className={`${jakarta.variable} ${jetbrainsMono.variable}`}>
      <body className="cyber-canvas-bg font-sans text-zinc-200 antialiased">{children}</body>
    </html>
  );
}
