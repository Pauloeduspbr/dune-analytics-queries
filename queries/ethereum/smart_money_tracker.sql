-- ============================================================================
-- Title:       Smart Money Tracker - Wallets That Buy Before Price Pumps
-- Description: Identifies wallets that consistently purchase tokens before
--              significant price increases. Uses a lookforward window to check
--              if a wallet's buy preceded a 20%+ price increase within 7 days.
--              Wallets with high "win rates" are classified as smart money.
--              Useful for generating alpha signals and copy-trading strategies.
-- Data Source: Dune Analytics (DuneSQL)
--              - dex.trades (aggregated DEX trades across protocols)
--              - prices.usd (token price feeds)
--              - tokens.erc20 (token metadata)
-- Expected Output Columns:
--   wallet_address      -- smart money wallet
--   tokens_traded       -- number of distinct tokens traded
--   total_buys          -- total buy transactions
--   winning_buys        -- buys followed by 20%+ price increase within 7d
--   win_rate_pct        -- winning_buys / total_buys * 100
--   avg_return_pct      -- average 7-day return after their buys
--   best_trade_return   -- highest single-trade return
--   total_volume_usd    -- total trading volume
--   avg_buy_size_usd    -- average purchase size
--   conviction_score    -- composite score ranking smart money quality
--   last_active         -- most recent trade timestamp
-- ============================================================================

-- Step 1: Pull all DEX buy trades from the last 90 days.
-- We focus on buys (token_bought) and track what happened to the price after.
WITH dex_buys AS (
    SELECT
        d.taker                                             AS wallet_address,
        d.token_bought_address,
        t.symbol                                            AS token_symbol,
        d.block_time                                        AS buy_time,
        d.amount_usd                                        AS buy_amount_usd,
        d.token_bought_amount / POWER(10, COALESCE(t.decimals, 18))
                                                            AS tokens_received,
        -- Price at time of purchase (USD per token)
        d.amount_usd / NULLIF(
            d.token_bought_amount / POWER(10, COALESCE(t.decimals, 18)),
            0
        )                                                   AS buy_price_usd,
        d.tx_hash
    FROM dex.trades d
    LEFT JOIN tokens.erc20 t
        ON d.token_bought_address = t.contract_address
        AND t.blockchain = 'ethereum'
    WHERE d.block_time >= NOW() - INTERVAL '90' DAY
      AND d.blockchain = 'ethereum'
      -- Minimum trade size to filter out dust
      AND d.amount_usd >= 500
      -- Exclude stablecoin buys (not interesting for price analysis)
      AND d.token_bought_address NOT IN (
          0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48, -- USDC
          0xdAC17F958D2ee523a2206206994597C13D831ec7, -- USDT
          0x6B175474E89094C44Da98b954EedeAC495271d0F, -- DAI
          0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2  -- WETH (wrapping, not a trade)
      )
),

-- Step 2: Get the price 7 days after each buy to calculate forward returns.
-- We join the prices table at buy_time + 7 days.
buys_with_forward_price AS (
    SELECT
        db.*,
        -- Price 7 days after the buy
        p7.price                                            AS price_7d_later,
        -- 7-day return percentage
        CASE
            WHEN db.buy_price_usd > 0 AND p7.price IS NOT NULL
            THEN (p7.price - db.buy_price_usd) / db.buy_price_usd * 100
            ELSE NULL
        END                                                 AS return_7d_pct,
        -- Did the price increase by 20%+ within 7 days?
        CASE
            WHEN db.buy_price_usd > 0 AND p7.price IS NOT NULL
                 AND (p7.price - db.buy_price_usd) / db.buy_price_usd >= 0.20
            THEN 1
            ELSE 0
        END                                                 AS is_winning_buy
    FROM dex_buys db
    LEFT JOIN prices.usd p7
        ON p7.contract_address = db.token_bought_address
        AND p7.blockchain = 'ethereum'
        -- Look at the price exactly 7 days later
        AND p7.minute = DATE_TRUNC('minute', db.buy_time + INTERVAL '7' DAY)
),

-- Step 3: Also check the maximum price within the 7-day window.
-- This captures wallets that bought before a pump even if the price came back down.
buys_with_max_price AS (
    SELECT
        bwf.*,
        -- Find the max price the token hit in the 7 days after the buy
        (
            SELECT MAX(p_max.price)
            FROM prices.usd p_max
            WHERE p_max.contract_address = bwf.token_bought_address
              AND p_max.blockchain = 'ethereum'
              AND p_max.minute BETWEEN DATE_TRUNC('minute', bwf.buy_time)
                                    AND DATE_TRUNC('minute', bwf.buy_time + INTERVAL '7' DAY)
        )                                                   AS max_price_7d,
        CASE
            WHEN bwf.buy_price_usd > 0 THEN
                ((SELECT MAX(p_max.price)
                  FROM prices.usd p_max
                  WHERE p_max.contract_address = bwf.token_bought_address
                    AND p_max.blockchain = 'ethereum'
                    AND p_max.minute BETWEEN DATE_TRUNC('minute', bwf.buy_time)
                                          AND DATE_TRUNC('minute', bwf.buy_time + INTERVAL '7' DAY)
                ) - bwf.buy_price_usd) / bwf.buy_price_usd * 100
            ELSE 0
        END                                                 AS max_return_7d_pct
    FROM buys_with_forward_price bwf
),

-- Step 4: Aggregate per wallet -- compute win rates and average returns.
wallet_stats AS (
    SELECT
        wallet_address,
        COUNT(DISTINCT token_bought_address)                AS tokens_traded,
        COUNT(*)                                            AS total_buys,
        SUM(is_winning_buy)                                 AS winning_buys,
        -- Win rate: what percentage of buys preceded a 20%+ pump
        ROUND(
            SUM(is_winning_buy) * 100.0 / NULLIF(COUNT(*), 0), 2
        )                                                   AS win_rate_pct,
        -- Average 7-day return across all their buys
        ROUND(AVG(return_7d_pct), 2)                        AS avg_return_pct,
        -- Best single trade
        ROUND(MAX(max_return_7d_pct), 2)                    AS best_trade_return,
        -- Volume metrics
        SUM(buy_amount_usd)                                 AS total_volume_usd,
        AVG(buy_amount_usd)                                 AS avg_buy_size_usd,
        MAX(buy_time)                                       AS last_active
    FROM buys_with_max_price
    WHERE return_7d_pct IS NOT NULL  -- only count trades where we have forward price data
    GROUP BY wallet_address
    -- Minimum sample size: at least 10 trades to be statistically meaningful
    HAVING COUNT(*) >= 10
)

-- Step 5: Final output with conviction score.
-- The conviction score combines win rate, consistency, and volume to rank
-- wallets by how "smart" their money appears to be.
SELECT
    wallet_address,
    tokens_traded,
    total_buys,
    winning_buys,
    win_rate_pct,
    avg_return_pct,
    best_trade_return,
    ROUND(total_volume_usd, 2)                              AS total_volume_usd,
    ROUND(avg_buy_size_usd, 2)                              AS avg_buy_size_usd,
    -- Conviction Score (0-100):
    --   40% weight on win rate (normalized to 0-40)
    --   30% weight on average return (capped at 30)
    --   20% weight on sample size / consistency (more trades = higher confidence)
    --   10% weight on diversity (trading multiple tokens, not just one lucky pick)
    CAST(ROUND(
        -- Win rate component (0-40): 60%+ win rate gets max score
        LEAST(40, win_rate_pct * 0.67)
        -- Return component (0-30): 50%+ avg return gets max score
        + LEAST(30, GREATEST(0, avg_return_pct) * 0.6)
        -- Sample size component (0-20): 50+ trades gets max score
        + LEAST(20, total_buys * 0.4)
        -- Diversity component (0-10): 10+ different tokens gets max score
        + LEAST(10, tokens_traded * 1.0)
    , 0) AS INTEGER)                                        AS conviction_score,
    last_active
FROM wallet_stats
-- Filter for wallets that show genuine edge (not just random)
WHERE win_rate_pct >= 30     -- at least 30% of buys lead to 20%+ gains
  AND avg_return_pct > 0     -- positive average return
  AND total_volume_usd > 5000 -- meaningful capital deployed
ORDER BY
    -- Primary sort: conviction score
    ROUND(
        LEAST(40, win_rate_pct * 0.67)
        + LEAST(30, GREATEST(0, avg_return_pct) * 0.6)
        + LEAST(20, total_buys * 0.4)
        + LEAST(10, tokens_traded * 1.0)
    , 0) DESC
LIMIT 200;
