-- ============================================================================
-- Title:       Stablecoin Inter-Protocol Flow Analysis (USDC / USDT / DAI)
-- Description: Analyzes the flow of major stablecoins between DeFi protocols.
--              Tracks deposits, withdrawals, and net flow for each protocol to
--              reveal where capital is rotating. Covers Aave, Compound, MakerDAO,
--              Curve, and Lido as destination protocols.
-- Data Source: Dune Analytics (DuneSQL)
--              - erc20_ethereum.evt_Transfer (ERC-20 transfer events)
--              - prices.usd (for any non-$1 stablecoin adjustments)
--              - tokens.erc20 (token metadata)
-- Expected Output Columns:
--   protocol_name     -- human-readable protocol name
--   stablecoin        -- token symbol (USDC, USDT, or DAI)
--   deposits_usd      -- total inflows to protocol in the period
--   withdrawals_usd   -- total outflows from protocol in the period
--   net_flow_usd      -- deposits minus withdrawals
--   flow_direction    -- "Inflow" or "Outflow"
--   pct_of_total_flow -- this protocol's share of total stablecoin movement
--   deposit_count     -- number of deposit transactions
--   withdrawal_count  -- number of withdrawal transactions
--   avg_deposit_size  -- average deposit amount in USD
-- ============================================================================

-- Define the stablecoin contracts we are tracking.
-- Using Ethereum mainnet addresses.
WITH stablecoin_contracts AS (
    SELECT contract_address, symbol, decimals
    FROM (
        VALUES
            (0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48, 'USDC', 6),
            (0xdAC17F958D2ee523a2206206994597C13D831ec7, 'USDT', 6),
            (0x6B175474E89094C44Da98b954EedeAC495271d0F, 'DAI',  18)
    ) AS t(contract_address, symbol, decimals)
),

-- Define known protocol contract addresses.
-- Each protocol may have multiple contracts (lending pool, vault, etc.)
protocol_addresses AS (
    SELECT address, protocol_name
    FROM (
        VALUES
            -- Aave V3 Pool
            (0x87870Bca3F3fD6335C3F4ce8392D69350B4fA4E2, 'Aave V3'),
            -- Aave V2 Lending Pool
            (0x7d2768dE32b0b80b7a3454c06BdAc94A69DDc7A9, 'Aave V2'),
            -- Compound V3 (cUSDCv3)
            (0xc3d688B66703497DAA19211EEdff47f25384cdc3, 'Compound V3'),
            -- Compound V2 Comptroller
            (0x3d9819210A31b4961b30EF54bE2aeD79B9c9Cd3B, 'Compound V2'),
            -- MakerDAO DSR (Dai Savings Rate)
            (0x197E90f9FAD81970bA7976f33CbD77088E5D7cf7, 'MakerDAO DSR'),
            -- Curve 3pool
            (0xbEbc44782C7dB0a1A60Cb6fe97d0b483032FF1C7, 'Curve 3pool'),
            -- Curve FRAX/USDC pool
            (0xDcEF968d416a41Cdac0ED8702fAC8128A64241A2, 'Curve FRAX/USDC'),
            -- Lido stETH (wrapping stables for stETH)
            (0xae7ab96520DE3A18E5e111B5EaAb095312D7fE84, 'Lido'),
            -- Morpho (Aave optimizer)
            (0x777777c9898D384F785Ee44Acfe945efDFf5f3E0, 'Morpho'),
            -- Spark Protocol (MakerDAO lending)
            (0xC13e21B648A5Ee794902342038FF3aDAB66BE987, 'Spark Protocol')
    ) AS t(address, protocol_name)
),

-- Step 1: Capture all stablecoin transfers TO protocol contracts (deposits).
deposits AS (
    SELECT
        pa.protocol_name,
        sc.symbol                                           AS stablecoin,
        t.evt_block_time,
        CAST(t.value AS DOUBLE) / POWER(10, sc.decimals)   AS amount_usd,
        t.evt_tx_hash
    FROM erc20_ethereum.evt_Transfer t
    INNER JOIN stablecoin_contracts sc
        ON t.contract_address = sc.contract_address
    INNER JOIN protocol_addresses pa
        ON t."to" = pa.address
    WHERE t.evt_block_time >= NOW() - INTERVAL '30' DAY
      -- Exclude zero-value transfers
      AND CAST(t.value AS DOUBLE) > 0
),

-- Step 2: Capture all stablecoin transfers FROM protocol contracts (withdrawals).
withdrawals AS (
    SELECT
        pa.protocol_name,
        sc.symbol                                           AS stablecoin,
        t.evt_block_time,
        CAST(t.value AS DOUBLE) / POWER(10, sc.decimals)   AS amount_usd,
        t.evt_tx_hash
    FROM erc20_ethereum.evt_Transfer t
    INNER JOIN stablecoin_contracts sc
        ON t.contract_address = sc.contract_address
    INNER JOIN protocol_addresses pa
        ON t."from" = pa.address
    WHERE t.evt_block_time >= NOW() - INTERVAL '30' DAY
      AND CAST(t.value AS DOUBLE) > 0
),

-- Step 3: Aggregate deposits per protocol per stablecoin.
deposit_summary AS (
    SELECT
        protocol_name,
        stablecoin,
        SUM(amount_usd)                                     AS deposits_usd,
        COUNT(DISTINCT evt_tx_hash)                         AS deposit_count,
        AVG(amount_usd)                                     AS avg_deposit_size
    FROM deposits
    GROUP BY protocol_name, stablecoin
),

-- Step 4: Aggregate withdrawals per protocol per stablecoin.
withdrawal_summary AS (
    SELECT
        protocol_name,
        stablecoin,
        SUM(amount_usd)                                     AS withdrawals_usd,
        COUNT(DISTINCT evt_tx_hash)                         AS withdrawal_count
    FROM withdrawals
    GROUP BY protocol_name, stablecoin
),

-- Step 5: Combine deposits and withdrawals, compute net flow.
combined AS (
    SELECT
        COALESCE(d.protocol_name, w.protocol_name)          AS protocol_name,
        COALESCE(d.stablecoin, w.stablecoin)                AS stablecoin,
        COALESCE(d.deposits_usd, 0)                         AS deposits_usd,
        COALESCE(w.withdrawals_usd, 0)                      AS withdrawals_usd,
        COALESCE(d.deposits_usd, 0) - COALESCE(w.withdrawals_usd, 0)
                                                            AS net_flow_usd,
        COALESCE(d.deposit_count, 0)                        AS deposit_count,
        COALESCE(w.withdrawal_count, 0)                     AS withdrawal_count,
        COALESCE(d.avg_deposit_size, 0)                     AS avg_deposit_size
    FROM deposit_summary d
    FULL OUTER JOIN withdrawal_summary w
        ON d.protocol_name = w.protocol_name
        AND d.stablecoin = w.stablecoin
),

-- Step 6: Calculate total flow across all protocols for percentage calculation.
total_flow AS (
    SELECT SUM(ABS(net_flow_usd)) AS total_abs_flow
    FROM combined
)

-- Final output: protocol-level stablecoin flow summary.
SELECT
    c.protocol_name,
    c.stablecoin,
    ROUND(c.deposits_usd, 2)                               AS deposits_usd,
    ROUND(c.withdrawals_usd, 2)                             AS withdrawals_usd,
    ROUND(c.net_flow_usd, 2)                                AS net_flow_usd,
    CASE
        WHEN c.net_flow_usd > 0 THEN 'Inflow'
        WHEN c.net_flow_usd < 0 THEN 'Outflow'
        ELSE 'Neutral'
    END                                                     AS flow_direction,
    -- Each protocol's share of total absolute flow
    ROUND(
        ABS(c.net_flow_usd) / NULLIF(tf.total_abs_flow, 0) * 100, 2
    )                                                       AS pct_of_total_flow,
    c.deposit_count,
    c.withdrawal_count,
    ROUND(c.avg_deposit_size, 2)                            AS avg_deposit_size
FROM combined c
CROSS JOIN total_flow tf
-- Filter out dust-level flows
WHERE ABS(c.net_flow_usd) > 1000
ORDER BY ABS(c.net_flow_usd) DESC;
