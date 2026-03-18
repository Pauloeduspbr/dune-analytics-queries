-- ============================================================================
-- Title:       Solana SPL Token Velocity Analysis
-- Description: Measures token velocity (transaction volume / circulating market
--              cap) for Solana SPL tokens. High velocity suggests a token is
--              used frequently in transactions (utility), while low velocity may
--              indicate holding/speculation behavior. Includes holder distribution
--              and transfer pattern analysis.
-- Data Source: Dune Analytics (DuneSQL)
--              - solana.account_activity (token account interactions)
--              - spl_token_solana.spl_token_evt_transfer (SPL token transfers)
--              - prices.usd (token prices)
--              - tokens_solana.spl (SPL token metadata)
-- Expected Output Columns:
--   token_mint          -- SPL token mint address
--   token_symbol        -- human-readable symbol
--   token_velocity      -- velocity ratio (volume / market_cap)
--   transfer_volume_usd -- total transfer volume in USD (30d)
--   market_cap_usd      -- estimated circulating market cap
--   holder_count        -- approximate number of unique holders
--   daily_active_wallets -- average unique wallets transacting per day
--   transfer_count      -- total number of transfers
--   avg_transfer_usd    -- average transfer size in USD
--   velocity_category   -- classification: High Utility, Medium, Speculative
--   gini_coefficient    -- holder concentration (0=equal, 1=concentrated)
-- ============================================================================

-- Step 1: Define major SPL tokens to analyze.
-- Using well-known Solana token mint addresses.
WITH target_tokens AS (
    SELECT mint_address, symbol, decimals
    FROM (
        VALUES
            ('So11111111111111111111111111111111111111112',   'SOL',    9),
            ('EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v','USDC',   6),
            ('Es9vMFrzaCERmJfrF4H2FYD4KCoNkY11McCe8BenwNYB', 'USDT',   6),
            ('7vfCXTUXx5WJV5JADk17DUJ4ksgau7utNKj4b963voxs', 'WETH',   8),
            ('mSoLzYCxHdYgdzU16g5QSh3i5K3z3KZK7ytfqcJm7So',  'mSOL',   9),
            ('JUPyiwrYJFskUPiHa7hkeR8VUtAeFoSYbKedZNsDvCN',  'JUP',    6),
            ('DezXAZ8z7PnrnRJjz3wXBoRgixCa6xjnB7YaB1pPB263', 'BONK',   5),
            ('7dHbWXmci3dT8UFYWYZweBLXgycu7Y3iL6trKn1Y7ARj', 'stSOL',  9),
            ('RLBxxFkseAZ4RgJH3Sqn8jXxhmGoz9jWxDNJMh8pL7a',  'RLBB',   2),
            ('HZ1JovNiVvGrGNiiYvEozEVgZ58xaU3RKwX8eACQBCt3', 'PYTH',   6)
    ) AS t(mint_address, symbol, decimals)
),

-- Step 2: Get all SPL token transfers for target tokens in the last 30 days.
-- Using the decoded SPL token transfer events table.
token_transfers AS (
    SELECT
        tt.mint_address,
        tt.symbol,
        tt.decimals,
        tr.block_time,
        tr.tx_id,
        tr."from"                                           AS sender,
        tr."to"                                             AS receiver,
        CAST(tr.amount AS DOUBLE) / POWER(10, tt.decimals)  AS amount_tokens,
        -- Convert to USD
        CAST(tr.amount AS DOUBLE) / POWER(10, tt.decimals)
            * COALESCE(p.price, 0)                          AS amount_usd
    FROM spl_token_solana.spl_token_evt_transfer tr
    INNER JOIN target_tokens tt
        ON tr.token_mint_address = tt.mint_address
    LEFT JOIN prices.usd p
        ON p.contract_address = CAST(tt.mint_address AS VARBINARY)
        AND p.blockchain = 'solana'
        AND p.minute = DATE_TRUNC('minute', tr.block_time)
    WHERE tr.block_time >= NOW() - INTERVAL '30' DAY
      AND CAST(tr.amount AS DOUBLE) > 0
),

-- Step 3: Calculate transfer volume metrics per token.
volume_metrics AS (
    SELECT
        mint_address,
        symbol,
        SUM(amount_usd)                                     AS transfer_volume_usd,
        COUNT(*)                                            AS transfer_count,
        AVG(amount_usd)                                     AS avg_transfer_usd,
        COUNT(DISTINCT sender) + COUNT(DISTINCT receiver)   AS unique_wallets_total,
        -- Daily active wallets (average per day)
        (COUNT(DISTINCT sender) + COUNT(DISTINCT receiver)) / 30.0
                                                            AS daily_active_wallets
    FROM token_transfers
    GROUP BY mint_address, symbol
),

-- Step 4: Estimate circulating market cap.
-- We approximate by summing all positive balances at current prices.
-- A more accurate approach would use a token supply API, but this works
-- for relative comparisons.
holder_balances AS (
    SELECT
        mint_address,
        receiver                                            AS holder,
        SUM(amount_tokens)                                  AS net_balance
    FROM (
        -- Inflows
        SELECT mint_address, receiver, amount_tokens
        FROM token_transfers

        UNION ALL

        -- Outflows (negative)
        SELECT mint_address, sender AS receiver, -amount_tokens
        FROM token_transfers
    ) flows
    GROUP BY mint_address, receiver
    HAVING SUM(amount_tokens) > 0
),

market_cap_estimate AS (
    SELECT
        hb.mint_address,
        COUNT(DISTINCT hb.holder)                           AS holder_count,
        SUM(hb.net_balance) * COALESCE(p.price, 0)         AS market_cap_usd
    FROM holder_balances hb
    LEFT JOIN target_tokens tt ON hb.mint_address = tt.mint_address
    LEFT JOIN prices.usd p
        ON p.contract_address = CAST(tt.mint_address AS VARBINARY)
        AND p.blockchain = 'solana'
        AND p.minute = DATE_TRUNC('minute', NOW())
    GROUP BY hb.mint_address, p.price
),

-- Step 5: Calculate a simple Gini coefficient approximation.
-- Measures holder concentration. We use the top-10% share as a proxy.
holder_distribution AS (
    SELECT
        mint_address,
        holder,
        net_balance,
        -- Rank holders by balance within each token
        PERCENT_RANK() OVER (
            PARTITION BY mint_address ORDER BY net_balance
        )                                                   AS pct_rank
    FROM holder_balances
),

gini_proxy AS (
    SELECT
        mint_address,
        -- Top 10% holders' share of total supply
        SUM(CASE WHEN pct_rank >= 0.9 THEN net_balance ELSE 0 END)
            / NULLIF(SUM(net_balance), 0)                   AS top_10pct_share
    FROM holder_distribution
    GROUP BY mint_address
)

-- Step 6: Final output -- velocity calculation and categorization.
SELECT
    vm.mint_address                                         AS token_mint,
    vm.symbol                                               AS token_symbol,
    -- Token velocity = transfer volume / market cap
    -- Higher velocity = more transactional use; lower = more holding
    ROUND(
        vm.transfer_volume_usd / NULLIF(mc.market_cap_usd, 0), 4
    )                                                       AS token_velocity,
    ROUND(vm.transfer_volume_usd, 2)                        AS transfer_volume_usd,
    ROUND(mc.market_cap_usd, 2)                             AS market_cap_usd,
    mc.holder_count,
    ROUND(vm.daily_active_wallets, 0)                       AS daily_active_wallets,
    vm.transfer_count,
    ROUND(vm.avg_transfer_usd, 2)                           AS avg_transfer_usd,
    -- Velocity classification
    CASE
        WHEN vm.transfer_volume_usd / NULLIF(mc.market_cap_usd, 0) > 5
            THEN 'High Utility'       -- token changes hands frequently
        WHEN vm.transfer_volume_usd / NULLIF(mc.market_cap_usd, 0) > 1
            THEN 'Medium Utility'     -- moderate turnover
        WHEN vm.transfer_volume_usd / NULLIF(mc.market_cap_usd, 0) > 0.3
            THEN 'Low Utility'        -- mostly held
        ELSE 'Speculative / Dormant'  -- very low turnover relative to cap
    END                                                     AS velocity_category,
    -- Gini proxy: top 10% share (1.0 = fully concentrated)
    ROUND(COALESCE(gp.top_10pct_share, 0), 4)              AS gini_coefficient
FROM volume_metrics vm
LEFT JOIN market_cap_estimate mc
    ON vm.mint_address = mc.mint_address
LEFT JOIN gini_proxy gp
    ON vm.mint_address = gp.mint_address
WHERE mc.market_cap_usd > 0
ORDER BY token_velocity DESC;
