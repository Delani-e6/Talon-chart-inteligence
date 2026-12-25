/*
# Create TALON trading desk tables

1. New Tables
- `trades` — paper trades and saved plans
- `alerts` — price alerts
- `analyses` — pinned engine reads
- `voice_messages` — assistant chat history
- `agent_jobs` — agent job queue
- `strategy_proposals` — agent-generated strategy proposals
- `backtest_runs` — backtest results per proposal
- `agent_events` — audit trail of agent activity
- `agent_config` — single-row global agent configuration (id column is a plain
  integer with default 1, so it has no sequence)
- `agent_lessons` — learned failure lessons
- `agent_weight_ledger` — weight adjustments
- `agent_learning_cooldowns` — learning cooldown timers

2. Security
- RLS enabled on every table; single-tenant no-sign-in desk, so policies allow
  anon + authenticated full CRUD intentionally.
- Grants: full CRUD + sequence usage (skipping agent_config, which has no sequence).

3. Notes
- The app also self-bootstraps agent tables via idempotent DDL at runtime when
  it holds a direct DB connection; this migration mirrors that schema.
*/

CREATE TABLE IF NOT EXISTS trades (
  id serial PRIMARY KEY,
  symbol text NOT NULL,
  side text NOT NULL DEFAULT 'LONG',
  timeframe text NOT NULL DEFAULT '5m',
  entry double precision NOT NULL,
  stop double precision NOT NULL,
  target double precision NOT NULL,
  quantity double precision NOT NULL DEFAULT 0,
  risk_amount double precision NOT NULL DEFAULT 0,
  status text NOT NULL DEFAULT 'OPEN',
  exit_price double precision,
  pnl double precision,
  r_multiple double precision,
  confidence integer NOT NULL DEFAULT 0,
  grade text NOT NULL DEFAULT '—',
  thesis text NOT NULL DEFAULT '',
  notes text NOT NULL DEFAULT '',
  created_at timestamp NOT NULL DEFAULT now(),
  closed_at timestamp
);

CREATE TABLE IF NOT EXISTS alerts (
  id serial PRIMARY KEY,
  symbol text NOT NULL,
  condition text NOT NULL DEFAULT 'ABOVE',
  price double precision NOT NULL,
  note text NOT NULL DEFAULT '',
  active boolean NOT NULL DEFAULT true,
  created_at timestamp NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS analyses (
  id serial PRIMARY KEY,
  symbol text NOT NULL,
  timeframe text NOT NULL,
  bias text NOT NULL,
  confidence integer NOT NULL,
  grade text NOT NULL,
  price double precision NOT NULL,
  summary text NOT NULL DEFAULT '',
  created_at timestamp NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS voice_messages (
  id serial PRIMARY KEY,
  role text NOT NULL,
  text text NOT NULL,
  speech text NOT NULL DEFAULT '',
  source text NOT NULL DEFAULT 'voice',
  symbol text NOT NULL DEFAULT 'BTCUSDT',
  timeframe text NOT NULL DEFAULT '5m',
  actions_json text NOT NULL DEFAULT '[]',
  created_at timestamp NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS agent_jobs (
  id serial PRIMARY KEY,
  agent_role text NOT NULL,
  job_type text NOT NULL,
  payload_json jsonb NOT NULL DEFAULT '{}'::jsonb,
  status text NOT NULL DEFAULT 'queued',
  attempts integer NOT NULL DEFAULT 0,
  max_attempts integer NOT NULL DEFAULT 3,
  run_after timestamptz NOT NULL DEFAULT now(),
  locked_by text,
  locked_at timestamptz,
  error_message text,
  dedupe_key text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS agent_jobs_dedupe_key_unique ON agent_jobs (dedupe_key) WHERE dedupe_key IS NOT NULL;

CREATE TABLE IF NOT EXISTS strategy_proposals (
  id serial PRIMARY KEY,
  parent_strategy_id integer,
  name text NOT NULL,
  summary text NOT NULL DEFAULT '',
  asset_scope text NOT NULL DEFAULT 'BTCUSDT',
  timeframe text NOT NULL DEFAULT '5m',
  rules_json jsonb NOT NULL DEFAULT '{}'::jsonb,
  source_urls_json jsonb NOT NULL DEFAULT '[]'::jsonb,
  status text NOT NULL DEFAULT 'proposed',
  fingerprint text NOT NULL DEFAULT '',
  origin text NOT NULL DEFAULT 'research',
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS strategy_proposals_fingerprint_idx ON strategy_proposals (fingerprint);

CREATE TABLE IF NOT EXISTS backtest_runs (
  id serial PRIMARY KEY,
  strategy_proposal_id integer NOT NULL,
  dataset_range text NOT NULL DEFAULT '',
  fees_bps double precision NOT NULL DEFAULT 0,
  slippage_bps double precision NOT NULL DEFAULT 0,
  metrics_json jsonb NOT NULL DEFAULT '{}'::jsonb,
  passed boolean NOT NULL DEFAULT false,
  rejection_reasons_json jsonb NOT NULL DEFAULT '[]'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS agent_events (
  id serial PRIMARY KEY,
  agent_role text NOT NULL,
  event_type text NOT NULL,
  entity_type text,
  entity_id integer,
  message text NOT NULL DEFAULT '',
  metadata_json jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS agent_config (
  id integer PRIMARY KEY DEFAULT 1,
  paused boolean NOT NULL DEFAULT false,
  auto_promote boolean NOT NULL DEFAULT false,
  human_in_loop boolean NOT NULL DEFAULT true,
  auto_tick boolean NOT NULL DEFAULT true,
  research_min_interval_sec integer NOT NULL DEFAULT 30,
  thresholds_json jsonb NOT NULL DEFAULT '{}'::jsonb,
  auto_thresholds_json jsonb NOT NULL DEFAULT '{}'::jsonb,
  risk_json jsonb NOT NULL DEFAULT '{}'::jsonb,
  costs_json jsonb NOT NULL DEFAULT '{}'::jsonb,
  research_cursor integer NOT NULL DEFAULT 0,
  last_research_at timestamptz,
  last_tick_at timestamptz,
  risk_state_json jsonb NOT NULL DEFAULT '{}'::jsonb,
  summary_json jsonb NOT NULL DEFAULT '{}'::jsonb,
  regime_json jsonb NOT NULL DEFAULT '{}'::jsonb,
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS agent_lessons (
  id serial PRIMARY KEY,
  category text NOT NULL CHECK (category IN ('crypto','deriv','forex','indices_metals')),
  symbol text NOT NULL,
  timeframe text NOT NULL DEFAULT '5m',
  regime_tag text NOT NULL DEFAULT 'unknown',
  feed_source text NOT NULL DEFAULT 'SIM' CHECK (feed_source IN ('BINANCE','DERIV','YAHOO','SIM')),
  source_type text NOT NULL CHECK (source_type IN ('trade_loss','backtest_reject','risk_veto','oos_decay','dead_letter')),
  failure_code text NOT NULL DEFAULT 'other' CHECK (failure_code IN ('spread_drag','spike_stopout','regime_mismatch','proxy_flow_divergence','overfit_fragility','thin_session','other')),
  root_cause text NOT NULL DEFAULT '',
  rule_adjustment text NOT NULL DEFAULT '',
  confidence double precision NOT NULL DEFAULT 0,
  sample_count integer NOT NULL DEFAULT 1,
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active','superseded','verified')),
  dedupe_key text NOT NULL UNIQUE,
  evidence_json jsonb NOT NULL DEFAULT '{}'::jsonb,
  related_entity_type text,
  related_entity_id integer,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS agent_weight_ledger (
  id serial PRIMARY KEY,
  category text NOT NULL CHECK (category IN ('crypto','deriv','forex','indices_metals')),
  symbol text NOT NULL DEFAULT '*',
  regime_tag text NOT NULL DEFAULT 'any',
  component text NOT NULL,
  adjustment_pct double precision NOT NULL DEFAULT 0 CHECK (adjustment_pct >= -15 AND adjustment_pct <= 15),
  sample_count integer NOT NULL DEFAULT 0,
  applied boolean NOT NULL DEFAULT false,
  status text NOT NULL DEFAULT 'proposed' CHECK (status IN ('proposed','applied','decayed','reverted')),
  last_oos_delta double precision,
  reason text NOT NULL DEFAULT '',
  source_lesson_id integer,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (category, symbol, regime_tag, component)
);

CREATE TABLE IF NOT EXISTS agent_learning_cooldowns (
  id serial PRIMARY KEY,
  cooldown_key text NOT NULL UNIQUE,
  category text NOT NULL,
  symbol text NOT NULL DEFAULT '*',
  reason text NOT NULL,
  source_type text NOT NULL,
  source_lesson_id integer,
  status text NOT NULL DEFAULT 'active',
  starts_at timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS agent_jobs_claim_idx ON agent_jobs (status, run_after, id);
CREATE INDEX IF NOT EXISTS agent_jobs_role_idx ON agent_jobs (agent_role, status);
CREATE INDEX IF NOT EXISTS agent_jobs_type_idx ON agent_jobs (job_type, status, updated_at);
CREATE INDEX IF NOT EXISTS strategy_proposals_status_idx ON strategy_proposals (status, updated_at);
CREATE INDEX IF NOT EXISTS backtest_runs_proposal_idx ON backtest_runs (strategy_proposal_id, created_at);
CREATE INDEX IF NOT EXISTS agent_events_created_idx ON agent_events (created_at DESC, id DESC);
CREATE INDEX IF NOT EXISTS agent_events_entity_idx ON agent_events (entity_type, entity_id);
CREATE INDEX IF NOT EXISTS agent_lessons_filter_idx ON agent_lessons (status, category, failure_code, created_at DESC);
CREATE INDEX IF NOT EXISTS agent_lessons_symbol_idx ON agent_lessons (symbol, timeframe, created_at DESC);
CREATE INDEX IF NOT EXISTS agent_lessons_source_idx ON agent_lessons (source_type, related_entity_type, related_entity_id);
CREATE INDEX IF NOT EXISTS agent_weight_ledger_status_idx ON agent_weight_ledger (status, category, updated_at DESC);

ALTER TABLE trades ENABLE ROW LEVEL SECURITY;
ALTER TABLE alerts ENABLE ROW LEVEL SECURITY;
ALTER TABLE analyses ENABLE ROW LEVEL SECURITY;
ALTER TABLE voice_messages ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_jobs ENABLE ROW LEVEL SECURITY;
ALTER TABLE strategy_proposals ENABLE ROW LEVEL SECURITY;
ALTER TABLE backtest_runs ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_config ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_lessons ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_weight_ledger ENABLE ROW LEVEL SECURITY;
ALTER TABLE agent_learning_cooldowns ENABLE ROW LEVEL SECURITY;

-- Single-tenant desk, no sign-in: data is intentionally shared across the app's clients.
DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['trades','alerts','analyses','voice_messages','agent_jobs','strategy_proposals','backtest_runs','agent_events','agent_config','agent_lessons','agent_weight_ledger','agent_learning_cooldowns']
  LOOP
    EXECUTE format('DROP POLICY IF EXISTS %I ON %I', t || '_anon_select', t);
    EXECUTE format('CREATE POLICY %I ON %I FOR SELECT TO anon, authenticated USING (true)', t || '_anon_select', t);
    EXECUTE format('DROP POLICY IF EXISTS %I ON %I', t || '_anon_insert', t);
    EXECUTE format('CREATE POLICY %I ON %I FOR INSERT TO anon, authenticated WITH CHECK (true)', t || '_anon_insert', t);
    EXECUTE format('DROP POLICY IF EXISTS %I ON %I', t || '_anon_update', t);
    EXECUTE format('CREATE POLICY %I ON %I FOR UPDATE TO anon, authenticated USING (true) WITH CHECK (true)', t || '_anon_update', t);
    EXECUTE format('DROP POLICY IF EXISTS %I ON %I', t || '_anon_delete', t);
    EXECUTE format('CREATE POLICY %I ON %I FOR DELETE TO anon, authenticated USING (true)', t || '_anon_delete', t);
    EXECUTE format('GRANT SELECT, INSERT, UPDATE, DELETE ON %I TO anon, authenticated', t);
    IF t <> 'agent_config' THEN
      EXECUTE format('GRANT USAGE, SELECT ON SEQUENCE %I TO anon, authenticated', t || '_id_seq');
    END IF;
  END LOOP;
END $$;

GRANT USAGE ON SCHEMA public TO anon, authenticated;
