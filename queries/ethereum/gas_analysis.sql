-- ============================================================================
-- Title:       Ethereum Gas Fee Analysis & Optimization Guide
-- Description: Comprehensive gas fee analysis including hourly/daily averages,
--              gas price distribution, top gas-consuming contracts (gas guzzlers),
--              optimal transaction timing windows, and EIP-1559 base fee dynamics.
--              Helps users minimize transaction costs by identifying low-fee periods.
-- Data Source: Dune Analytics (DuneSQL)
--              - ethereum.transactions (raw transaction data with gas fields)
--              - ethereum.blocks (block-level base fee and gas used)
-- Expected Output Columns:
--   Section 1 (Hourly): hour_of_day, avg_gas_price_gwei, median_gas_gwei,
--                        avg_base_fee_gwei, avg_priority_fee_gwei, tx_count,
--                        cost_rating
--   Section 2 (Guzzlers): contract_address, label, total_gas_used,
--                          total_fees_eth, pct_of_block_space, tx_count
--   Section 3 (Optimal): day_of_week, cheapest_hour, avg_gas_gwei,
--                          potential_savings_pct
-- ============================================================================


-- ===========================================================================
-- SECTION 1: Hourly Gas Price Analysis (Last 7 Days)
-- Identifies the cheapest hours to transact on Ethereum.
-- ===========================================================================

WITH hourly_gas AS (
    SELECT
        -- Extract hour in UTC for pattern analysis
        HOUR(block_time)                                    AS hour_of_day,
        -- Gas price in Gwei (1 Gwei = 1e9 Wei)
        CAST(gas_price AS DOUBLE) / 1e9                     AS gas_price_gwei,
        -- EIP-1559 decomposition
        CAST(b.base_fee_per_gas AS DOUBLE) / 1e9            AS base_fee_gwei,
        -- Priority fee = total gas price - base fee
        (CAST(t.gas_price AS DOUBLE) - CAST(b.base_fee_per_gas AS DOUBLE))
            / 1e9                                           AS priority_fee_gwei,
        t.gas_used,
        t.hash
    FROM ethereum.transactions t
    INNER JOIN ethereum.blocks b
        ON t.block_number = b.number
    WHERE t.block_time >= NOW() - INTERVAL '7' DAY
      AND t.gas_price > 0
),

hourly_summary AS (
    SELECT
        hour_of_day,
        ROUND(AVG(gas_price_gwei), 2)                       AS avg_gas_price_gwei,
        ROUND(APPROX_PERCENTILE(gas_price_gwei, 0.5), 2)   AS median_gas_gwei,
        ROUND(APPROX_PERCENTILE(gas_price_gwei, 0.10), 2)  AS p10_gas_gwei,
        ROUND(APPROX_PERCENTILE(gas_price_gwei, 0.90), 2)  AS p90_gas_gwei,
        ROUND(AVG(base_fee_gwei), 2)                        AS avg_base_fee_gwei,
        ROUND(AVG(priority_fee_gwei), 2)                    AS avg_priority_fee_gwei,
        COUNT(DISTINCT hash)                                AS tx_count
    FROM hourly_gas
    GROUP BY hour_of_day
),

-- Rank hours by average gas price to classify them
hourly_ranked AS (
    SELECT
        *,
        PERCENT_RANK() OVER (ORDER BY avg_gas_price_gwei)   AS cost_percentile
    FROM hourly_summary
)

SELECT
    hour_of_day,
    avg_gas_price_gwei,
    median_gas_gwei,
    p10_gas_gwei,
    p90_gas_gwei,
    avg_base_fee_gwei,
    avg_priority_fee_gwei,
    tx_count,
    -- Human-readable cost rating
    CASE
        WHEN cost_percentile <= 0.25 THEN 'CHEAP - Best time to transact'
        WHEN cost_percentile <= 0.50 THEN 'MODERATE - Reasonable fees'
        WHEN cost_percentile <= 0.75 THEN 'EXPENSIVE - Consider waiting'
        ELSE 'PEAK - Avoid if possible'
    END                                                     AS cost_rating
FROM hourly_ranked
ORDER BY hour_of_day;


-- ===========================================================================
-- SECTION 2: Top Gas-Consuming Contracts (Gas Guzzlers) - Last 7 Days
-- Identifies which contracts consume the most block space.
-- ===========================================================================

-- WITH gas_guzzlers AS (
--     SELECT
--         t.to                                                AS contract_address,
--         -- Try to resolve known contract names
--         COALESCE(
--             labels.get(t.to, 'ethereum'),
--             CAST(t.to AS VARCHAR)
--         )                                                   AS label,
--         SUM(CAST(t.gas_used AS DOUBLE))                     AS total_gas_used,
--         SUM(CAST(t.gas_used AS DOUBLE) * CAST(t.gas_price AS DOUBLE))
--             / 1e18                                          AS total_fees_eth,
--         COUNT(*)                                            AS tx_count,
--         AVG(CAST(t.gas_used AS DOUBLE))                     AS avg_gas_per_tx
--     FROM ethereum.transactions t
--     WHERE t.block_time >= NOW() - INTERVAL '7' DAY
--       AND t.to IS NOT NULL  -- exclude contract creations
--     GROUP BY t.to
-- ),
--
-- total_gas AS (
--     SELECT SUM(total_gas_used) AS network_total_gas
--     FROM gas_guzzlers
-- )
--
-- SELECT
--     gg.contract_address,
--     gg.label,
--     gg.total_gas_used,
--     ROUND(gg.total_fees_eth, 4)                             AS total_fees_eth,
--     ROUND(gg.total_gas_used / tg.network_total_gas * 100, 2)
--                                                             AS pct_of_block_space,
--     gg.tx_count,
--     ROUND(gg.avg_gas_per_tx, 0)                             AS avg_gas_per_tx
-- FROM gas_guzzlers gg
-- CROSS JOIN total_gas tg
-- ORDER BY gg.total_gas_used DESC
-- LIMIT 50;


-- ===========================================================================
-- SECTION 3: Optimal Transaction Timing by Day of Week
-- Combines day-of-week and hour-of-day to find the absolute cheapest windows.
-- ===========================================================================

-- WITH day_hour_gas AS (
--     SELECT
--         -- Day of week: 1=Monday, 7=Sunday
--         DAY_OF_WEEK(block_time)                             AS day_of_week,
--         HOUR(block_time)                                    AS hour_of_day,
--         CAST(gas_price AS DOUBLE) / 1e9                     AS gas_price_gwei
--     FROM ethereum.transactions
--     WHERE block_time >= NOW() - INTERVAL '30' DAY
--       AND gas_price > 0
-- ),
--
-- day_hour_avg AS (
--     SELECT
--         day_of_week,
--         hour_of_day,
--         ROUND(AVG(gas_price_gwei), 2)                       AS avg_gas_gwei,
--         COUNT(*)                                            AS sample_size
--     FROM day_hour_gas
--     GROUP BY day_of_week, hour_of_day
-- ),
--
-- -- Find the cheapest hour per day of the week
-- cheapest_per_day AS (
--     SELECT
--         day_of_week,
--         MIN_BY(hour_of_day, avg_gas_gwei)                   AS cheapest_hour,
--         MIN(avg_gas_gwei)                                   AS min_avg_gas_gwei,
--         MAX(avg_gas_gwei)                                   AS max_avg_gas_gwei
--     FROM day_hour_avg
--     GROUP BY day_of_week
-- ),
--
-- overall_avg AS (
--     SELECT AVG(avg_gas_gwei) AS network_avg_gas
--     FROM day_hour_avg
-- )
--
-- SELECT
--     CASE cpd.day_of_week
--         WHEN 1 THEN 'Monday'
--         WHEN 2 THEN 'Tuesday'
--         WHEN 3 THEN 'Wednesday'
--         WHEN 4 THEN 'Thursday'
--         WHEN 5 THEN 'Friday'
--         WHEN 6 THEN 'Saturday'
--         WHEN 7 THEN 'Sunday'
--     END                                                     AS day_of_week,
--     cpd.cheapest_hour,
--     cpd.min_avg_gas_gwei                                    AS cheapest_avg_gas_gwei,
--     cpd.max_avg_gas_gwei                                    AS peak_avg_gas_gwei,
--     -- Potential savings by timing transactions optimally
--     ROUND(
--         (1 - cpd.min_avg_gas_gwei / oa.network_avg_gas) * 100, 2
--     )                                                       AS potential_savings_pct
-- FROM cheapest_per_day cpd
-- CROSS JOIN overall_avg oa
-- ORDER BY cpd.day_of_week;
