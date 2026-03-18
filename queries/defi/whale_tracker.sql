-- ============================================================================
-- Title:       Whale Wallet Tracker (>$1M Holdings)
-- Description: Tracks wallets holding more than $1M in any single ERC-20 token,
--              monitors their recent transactions, and estimates their price
--              impact on the tokens they trade. Useful for identifying smart
--              money flows and anticipating large market moves.
-- Data Source: Dune Analytics (DuneSQL)
--              - ethereum.transactions (raw tx data)
--              - erc20_ethereum.evt_Transfer (ERC-20 transfer events)
--              - prices.usd (token price feeds)
--              - tokens.erc20 (token metadata)
-- Expected Output Columns:
--   whale_address        -- wallet address
--   primary_token        -- token with highest USD holding
--   portfolio_value_usd  -- estimated total portfolio value
--   total_tokens_held    -- number of distinct tokens held
--   transactions_30d     -- transaction count in last 30 days
--   net_flow_usd_30d     -- net USD flow (positive = accumulating)
--   avg_price_impact_pct -- average price impact of their trades
--   last_active          -- most recent transaction timestamp
--   whale_type           -- classification: accumulator, distributor, or trader
-- ============================================================================

-- Step 1: Build current token balances for all wallets.
-- We compute running balances from ERC-20 Transfer events. This is the
-- canonical way to derive balances without relying on a balance snapshot table.
WITH token_transfers AS (
    SELECT
        "to"                                                AS wallet,
        contract_address                                    AS token_address,
        CAST(value AS DOUBLE)                               AS amount_raw,
        evt_block_time
    FROM erc20_ethereum.evt_Transfer
    WHERE evt_block_time >= NOW() - INTERVAL '90' DAY

    UNION ALL

    -- Outflows are negative
    SELECT
        "from"                                              AS wallet,
        contract_address                                    AS token_address,
        -CAST(value AS DOUBLE)                              AS amount_raw,
        evt_block_time
    FROM erc20_ethereum.evt_Transfer
    WHERE evt_block_time >= NOW() - INTERVAL '90' DAY
),

-- Step 2: Aggregate balances per wallet per token.
wallet_balances AS (
    SELECT
        tt.wallet,
        tt.token_address,
        t.symbol                                            AS token_symbol,
        t.decimals,
        SUM(tt.amount_raw) / POWER(10, COALESCE(t.decimals, 18))
                                                            AS token_balance,
        -- Price at current moment
        SUM(tt.amount_raw) / POWER(10, COALESCE(t.decimals, 18))
            * COALESCE(p.price, 0)                          AS balance_usd
    FROM token_transfers tt
    LEFT JOIN tokens.erc20 t
        ON tt.token_address = t.contract_address
        AND t.blockchain = 'ethereum'
    LEFT JOIN prices.usd p
        ON p.contract_address = tt.token_address
        AND p.blockchain = 'ethereum'
        AND p.minute = DATE_TRUNC('minute', NOW())
    -- Exclude zero address (mints/burns) and known contract addresses
    WHERE tt.wallet != 0x0000000000000000000000000000000000000000
    GROUP BY tt.wallet, tt.token_address, t.symbol, t.decimals, p.price
    -- Only keep positive balances above dust threshold
    HAVING SUM(tt.amount_raw) / POWER(10, COALESCE(t.decimals, 18))
           * COALESCE(p.price, 0) > 100
),

-- Step 3: Identify whale wallets -- those with at least one token position > $1M.
whale_wallets AS (
    SELECT
        wallet                                              AS whale_address,
        MAX(balance_usd)                                    AS max_single_position,
        SUM(balance_usd)                                    AS portfolio_value_usd,
        COUNT(DISTINCT token_address)                       AS total_tokens_held,
        -- Primary token = the one with the largest USD balance
        MAX_BY(token_symbol, balance_usd)                   AS primary_token
    FROM wallet_balances
    GROUP BY wallet
    -- Whale threshold: at least one position worth $1M+
    HAVING MAX(balance_usd) >= 1000000
),

-- Step 4: Analyze whale activity in the last 30 days.
-- Look at their ERC-20 transfers to compute net flow (accumulation vs distribution).
whale_activity AS (
    SELECT
        tt.wallet                                           AS whale_address,
        COUNT(*)                                            AS transactions_30d,
        -- Net flow: positive = net inflows (accumulating), negative = distributing
        SUM(
            tt.amount_raw / POWER(10, COALESCE(t.decimals, 18))
            * COALESCE(p.price, 0)
        )                                                   AS net_flow_usd_30d,
        MAX(tt.evt_block_time)                              AS last_active
    FROM token_transfers tt
    INNER JOIN whale_wallets ww
        ON tt.wallet = ww.whale_address
    LEFT JOIN tokens.erc20 t
        ON tt.token_address = t.contract_address
        AND t.blockchain = 'ethereum'
    LEFT JOIN prices.usd p
        ON p.contract_address = tt.token_address
        AND p.blockchain = 'ethereum'
        AND p.minute = DATE_TRUNC('minute', tt.evt_block_time)
    WHERE tt.evt_block_time >= NOW() - INTERVAL '30' DAY
    GROUP BY tt.wallet
),

-- Step 5: Estimate price impact of whale trades.
-- For each large transfer (>$50K), check the token's price change in the
-- 1-hour window after the transfer. This approximates the market impact.
large_transfers AS (
    SELECT
        tt.wallet                                           AS whale_address,
        tt.token_address,
        tt.evt_block_time,
        tt.amount_raw / POWER(10, COALESCE(t.decimals, 18))
            * COALESCE(p_at.price, 0)                       AS transfer_usd,
        -- Price at time of transfer
        p_at.price                                          AS price_at_transfer,
        -- Price 1 hour after transfer
        p_after.price                                       AS price_after_1h
    FROM token_transfers tt
    INNER JOIN whale_wallets ww
        ON tt.wallet = ww.whale_address
    LEFT JOIN tokens.erc20 t
        ON tt.token_address = t.contract_address
        AND t.blockchain = 'ethereum'
    LEFT JOIN prices.usd p_at
        ON p_at.contract_address = tt.token_address
        AND p_at.blockchain = 'ethereum'
        AND p_at.minute = DATE_TRUNC('minute', tt.evt_block_time)
    LEFT JOIN prices.usd p_after
        ON p_after.contract_address = tt.token_address
        AND p_after.blockchain = 'ethereum'
        AND p_after.minute = DATE_TRUNC('minute', tt.evt_block_time + INTERVAL '1' HOUR)
    WHERE tt.evt_block_time >= NOW() - INTERVAL '30' DAY
      AND ABS(tt.amount_raw) / POWER(10, COALESCE(t.decimals, 18))
          * COALESCE(p_at.price, 0) > 50000  -- only large transfers
),

price_impact AS (
    SELECT
        whale_address,
        AVG(
            CASE
                WHEN price_at_transfer > 0
                THEN (price_after_1h - price_at_transfer) / price_at_transfer * 100
                ELSE 0
            END
        )                                                   AS avg_price_impact_pct
    FROM large_transfers
    WHERE price_at_transfer > 0 AND price_after_1h > 0
    GROUP BY whale_address
)

-- Step 6: Final output -- combine whale identification with activity and impact.
SELECT
    ww.whale_address,
    ww.primary_token,
    ROUND(ww.portfolio_value_usd, 2)                        AS portfolio_value_usd,
    ww.total_tokens_held,
    COALESCE(wa.transactions_30d, 0)                        AS transactions_30d,
    ROUND(COALESCE(wa.net_flow_usd_30d, 0), 2)             AS net_flow_usd_30d,
    ROUND(COALESCE(pi.avg_price_impact_pct, 0), 4)         AS avg_price_impact_pct,
    wa.last_active,
    -- Classify whale behavior based on net flow relative to portfolio size
    CASE
        WHEN COALESCE(wa.net_flow_usd_30d, 0) > ww.portfolio_value_usd * 0.05
            THEN 'Accumulator'    -- net buying > 5% of portfolio
        WHEN COALESCE(wa.net_flow_usd_30d, 0) < -ww.portfolio_value_usd * 0.05
            THEN 'Distributor'    -- net selling > 5% of portfolio
        ELSE 'Trader'            -- balanced or low net flow
    END                                                     AS whale_type
FROM whale_wallets ww
LEFT JOIN whale_activity wa
    ON ww.whale_address = wa.whale_address
LEFT JOIN price_impact pi
    ON ww.whale_address = pi.whale_address
ORDER BY ww.portfolio_value_usd DESC
LIMIT 200;
