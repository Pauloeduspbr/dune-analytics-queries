-- ============================================================================
-- Title:       NFT Collection Floor Price Tracker Over Time
-- Description: Tracks the daily floor price, volume, and sales metrics for
--              top NFT collections on Ethereum. Uses the aggregated nft.trades
--              table from Dune which consolidates data from OpenSea, Blur,
--              LooksRare, X2Y2, and other marketplaces.
-- Data Source: Dune Analytics (DuneSQL)
--              - nft.trades (aggregated NFT marketplace trades)
--              - nft.transfers (NFT transfer events for listing estimation)
-- Expected Output Columns:
--   collection_address  -- NFT contract address
--   collection_name     -- human-readable collection name
--   trade_date          -- date of observation
--   floor_price_eth     -- minimum sale price in ETH for that day
--   avg_price_eth       -- average sale price in ETH
--   median_price_eth    -- median sale price in ETH (approx)
--   volume_eth          -- total volume traded in ETH
--   volume_usd          -- total volume traded in USD
--   sales_count         -- number of individual sales
--   unique_buyers       -- distinct buyer wallets
--   unique_sellers      -- distinct seller wallets
--   floor_pct_change    -- day-over-day floor price change percentage
-- ============================================================================

-- Step 1: Define the collections we want to track.
-- You can replace these with any collection addresses or use a parameter.
WITH target_collections AS (
    SELECT address, name
    FROM (
        VALUES
            (0xBC4CA0EdA7647A8aB7C2061c2E118A18a936f13D, 'Bored Ape Yacht Club'),
            (0xb47e3cd837dDF8e4c57F05d70Ab865de6e193BBB, 'CryptoPunks'),
            (0x60E4d786628Fea6478F785A6d7e704777c86a7c6, 'Mutant Ape Yacht Club'),
            (0xED5AF388653567Af2F388E6224dC7C4b3241C544, 'Azuki'),
            (0x49cF6f5d44E70224e2E23fDcdd2C053F30aDA28B, 'CloneX'),
            (0x34d85c9CDeB23FA97cb08333b511ac86E1C4E258, 'Otherdeed for Otherside'),
            (0x8a90CAb2b38dba80c64b7734e58Ee1dB38B8992e, 'Doodles'),
            (0x23581767a106ae21c074b2276D25e5C3e136a68b, 'Moonbirds')
    ) AS t(address, name)
),

-- Step 2: Pull all trades for target collections in the last 90 days.
collection_trades AS (
    SELECT
        t.nft_contract_address,
        tc.name                                             AS collection_name,
        DATE_TRUNC('day', t.block_time)                     AS trade_date,
        t.amount_original                                   AS price_eth,
        t.amount_usd                                        AS price_usd,
        t.buyer,
        t.seller,
        t.unique_trade_id
    FROM nft.trades t
    INNER JOIN target_collections tc
        ON t.nft_contract_address = tc.address
    WHERE t.block_time >= NOW() - INTERVAL '90' DAY
      AND t.blockchain = 'ethereum'
      -- Exclude trades priced at 0 (transfers disguised as trades)
      AND t.amount_original > 0
      -- Exclude abnormally high prices (likely errors or wash trades)
      AND t.amount_original < 100000
),

-- Step 3: Compute daily metrics per collection.
daily_metrics AS (
    SELECT
        nft_contract_address                                AS collection_address,
        collection_name,
        trade_date,
        -- Floor price = minimum sale price that day
        MIN(price_eth)                                      AS floor_price_eth,
        AVG(price_eth)                                      AS avg_price_eth,
        -- Approximate median using the percentile function
        APPROX_PERCENTILE(price_eth, 0.5)                   AS median_price_eth,
        SUM(price_eth)                                      AS volume_eth,
        SUM(price_usd)                                      AS volume_usd,
        COUNT(DISTINCT unique_trade_id)                     AS sales_count,
        COUNT(DISTINCT buyer)                               AS unique_buyers,
        COUNT(DISTINCT seller)                              AS unique_sellers
    FROM collection_trades
    GROUP BY nft_contract_address, collection_name, trade_date
),

-- Step 4: Compute day-over-day floor price change using LAG.
with_pct_change AS (
    SELECT
        collection_address,
        collection_name,
        trade_date,
        floor_price_eth,
        avg_price_eth,
        median_price_eth,
        volume_eth,
        volume_usd,
        sales_count,
        unique_buyers,
        unique_sellers,
        -- Previous day's floor for computing change
        LAG(floor_price_eth) OVER (
            PARTITION BY collection_address
            ORDER BY trade_date
        )                                                   AS prev_floor,
        -- 7-day moving average of floor price for trend smoothing
        AVG(floor_price_eth) OVER (
            PARTITION BY collection_address
            ORDER BY trade_date
            ROWS BETWEEN 6 PRECEDING AND CURRENT ROW
        )                                                   AS floor_7d_ma
    FROM daily_metrics
)

-- Step 5: Final output with percentage change.
SELECT
    collection_address,
    collection_name,
    trade_date,
    ROUND(floor_price_eth, 4)                               AS floor_price_eth,
    ROUND(avg_price_eth, 4)                                 AS avg_price_eth,
    ROUND(median_price_eth, 4)                              AS median_price_eth,
    ROUND(volume_eth, 2)                                    AS volume_eth,
    ROUND(volume_usd, 2)                                    AS volume_usd,
    sales_count,
    unique_buyers,
    unique_sellers,
    -- Day-over-day floor price change as a percentage
    ROUND(
        CASE
            WHEN prev_floor > 0
            THEN (floor_price_eth - prev_floor) / prev_floor * 100
            ELSE 0
        END, 2
    )                                                       AS floor_pct_change,
    ROUND(floor_7d_ma, 4)                                   AS floor_7d_moving_avg
FROM with_pct_change
ORDER BY collection_name, trade_date DESC;
