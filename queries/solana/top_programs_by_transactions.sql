-- ============================================================================
-- Title:       Top Solana Programs by Transaction Count
-- Description: Identifies the most-used Solana programs (smart contracts) by
--              total transaction count. Includes success rate, unique signer
--              count, daily trend, and program categorization. Useful for
--              understanding ecosystem activity distribution and protocol growth.
-- Data Source: Dune Analytics (DuneSQL)
--              - solana.transactions (raw Solana transactions)
--              - solana.account_activity (account interaction data)
-- Expected Output Columns:
--   program_id          -- Solana program address (base58)
--   program_name        -- human-readable name (if known)
--   program_category    -- DeFi, NFT, Infrastructure, Gaming, etc.
--   total_transactions  -- total tx count in the period
--   success_count       -- number of successful transactions
--   success_rate_pct    -- percentage of transactions that succeeded
--   unique_signers      -- distinct wallet addresses interacting
--   avg_daily_txs       -- average transactions per day
--   tx_trend_7d_pct     -- 7-day transaction growth rate
--   compute_units_avg   -- average compute units consumed per tx
--   total_fees_sol      -- total fees paid in SOL
-- ============================================================================

-- Step 1: Map known Solana program IDs to human-readable names.
-- Dune may have labels, but we add a manual lookup for accuracy.
WITH known_programs AS (
    SELECT program_id, program_name, category
    FROM (
        VALUES
            ('JUP6LkMUJnQXoH74gE6cGLF2x2aCRrNMQ86gRAFKgfb',  'Jupiter v6',           'DeFi'),
            ('whirLbMiicVdio4qvUfM5KAg6Ct8VwpYzGff3uctyCc',   'Orca Whirlpool',       'DeFi'),
            ('9xQeWvG816bUx9EPjHmaT23yvVM2ZWbrrpZb9PusVFin',  'Serum DEX v3',         'DeFi'),
            ('675kPX9MHTjS2zt1qfr1NYHuzeLXfQM9H24wFSUt1Mp8',  'Raydium AMM',          'DeFi'),
            ('MERLuDFBMmsHnsBPZw2sDQZHvXFMwp8EdjudcU2HKky',   'Mercurial Stable Swap','DeFi'),
            ('MarBmsSgKXdrN1egZf5sqe1TMai9K1rChYNDJgjq7aD',   'Marinade Finance',     'DeFi'),
            ('TSWAPaqyCSx2KABk68Shruf4rp7CxcNi8hAsbdwmHbN',   'Tensor Swap',          'NFT'),
            ('M2mx93ekt1fmXSVkTrUL9xVFHkmME8HTUi5Cyc5aF7K',   'Magic Eden v2',        'NFT'),
            ('11111111111111111111111111111111',                'System Program',       'Infrastructure'),
            ('TokenkegQfeZyiNwAJbNbGKPFXCWuBvf9Ss623VQ5DA',   'SPL Token',            'Infrastructure'),
            ('ATokenGPvbdGVxr1b2hvZbsiqW5xWH25efTNsLJA8knL',  'Associated Token',     'Infrastructure'),
            ('ComputeBudget111111111111111111111111111111',     'Compute Budget',       'Infrastructure'),
            ('Vote111111111111111111111111111111111111111',      'Vote Program',         'Infrastructure'),
            ('metaqbxxUerdq28cj1RbAWkYQm3ybzjb6a8bt518x1s',   'Metaplex Token Meta',  'NFT'),
            ('PhoeNiXZ8ByJGLkxNfZRnkUfjvmuYqLR89jjFHGqdXY',   'Phoenix DEX',          'DeFi')
    ) AS t(program_id, program_name, category)
),

-- Step 2: Parse transactions to extract program interactions.
-- Each Solana transaction can invoke multiple programs. We use the
-- executing_account (program) from the instructions.
program_txs AS (
    SELECT
        t.block_time,
        t.id                                                AS tx_signature,
        t.signer                                            AS tx_signer,
        -- In Dune's Solana schema, instructions contain the program_id
        i.executing_account                                 AS program_id,
        t.success,
        t.fee / 1e9                                         AS fee_sol,
        t.compute_units_consumed
    FROM solana.transactions t
    -- Lateral join to unnest the instruction set per transaction
    CROSS JOIN UNNEST(t.instructions) AS i
    WHERE t.block_time >= NOW() - INTERVAL '30' DAY
),

-- Step 3: Aggregate metrics per program.
program_stats AS (
    SELECT
        program_id,
        COUNT(DISTINCT tx_signature)                        AS total_transactions,
        COUNT(DISTINCT CASE WHEN success THEN tx_signature END)
                                                            AS success_count,
        COUNT(DISTINCT tx_signer)                           AS unique_signers,
        SUM(fee_sol)                                        AS total_fees_sol,
        AVG(compute_units_consumed)                         AS compute_units_avg,
        COUNT(DISTINCT tx_signature) / 30.0                 AS avg_daily_txs
    FROM program_txs
    GROUP BY program_id
),

-- Step 4: Calculate 7-day trend.
-- Compare last 7 days vs. the 7 days before that to measure growth.
recent_7d AS (
    SELECT
        program_id,
        COUNT(DISTINCT tx_signature)                        AS txs_last_7d
    FROM program_txs
    WHERE block_time >= NOW() - INTERVAL '7' DAY
    GROUP BY program_id
),

prev_7d AS (
    SELECT
        program_id,
        COUNT(DISTINCT tx_signature)                        AS txs_prev_7d
    FROM program_txs
    WHERE block_time >= NOW() - INTERVAL '14' DAY
      AND block_time < NOW() - INTERVAL '7' DAY
    GROUP BY program_id
),

trend_calc AS (
    SELECT
        r.program_id,
        CASE
            WHEN COALESCE(p.txs_prev_7d, 0) > 0
            THEN (r.txs_last_7d - p.txs_prev_7d) * 100.0 / p.txs_prev_7d
            ELSE NULL  -- can't compute trend without prior data
        END                                                 AS tx_trend_7d_pct
    FROM recent_7d r
    LEFT JOIN prev_7d p ON r.program_id = p.program_id
)

-- Step 5: Final output with program metadata.
SELECT
    ps.program_id,
    COALESCE(kp.program_name, 'Unknown')                    AS program_name,
    COALESCE(kp.category, 'Uncategorized')                  AS program_category,
    ps.total_transactions,
    ps.success_count,
    ROUND(
        ps.success_count * 100.0 / NULLIF(ps.total_transactions, 0), 2
    )                                                       AS success_rate_pct,
    ps.unique_signers,
    ROUND(ps.avg_daily_txs, 0)                              AS avg_daily_txs,
    ROUND(COALESCE(tc.tx_trend_7d_pct, 0), 2)              AS tx_trend_7d_pct,
    ROUND(ps.compute_units_avg, 0)                          AS compute_units_avg,
    ROUND(ps.total_fees_sol, 4)                             AS total_fees_sol
FROM program_stats ps
LEFT JOIN known_programs kp
    ON ps.program_id = kp.program_id
LEFT JOIN trend_calc tc
    ON ps.program_id = tc.program_id
-- Exclude the vote program (massive volume but not user-facing)
WHERE ps.program_id != 'Vote111111111111111111111111111111111111111'
-- Only show programs with meaningful activity
  AND ps.total_transactions >= 1000
ORDER BY ps.total_transactions DESC
LIMIT 100;
