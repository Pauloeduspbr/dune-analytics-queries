-- ============================================================================
-- Title:       Uniswap V3 Liquidity Pool Performance Analysis
-- Description: Comprehensive analysis of Uniswap V3 liquidity pool performance
--              including TVL, trading volume, fees generated, fee APR, capital
--              efficiency ratio, and an approximation of impermanent loss for
--              major pools over the trailing 30-day window.
-- Data Source: Dune Analytics (DuneSQL)
--              - uniswap_v3_ethereum.Pair_evt_Swap (swap events for volume/fees)
--              - uniswap_v3_ethereum.Pair_evt_Mint (liquidity additions)
--              - uniswap_v3_ethereum.Pair_evt_Burn (liquidity removals)
--              - uniswap_v3_ethereum.Factory_evt_PoolCreated (pool metadata)
--              - prices.usd (token price feeds)
--              - tokens.erc20 (token decimals and symbols)
-- Expected Output Columns:
--   pool_address       -- contract address of the pool
--   pool_name          -- human-readable pool label (e.g., "WETH/USDC 0.05%")
--   fee_tier           -- pool fee tier in basis points
--   tvl_usd            -- estimated total value locked in USD
--   volume_30d_usd     -- 30-day trading volume in USD
--   fees_30d_usd       -- 30-day fees generated in USD
--   fee_apr_pct        -- annualized fee return as percentage of TVL
--   capital_efficiency  -- volume-to-TVL ratio (higher = more efficient)
--   il_estimate_pct    -- estimated impermanent loss percentage
--   unique_lps         -- count of distinct liquidity providers
--   unique_traders     -- count of distinct traders
-- ============================================================================

-- Step 1: Get pool metadata -- token pair, fee tier, creation date.
WITH pool_meta AS (
    SELECT
        p.pool                                              AS pool_address,
        p.token0,
        p.token1,
        p.fee                                               AS fee_tier_raw,
        -- Fee tier as human-readable percentage (e.g., 3000 -> 0.30%)
        CAST(p.fee AS DOUBLE) / 10000                       AS fee_pct,
        t0.symbol                                           AS token0_symbol,
        t1.symbol                                           AS token1_symbol,
        t0.decimals                                         AS token0_decimals,
        t1.decimals                                         AS token1_decimals,
        CONCAT(t0.symbol, '/', t1.symbol, ' ',
               CAST(CAST(p.fee AS DOUBLE) / 10000 AS VARCHAR), '%')
                                                            AS pool_name
    FROM uniswap_v3_ethereum.Factory_evt_PoolCreated p
    LEFT JOIN tokens.erc20 t0
        ON p.token0 = t0.contract_address AND t0.blockchain = 'ethereum'
    LEFT JOIN tokens.erc20 t1
        ON p.token1 = t1.contract_address AND t1.blockchain = 'ethereum'
),

-- Step 2: Calculate 30-day swap volume and fees per pool.
-- Fees are derived from volume * fee_tier since Uniswap V3 fees are
-- deducted from the input amount of each swap.
swap_metrics AS (
    SELECT
        s.contract_address                                  AS pool_address,
        COUNT(*)                                            AS swap_count,
        COUNT(DISTINCT tx."from")                           AS unique_traders,
        -- Volume: sum of the USD value of each swap (take the max-priced side)
        SUM(
            GREATEST(
                ABS(s.amount0) / POWER(10, COALESCE(pm.token0_decimals, 18))
                    * COALESCE(pr0.price, 0),
                ABS(s.amount1) / POWER(10, COALESCE(pm.token1_decimals, 18))
                    * COALESCE(pr1.price, 0)
            )
        )                                                   AS volume_30d_usd
    FROM uniswap_v3_ethereum.Pair_evt_Swap s
    INNER JOIN pool_meta pm
        ON s.contract_address = pm.pool_address
    INNER JOIN ethereum.transactions tx
        ON s.evt_tx_hash = tx.hash
        AND tx.block_time >= NOW() - INTERVAL '30' DAY
    LEFT JOIN prices.usd pr0
        ON pr0.contract_address = pm.token0
        AND pr0.blockchain = 'ethereum'
        AND pr0.minute = DATE_TRUNC('minute', s.evt_block_time)
    LEFT JOIN prices.usd pr1
        ON pr1.contract_address = pm.token1
        AND pr1.blockchain = 'ethereum'
        AND pr1.minute = DATE_TRUNC('minute', s.evt_block_time)
    WHERE s.evt_block_time >= NOW() - INTERVAL '30' DAY
    GROUP BY s.contract_address
),

-- Step 3: Estimate current TVL from net mint/burn liquidity over time.
-- This is a simplification: real TVL requires tick-level accounting.
-- We approximate by summing all mint amounts minus burn amounts and pricing
-- the net at current prices.
liquidity_events AS (
    SELECT
        contract_address                                    AS pool_address,
        -- Mint events add liquidity
        SUM(ABS(amount0)) / POWER(10, COALESCE(pm.token0_decimals, 18))
                                                            AS net_token0,
        SUM(ABS(amount1)) / POWER(10, COALESCE(pm.token1_decimals, 18))
                                                            AS net_token1,
        COUNT(DISTINCT owner)                               AS unique_lps
    FROM uniswap_v3_ethereum.Pair_evt_Mint m
    INNER JOIN pool_meta pm
        ON m.contract_address = pm.pool_address
    GROUP BY m.contract_address, pm.token0_decimals, pm.token1_decimals
),

-- Subtract burned (removed) liquidity
burned_liquidity AS (
    SELECT
        contract_address                                    AS pool_address,
        SUM(ABS(amount0)) / POWER(10, COALESCE(pm.token0_decimals, 18))
                                                            AS burned_token0,
        SUM(ABS(amount1)) / POWER(10, COALESCE(pm.token1_decimals, 18))
                                                            AS burned_token1
    FROM uniswap_v3_ethereum.Pair_evt_Burn b
    INNER JOIN pool_meta pm
        ON b.contract_address = pm.pool_address
    GROUP BY b.contract_address, pm.token0_decimals, pm.token1_decimals
),

-- Net TVL in token terms, then priced at current market prices
tvl_estimate AS (
    SELECT
        le.pool_address,
        le.unique_lps,
        -- Net token balances (minted minus burned)
        (le.net_token0 - COALESCE(bl.burned_token0, 0))
            * COALESCE(pr0.price, 0)                        AS tvl_token0_usd,
        (le.net_token1 - COALESCE(bl.burned_token1, 0))
            * COALESCE(pr1.price, 0)                        AS tvl_token1_usd
    FROM liquidity_events le
    LEFT JOIN burned_liquidity bl
        ON le.pool_address = bl.pool_address
    LEFT JOIN pool_meta pm
        ON le.pool_address = pm.pool_address
    -- Current prices: use the most recent minute available
    LEFT JOIN prices.usd pr0
        ON pr0.contract_address = pm.token0
        AND pr0.blockchain = 'ethereum'
        AND pr0.minute = DATE_TRUNC('minute', NOW())
    LEFT JOIN prices.usd pr1
        ON pr1.contract_address = pm.token1
        AND pr1.blockchain = 'ethereum'
        AND pr1.minute = DATE_TRUNC('minute', NOW())
),

-- Step 4: Calculate impermanent loss approximation.
-- IL is computed by comparing the price ratio at period start vs. now.
-- Formula: IL = 2 * sqrt(price_ratio) / (1 + price_ratio) - 1
-- where price_ratio = current_price / initial_price of token0 in token1 terms.
price_change AS (
    SELECT
        pm.pool_address,
        -- Price at start of period
        first_pr0.price / NULLIF(first_pr1.price, 0)       AS initial_ratio,
        -- Price now
        curr_pr0.price / NULLIF(curr_pr1.price, 0)         AS current_ratio
    FROM pool_meta pm
    LEFT JOIN prices.usd first_pr0
        ON first_pr0.contract_address = pm.token0
        AND first_pr0.blockchain = 'ethereum'
        AND first_pr0.minute = DATE_TRUNC('minute', NOW() - INTERVAL '30' DAY)
    LEFT JOIN prices.usd first_pr1
        ON first_pr1.contract_address = pm.token1
        AND first_pr1.blockchain = 'ethereum'
        AND first_pr1.minute = DATE_TRUNC('minute', NOW() - INTERVAL '30' DAY)
    LEFT JOIN prices.usd curr_pr0
        ON curr_pr0.contract_address = pm.token0
        AND curr_pr0.blockchain = 'ethereum'
        AND curr_pr0.minute = DATE_TRUNC('minute', NOW())
    LEFT JOIN prices.usd curr_pr1
        ON curr_pr1.contract_address = pm.token1
        AND curr_pr1.blockchain = 'ethereum'
        AND curr_pr1.minute = DATE_TRUNC('minute', NOW())
),

il_calculation AS (
    SELECT
        pool_address,
        -- price_ratio = current / initial
        CASE
            WHEN initial_ratio > 0 AND current_ratio > 0
            THEN current_ratio / initial_ratio
            ELSE 1  -- no price change if data missing
        END AS price_ratio
    FROM price_change
)

-- Step 5: Combine all metrics into the final output.
SELECT
    pm.pool_address,
    pm.pool_name,
    pm.fee_tier_raw                                         AS fee_tier_bps,
    -- TVL
    ROUND(COALESCE(tvl.tvl_token0_usd + tvl.tvl_token1_usd, 0), 2)
                                                            AS tvl_usd,
    -- 30-day volume
    ROUND(COALESCE(sm.volume_30d_usd, 0), 2)               AS volume_30d_usd,
    -- 30-day fees = volume * fee percentage
    ROUND(COALESCE(sm.volume_30d_usd * pm.fee_pct / 100, 0), 2)
                                                            AS fees_30d_usd,
    -- Annualized fee APR = (fees_30d / tvl) * (365/30) * 100
    CASE
        WHEN COALESCE(tvl.tvl_token0_usd + tvl.tvl_token1_usd, 0) > 0
        THEN ROUND(
            (sm.volume_30d_usd * pm.fee_pct / 100)
            / (tvl.tvl_token0_usd + tvl.tvl_token1_usd)
            * (365.0 / 30.0) * 100, 2
        )
        ELSE 0
    END                                                     AS fee_apr_pct,
    -- Capital efficiency: how many dollars of volume per dollar of TVL
    CASE
        WHEN COALESCE(tvl.tvl_token0_usd + tvl.tvl_token1_usd, 0) > 0
        THEN ROUND(
            sm.volume_30d_usd
            / (tvl.tvl_token0_usd + tvl.tvl_token1_usd), 2
        )
        ELSE 0
    END                                                     AS capital_efficiency,
    -- Impermanent loss estimate using the IL formula
    ROUND(
        (2 * SQRT(il.price_ratio) / (1 + il.price_ratio) - 1) * 100, 4
    )                                                       AS il_estimate_pct,
    COALESCE(tvl.unique_lps, 0)                             AS unique_lps,
    COALESCE(sm.unique_traders, 0)                          AS unique_traders
FROM pool_meta pm
LEFT JOIN swap_metrics sm
    ON pm.pool_address = sm.pool_address
LEFT JOIN tvl_estimate tvl
    ON pm.pool_address = tvl.pool_address
LEFT JOIN il_calculation il
    ON pm.pool_address = il.pool_address
-- Only show pools with meaningful activity
WHERE COALESCE(sm.volume_30d_usd, 0) > 10000
ORDER BY volume_30d_usd DESC
LIMIT 50;
