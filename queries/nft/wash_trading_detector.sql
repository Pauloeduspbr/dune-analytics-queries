-- ============================================================================
-- Title:       NFT Wash Trading Detection
-- Description: Identifies potential wash trading patterns in NFT marketplace
--              activity. Uses multiple heuristic signals: self-trading (buyer
--              funded by seller), circular trading chains, abnormal frequency,
--              and trades at prices far from floor. Assigns a composite
--              suspicion score to flag likely artificial volume.
-- Data Source: Dune Analytics (DuneSQL)
--              - nft.trades (aggregated NFT trades)
--              - ethereum.transactions (for funding chain analysis)
--              - ethereum.traces (internal transfers for wallet linkage)
-- Expected Output Columns:
--   buyer_address        -- buyer wallet
--   seller_address       -- seller wallet
--   collection_address   -- NFT contract
--   collection_name      -- human-readable name
--   trade_count          -- number of trades between this buyer-seller pair
--   total_volume_eth     -- total volume exchanged
--   avg_price_eth        -- average price per trade
--   self_trade_flag      -- 1 if buyer and seller are same or directly funded
--   circular_flow_score  -- score indicating circular trading patterns (0-100)
--   price_anomaly_score  -- deviation from collection floor price
--   frequency_score      -- abnormally high trade frequency
--   wash_trade_score     -- composite score (0-100, higher = more suspicious)
-- ============================================================================

-- Step 1: Pull all NFT trades from the last 30 days with sufficient detail.
WITH recent_trades AS (
    SELECT
        t.buyer,
        t.seller,
        t.nft_contract_address,
        COALESCE(
            -- Attempt to resolve collection name from Dune labels
            (SELECT name FROM target_names tn
             WHERE tn.address = t.nft_contract_address),
            CAST(t.nft_contract_address AS VARCHAR)
        )                                                   AS collection_name,
        t.amount_original                                   AS price_eth,
        t.amount_usd,
        t.block_time,
        t.unique_trade_id,
        t.tx_hash
    FROM nft.trades t
    WHERE t.block_time >= NOW() - INTERVAL '30' DAY
      AND t.blockchain = 'ethereum'
      AND t.amount_original > 0
),

-- Simple name lookup (can be expanded with Dune's labels.all table)
target_names AS (
    SELECT address, name
    FROM (
        VALUES
            (0xBC4CA0EdA7647A8aB7C2061c2E118A18a936f13D, 'BAYC'),
            (0xb47e3cd837dDF8e4c57F05d70Ab865de6e193BBB, 'CryptoPunks'),
            (0xED5AF388653567Af2F388E6224dC7C4b3241C544, 'Azuki'),
            (0x60E4d786628Fea6478F785A6d7e704777c86a7c6, 'MAYC')
    ) AS t(address, name)
),

-- Step 2: Signal 1 -- Self-trading detection.
-- Flag trades where the buyer and seller are the same address, or where ETH
-- was transferred from seller to buyer (or vice versa) within 24 hours.
self_trade_check AS (
    SELECT
        rt.unique_trade_id,
        CASE
            -- Obvious case: same address on both sides
            WHEN rt.buyer = rt.seller THEN 1
            -- Funded case: check if seller sent ETH to buyer recently
            WHEN EXISTS (
                SELECT 1
                FROM ethereum.traces tr
                WHERE tr."from" = rt.seller
                  AND tr."to" = rt.buyer
                  AND tr.block_time BETWEEN rt.block_time - INTERVAL '24' HOUR
                                        AND rt.block_time + INTERVAL '1' HOUR
                  AND tr.value > 0
                  AND tr.success = true
            ) THEN 1
            ELSE 0
        END                                                 AS self_trade_flag
    FROM recent_trades rt
),

-- Step 3: Signal 2 -- Circular trading pattern detection.
-- Identify buyer-seller pairs that trade the same NFTs back and forth.
-- A->B then B->A on the same collection is highly suspicious.
pair_trades AS (
    SELECT
        LEAST(buyer, seller)                                AS wallet_a,
        GREATEST(buyer, seller)                             AS wallet_b,
        nft_contract_address,
        COUNT(*)                                            AS pair_trade_count,
        -- Check if tokens flow both directions (A sells to B AND B sells to A)
        COUNT(DISTINCT CASE WHEN buyer < seller THEN 'A_to_B' ELSE 'B_to_A' END)
                                                            AS direction_count,
        SUM(price_eth)                                      AS pair_volume_eth,
        AVG(price_eth)                                      AS pair_avg_price
    FROM recent_trades
    GROUP BY LEAST(buyer, seller), GREATEST(buyer, seller), nft_contract_address
),

circular_scores AS (
    SELECT
        wallet_a,
        wallet_b,
        nft_contract_address,
        pair_trade_count,
        -- Higher score if trades go both directions (bidirectional = wash)
        CASE
            WHEN direction_count = 2 AND pair_trade_count >= 3 THEN 100
            WHEN direction_count = 2 AND pair_trade_count >= 2 THEN 75
            WHEN pair_trade_count >= 5 THEN 60
            WHEN pair_trade_count >= 3 THEN 40
            ELSE 10
        END                                                 AS circular_flow_score
    FROM pair_trades
    WHERE pair_trade_count >= 2
),

-- Step 4: Signal 3 -- Price anomaly detection.
-- Compare each trade's price to the daily floor of its collection.
-- Trades far above floor (paying a premium for wash volume) are suspicious.
daily_floors AS (
    SELECT
        nft_contract_address,
        DATE_TRUNC('day', block_time)                       AS trade_day,
        APPROX_PERCENTILE(price_eth, 0.1)                   AS floor_10pct
    FROM recent_trades
    GROUP BY nft_contract_address, DATE_TRUNC('day', block_time)
),

price_anomalies AS (
    SELECT
        rt.unique_trade_id,
        rt.buyer,
        rt.seller,
        rt.nft_contract_address,
        -- Ratio of trade price to floor: >3x is suspicious, >10x is very suspicious
        CASE
            WHEN df.floor_10pct > 0
            THEN rt.price_eth / df.floor_10pct
            ELSE 1
        END                                                 AS price_floor_ratio,
        CASE
            WHEN df.floor_10pct > 0 AND rt.price_eth / df.floor_10pct > 10 THEN 90
            WHEN df.floor_10pct > 0 AND rt.price_eth / df.floor_10pct > 5  THEN 70
            WHEN df.floor_10pct > 0 AND rt.price_eth / df.floor_10pct > 3  THEN 50
            WHEN df.floor_10pct > 0 AND rt.price_eth / df.floor_10pct > 2  THEN 30
            ELSE 0
        END                                                 AS price_anomaly_score
    FROM recent_trades rt
    LEFT JOIN daily_floors df
        ON rt.nft_contract_address = df.nft_contract_address
        AND DATE_TRUNC('day', rt.block_time) = df.trade_day
),

-- Step 5: Signal 4 -- Frequency analysis.
-- Wallets that trade at abnormally high frequency (multiple trades per day
-- with the same counterparty) are suspicious.
frequency_analysis AS (
    SELECT
        buyer,
        seller,
        nft_contract_address,
        COUNT(*)                                            AS trades_in_period,
        COUNT(*) / 30.0                                     AS trades_per_day,
        CASE
            WHEN COUNT(*) / 30.0 > 5  THEN 100  -- >5 trades/day = very suspicious
            WHEN COUNT(*) / 30.0 > 2  THEN 70
            WHEN COUNT(*) / 30.0 > 1  THEN 40
            WHEN COUNT(*) / 30.0 > 0.5 THEN 20
            ELSE 0
        END                                                 AS frequency_score
    FROM recent_trades
    GROUP BY buyer, seller, nft_contract_address
),

-- Step 6: Combine all signals into a composite wash trade score.
combined AS (
    SELECT
        rt.buyer                                            AS buyer_address,
        rt.seller                                           AS seller_address,
        rt.nft_contract_address                             AS collection_address,
        rt.collection_name,
        fa.trades_in_period                                 AS trade_count,
        ROUND(SUM(rt.price_eth), 4)                         AS total_volume_eth,
        ROUND(AVG(rt.price_eth), 4)                         AS avg_price_eth,
        MAX(stc.self_trade_flag)                            AS self_trade_flag,
        MAX(COALESCE(cs.circular_flow_score, 0))            AS circular_flow_score,
        AVG(pa.price_anomaly_score)                         AS price_anomaly_score,
        MAX(fa.frequency_score)                             AS frequency_score
    FROM recent_trades rt
    LEFT JOIN self_trade_check stc
        ON rt.unique_trade_id = stc.unique_trade_id
    LEFT JOIN circular_scores cs
        ON LEAST(rt.buyer, rt.seller) = cs.wallet_a
        AND GREATEST(rt.buyer, rt.seller) = cs.wallet_b
        AND rt.nft_contract_address = cs.nft_contract_address
    LEFT JOIN price_anomalies pa
        ON rt.unique_trade_id = pa.unique_trade_id
    LEFT JOIN frequency_analysis fa
        ON rt.buyer = fa.buyer
        AND rt.seller = fa.seller
        AND rt.nft_contract_address = fa.nft_contract_address
    GROUP BY rt.buyer, rt.seller, rt.nft_contract_address,
             rt.collection_name, fa.trades_in_period
)

-- Final output: composite wash trade score with all signal components.
SELECT
    buyer_address,
    seller_address,
    collection_address,
    collection_name,
    trade_count,
    total_volume_eth,
    avg_price_eth,
    self_trade_flag,
    CAST(circular_flow_score AS INTEGER)                    AS circular_flow_score,
    CAST(ROUND(price_anomaly_score, 0) AS INTEGER)          AS price_anomaly_score,
    frequency_score,
    -- Composite score: weighted combination of all signals
    -- Self-trade is the strongest indicator, then circular flow
    CAST(
        LEAST(100, ROUND(
            CASE WHEN self_trade_flag = 1 THEN 40 ELSE 0 END
            + circular_flow_score * 0.30
            + price_anomaly_score * 0.15
            + frequency_score * 0.15
        , 0))
    AS INTEGER)                                             AS wash_trade_score
FROM combined
WHERE trade_count >= 2
-- Only show pairs with non-trivial suspicion
  AND (
    self_trade_flag = 1
    OR circular_flow_score >= 40
    OR price_anomaly_score >= 50
    OR frequency_score >= 40
  )
ORDER BY
    -- Prioritize by composite score, then by volume to show biggest offenders first
    CAST(
        LEAST(100, ROUND(
            CASE WHEN self_trade_flag = 1 THEN 40 ELSE 0 END
            + circular_flow_score * 0.30
            + price_anomaly_score * 0.15
            + frequency_score * 0.15
        , 0))
    AS INTEGER) DESC,
    total_volume_eth DESC
LIMIT 500;
