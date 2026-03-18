-- ============================================================================
-- Title:       Cross-Chain Bridge Volume Analysis (Wormhole & LayerZero)
-- Description: Analyzes cross-chain bridge transaction volume across Wormhole
--              and LayerZero protocols. Tracks volume by source/destination chain,
--              token composition, bridge market share, and temporal trends.
--              Essential for understanding capital flow between L1s and L2s.
-- Data Source: Dune Analytics (DuneSQL)
--              - wormhole.transfers (Wormhole cross-chain transfers)
--              - layerzero.transfers (LayerZero cross-chain transfers)
--              - bridge.flows (Dune's aggregated bridge data, if available)
--              - prices.usd (token prices for USD normalization)
-- Expected Output Columns:
--   bridge_protocol     -- Wormhole, LayerZero, or aggregate
--   source_chain        -- originating blockchain
--   destination_chain   -- receiving blockchain
--   volume_usd          -- total bridged volume in USD
--   tx_count            -- number of bridge transactions
--   unique_users        -- distinct wallet addresses
--   avg_bridge_size_usd -- average transaction size
--   median_bridge_size  -- median transaction size
--   top_token           -- most-bridged token by volume
--   daily_avg_volume    -- average daily volume
--   volume_trend_7d_pct -- 7-day volume growth rate
-- ============================================================================

-- Step 1: Define chain ID to name mapping for readability.
WITH chain_names AS (
    SELECT chain_id, chain_name
    FROM (
        VALUES
            (1,     'Ethereum'),
            (10,    'Optimism'),
            (56,    'BNB Chain'),
            (137,   'Polygon'),
            (250,   'Fantom'),
            (324,   'zkSync Era'),
            (1101,  'Polygon zkEVM'),
            (8453,  'Base'),
            (42161, 'Arbitrum'),
            (43114, 'Avalanche'),
            (59144, 'Linea'),
            (534352,'Scroll'),
            -- Solana and other non-EVM chains use string identifiers
            (0,     'Solana')
    ) AS t(chain_id, chain_name)
),

-- Step 2: Extract Wormhole bridge transfers.
-- Wormhole uses a guardian network to attest cross-chain messages.
-- The transfers table contains source chain, dest chain, token, and amount.
wormhole_transfers AS (
    SELECT
        'Wormhole'                                          AS bridge_protocol,
        wt.source_chain,
        wt.destination_chain,
        wt.token_address,
        wt.symbol                                           AS token_symbol,
        wt.amount_usd,
        wt.block_time,
        wt.tx_hash,
        wt.sender                                           AS user_address
    FROM wormhole.transfers wt
    WHERE wt.block_time >= NOW() - INTERVAL '30' DAY
      AND wt.amount_usd > 0
),

-- Step 3: Extract LayerZero (Stargate) bridge transfers.
-- LayerZero is a messaging protocol; Stargate is its primary bridge application.
-- The transfers table structure is similar.
layerzero_transfers AS (
    SELECT
        'LayerZero'                                         AS bridge_protocol,
        lt.source_chain,
        lt.destination_chain,
        lt.token_address,
        lt.symbol                                           AS token_symbol,
        lt.amount_usd,
        lt.block_time,
        lt.tx_hash,
        lt.sender                                           AS user_address
    FROM layerzero.transfers lt
    WHERE lt.block_time >= NOW() - INTERVAL '30' DAY
      AND lt.amount_usd > 0
),

-- Step 4: Union all bridge transfers into a single dataset.
all_bridges AS (
    SELECT * FROM wormhole_transfers
    UNION ALL
    SELECT * FROM layerzero_transfers
),

-- Step 5: Aggregate by bridge, source chain, and destination chain.
route_metrics AS (
    SELECT
        bridge_protocol,
        source_chain,
        destination_chain,
        SUM(amount_usd)                                     AS volume_usd,
        COUNT(DISTINCT tx_hash)                             AS tx_count,
        COUNT(DISTINCT user_address)                        AS unique_users,
        AVG(amount_usd)                                     AS avg_bridge_size_usd,
        APPROX_PERCENTILE(amount_usd, 0.5)                 AS median_bridge_size,
        -- Most bridged token on this route by volume
        MAX_BY(token_symbol, amount_usd)                    AS top_token,
        SUM(amount_usd) / 30.0                              AS daily_avg_volume
    FROM all_bridges
    GROUP BY bridge_protocol, source_chain, destination_chain
),

-- Step 6: Calculate 7-day volume trend per route.
recent_volume AS (
    SELECT
        bridge_protocol,
        source_chain,
        destination_chain,
        SUM(amount_usd)                                     AS vol_last_7d
    FROM all_bridges
    WHERE block_time >= NOW() - INTERVAL '7' DAY
    GROUP BY bridge_protocol, source_chain, destination_chain
),

prior_volume AS (
    SELECT
        bridge_protocol,
        source_chain,
        destination_chain,
        SUM(amount_usd)                                     AS vol_prev_7d
    FROM all_bridges
    WHERE block_time >= NOW() - INTERVAL '14' DAY
      AND block_time < NOW() - INTERVAL '7' DAY
    GROUP BY bridge_protocol, source_chain, destination_chain
),

volume_trend AS (
    SELECT
        rv.bridge_protocol,
        rv.source_chain,
        rv.destination_chain,
        CASE
            WHEN COALESCE(pv.vol_prev_7d, 0) > 0
            THEN (rv.vol_last_7d - pv.vol_prev_7d) / pv.vol_prev_7d * 100
            ELSE NULL
        END                                                 AS volume_trend_7d_pct
    FROM recent_volume rv
    LEFT JOIN prior_volume pv
        ON rv.bridge_protocol = pv.bridge_protocol
        AND rv.source_chain = pv.source_chain
        AND rv.destination_chain = pv.destination_chain
),

-- Step 7: Calculate bridge-level market share.
total_bridge_volume AS (
    SELECT SUM(volume_usd) AS total_volume
    FROM route_metrics
)

-- Final output: bridge route analysis with all metrics.
SELECT
    rm.bridge_protocol,
    rm.source_chain,
    rm.destination_chain,
    ROUND(rm.volume_usd, 2)                                 AS volume_usd,
    rm.tx_count,
    rm.unique_users,
    ROUND(rm.avg_bridge_size_usd, 2)                        AS avg_bridge_size_usd,
    ROUND(rm.median_bridge_size, 2)                         AS median_bridge_size,
    rm.top_token,
    ROUND(rm.daily_avg_volume, 2)                           AS daily_avg_volume,
    ROUND(COALESCE(vt.volume_trend_7d_pct, 0), 2)          AS volume_trend_7d_pct,
    -- Bridge market share on this route
    ROUND(
        rm.volume_usd / NULLIF(tbv.total_volume, 0) * 100, 2
    )                                                       AS market_share_pct
FROM route_metrics rm
LEFT JOIN volume_trend vt
    ON rm.bridge_protocol = vt.bridge_protocol
    AND rm.source_chain = vt.source_chain
    AND rm.destination_chain = vt.destination_chain
CROSS JOIN total_bridge_volume tbv
-- Only show routes with meaningful volume
WHERE rm.volume_usd > 10000
ORDER BY rm.volume_usd DESC
LIMIT 100;
