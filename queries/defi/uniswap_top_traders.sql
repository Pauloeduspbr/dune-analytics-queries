-- ============================================================================
-- Title:       Uniswap V3 Top Traders by Volume (Last 30 Days)
-- Description: Identifies the highest-volume traders on Uniswap V3 across all
--              pools on Ethereum mainnet. Calculates total volume, trade count,
--              average trade size, and an estimated PnL based on entry/exit
--              prices within the lookback window.
-- Data Source: Dune Analytics (DuneSQL)
--              - uniswap_v3_ethereum.Pair_evt_Swap (decoded swap events)
--              - prices.usd (minute-level token prices)
--              - tokens.erc20 (token metadata)
-- Expected Output Columns:
--   trader_address   -- wallet address of the trader
--   total_volume_usd -- total swap volume in USD
--   trade_count      -- number of swaps executed
--   unique_pools     -- distinct pools traded on
--   avg_trade_size   -- average swap size in USD
--   largest_trade    -- single largest trade in USD
--   buy_volume_usd   -- volume of buy-side swaps
--   sell_volume_usd  -- volume of sell-side swaps
--   estimated_pnl    -- rough PnL estimate based on buy/sell price differences
--   last_trade_time  -- timestamp of most recent trade
-- ============================================================================

-- Step 1: Extract all Uniswap V3 swap events within the lookback window.
-- Each swap has two token amounts (amount0 and amount1). We normalize both
-- sides to USD using the prices.usd feed joined at minute granularity.
WITH swap_events AS (
    SELECT
        s.evt_tx_hash,
        s.evt_block_time,
        -- The sender is the router; we need the 'recipient' as the actual trader
        -- For taker identification, we join to the transaction's 'from' address
        tx."from"                                           AS trader_address,
        s.contract_address                                  AS pool_address,
        -- Token amounts: amount0 and amount1 can be positive or negative
        -- Positive = token flowing into the pool, Negative = token flowing out
        s.amount0,
        s.amount1,
        -- Pool token references
        p.token0,
        p.token1,
        t0.symbol                                           AS token0_symbol,
        t1.symbol                                           AS token1_symbol,
        t0.decimals                                         AS token0_decimals,
        t1.decimals                                         AS token1_decimals
    FROM uniswap_v3_ethereum.Pair_evt_Swap s
    -- Join to the pool factory to get token0/token1 addresses
    INNER JOIN uniswap_v3_ethereum.Factory_evt_PoolCreated p
        ON s.contract_address = p.pool
    -- Token metadata for decimal normalization
    LEFT JOIN tokens.erc20 t0
        ON p.token0 = t0.contract_address
        AND t0.blockchain = 'ethereum'
    LEFT JOIN tokens.erc20 t1
        ON p.token1 = t1.contract_address
        AND t1.blockchain = 'ethereum'
    -- Join the originating transaction to get the real sender
    INNER JOIN ethereum.transactions tx
        ON s.evt_tx_hash = tx.hash
        AND tx.block_time >= NOW() - INTERVAL '30' DAY
    WHERE s.evt_block_time >= NOW() - INTERVAL '30' DAY
),

-- Step 2: Price each side of every swap in USD.
-- We join prices at minute-level granularity using date_trunc.
swap_with_prices AS (
    SELECT
        se.trader_address,
        se.evt_block_time,
        se.pool_address,
        se.token0_symbol,
        se.token1_symbol,
        -- Normalize token amounts using their decimal places
        ABS(se.amount0) / POWER(10, COALESCE(se.token0_decimals, 18))
            AS amount0_normalized,
        ABS(se.amount1) / POWER(10, COALESCE(se.token1_decimals, 18))
            AS amount1_normalized,
        -- USD value of each side
        ABS(se.amount0) / POWER(10, COALESCE(se.token0_decimals, 18))
            * COALESCE(pr0.price, 0)                        AS amount0_usd,
        ABS(se.amount1) / POWER(10, COALESCE(se.token1_decimals, 18))
            * COALESCE(pr1.price, 0)                        AS amount1_usd,
        -- Determine trade direction: if amount0 < 0, trader received token0 (buy token0)
        CASE WHEN se.amount0 < 0 THEN 'BUY_TOKEN0' ELSE 'SELL_TOKEN0' END
            AS direction
    FROM swap_events se
    -- Minute-level price for token0
    LEFT JOIN prices.usd pr0
        ON pr0.contract_address = se.token0
        AND pr0.blockchain = 'ethereum'
        AND pr0.minute = DATE_TRUNC('minute', se.evt_block_time)
    -- Minute-level price for token1
    LEFT JOIN prices.usd pr1
        ON pr1.contract_address = se.token1
        AND pr1.blockchain = 'ethereum'
        AND pr1.minute = DATE_TRUNC('minute', se.evt_block_time)
),

-- Step 3: Calculate per-swap volume as the maximum USD value of either side.
-- We take the max because one side might have a missing price feed.
swap_volumes AS (
    SELECT
        trader_address,
        evt_block_time,
        pool_address,
        -- Use the greater of the two sides as the swap volume
        GREATEST(amount0_usd, amount1_usd)                 AS swap_volume_usd,
        -- Classify as buy or sell volume based on direction
        CASE
            WHEN direction = 'BUY_TOKEN0'
            THEN GREATEST(amount0_usd, amount1_usd)
            ELSE 0
        END                                                 AS buy_volume,
        CASE
            WHEN direction = 'SELL_TOKEN0'
            THEN GREATEST(amount0_usd, amount1_usd)
            ELSE 0
        END                                                 AS sell_volume
    FROM swap_with_prices
    -- Filter out swaps where we couldn't price either side
    WHERE GREATEST(amount0_usd, amount1_usd) > 0
),

-- Step 4: Aggregate per trader.
trader_stats AS (
    SELECT
        trader_address,
        SUM(swap_volume_usd)                                AS total_volume_usd,
        COUNT(*)                                            AS trade_count,
        COUNT(DISTINCT pool_address)                        AS unique_pools,
        AVG(swap_volume_usd)                                AS avg_trade_size,
        MAX(swap_volume_usd)                                AS largest_trade,
        SUM(buy_volume)                                     AS buy_volume_usd,
        SUM(sell_volume)                                    AS sell_volume_usd,
        -- Rough PnL proxy: sell volume minus buy volume
        -- Positive means net selling (took profit), negative means net accumulation
        SUM(sell_volume) - SUM(buy_volume)                  AS estimated_pnl,
        MAX(evt_block_time)                                 AS last_trade_time
    FROM swap_volumes
    GROUP BY trader_address
)

-- Step 5: Final output ranked by total volume.
-- Filter out known router/aggregator contracts to focus on real traders.
SELECT
    trader_address,
    ROUND(total_volume_usd, 2)                              AS total_volume_usd,
    trade_count,
    unique_pools,
    ROUND(avg_trade_size, 2)                                AS avg_trade_size,
    ROUND(largest_trade, 2)                                 AS largest_trade,
    ROUND(buy_volume_usd, 2)                                AS buy_volume_usd,
    ROUND(sell_volume_usd, 2)                               AS sell_volume_usd,
    ROUND(estimated_pnl, 2)                                 AS estimated_pnl,
    last_trade_time
FROM trader_stats
-- Exclude known router contracts (1inch, Paraswap, 0x, Cowswap solvers, etc.)
WHERE trader_address NOT IN (
    0x1111111254EEB25477B68fb85Ed929f73A960582, -- 1inch v5 Router
    0xDEF171Fe48CF0115B1d80b88dc8eAB59176FEe57, -- Paraswap v5
    0xDef1C0ded9bec7F1a1670819833240f027b25EfF, -- 0x Exchange Proxy
    0x9008D19f58AAbD9eD0D60971565AA8510560ab41  -- CoW Protocol
)
-- Only include traders with meaningful activity (at least 5 trades)
AND trade_count >= 5
ORDER BY total_volume_usd DESC
LIMIT 100;
