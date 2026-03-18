# Wallet Profiler Dashboard

## Dashboard Overview

A deep-dive dashboard for profiling individual wallet behavior on Ethereum. Enter any wallet address to see a comprehensive breakdown of their on-chain activity, portfolio composition, DeFi interactions, trading performance, and risk indicators.

---

## Input Parameters

| Parameter | Type | Required | Description |
|-----------|------|----------|-------------|
| `wallet_address` | Text (0x...) | Yes | The Ethereum wallet to profile |
| `lookback_days` | Number | No (default: 90) | Analysis window in days |

---

## Row 1: Wallet Identity & Summary

### Panel A: Wallet Overview (Counter Widgets)

```
Address:          0xAbC...xYz  (with ENS name if available)
First Active:     2021-03-15   (wallet age: X years, X months)
Total TX Count:   X,XXX        (all-time)
Portfolio Value:  $X,XXX,XXX   (current estimated value)
Wallet Label:     Smart Money / Whale / Retail  (auto-classified)
```

### Panel B: Activity Heatmap

- **Chart Type**: Calendar heatmap (GitHub contribution style)
- **Metric**: Transaction count per day
- **Period**: Last 365 days
- **Color**: Intensity mapped to activity level

### Source Query

```sql
SELECT
    DATE_TRUNC('day', block_time)       AS activity_date,
    COUNT(*)                            AS tx_count,
    SUM(CAST(value AS DOUBLE)) / 1e18   AS eth_volume
FROM ethereum.transactions
WHERE "from" = {{wallet_address}}
   OR "to" = {{wallet_address}}
GROUP BY 1
ORDER BY 1
```

---

## Row 2: Portfolio Composition

### Panel A: Current Token Holdings (Donut Chart + Table)

- **Chart Type**: Donut chart for top 10 holdings, table for full list
- **Metric**: USD value per token

| Token | Balance | USD Value | % of Portfolio | 24h Change |
|-------|---------|-----------|----------------|------------|
| ETH | XX.XX | $XX,XXX | XX% | +X.X% |
| USDC | XX,XXX | $XX,XXX | XX% | 0.0% |
| AAVE | XXX | $XX,XXX | XX% | -X.X% |

### Panel B: Portfolio Value Over Time

- **Chart Type**: Area chart
- **X-Axis**: Date
- **Y-Axis**: Total portfolio value in USD
- **Breakdown**: Stacked by token

### Source Query

```sql
WITH transfers AS (
    SELECT
        contract_address AS token_address,
        SUM(CASE
            WHEN "to" = {{wallet_address}} THEN CAST(value AS DOUBLE)
            WHEN "from" = {{wallet_address}} THEN -CAST(value AS DOUBLE)
        END) AS net_balance_raw
    FROM erc20_ethereum.evt_Transfer
    WHERE ("to" = {{wallet_address}} OR "from" = {{wallet_address}})
    GROUP BY contract_address
    HAVING SUM(CASE
        WHEN "to" = {{wallet_address}} THEN CAST(value AS DOUBLE)
        WHEN "from" = {{wallet_address}} THEN -CAST(value AS DOUBLE)
    END) > 0
)
SELECT
    t.symbol,
    tr.net_balance_raw / POWER(10, t.decimals)      AS balance,
    tr.net_balance_raw / POWER(10, t.decimals) * p.price AS usd_value
FROM transfers tr
LEFT JOIN tokens.erc20 t
    ON tr.token_address = t.contract_address AND t.blockchain = 'ethereum'
LEFT JOIN prices.usd p
    ON p.contract_address = tr.token_address
    AND p.blockchain = 'ethereum'
    AND p.minute = DATE_TRUNC('minute', NOW())
ORDER BY usd_value DESC
```

---

## Row 3: DeFi Interaction Profile

### Panel A: Protocol Interactions (Treemap)

- **Chart Type**: Treemap
- **Size**: Number of interactions
- **Color**: By protocol category (Lending, DEX, Yield, etc.)

| Protocol | Category | Interactions | Volume (USD) | First Used | Last Used |
|----------|----------|-------------|--------------|------------|-----------|
| Uniswap V3 | DEX | XXX | $X.XM | 2022-01-XX | 2024-XX-XX |
| Aave V3 | Lending | XX | $X.XM | 2023-XX-XX | 2024-XX-XX |
| Lido | Staking | X | $X.XM | 2023-XX-XX | 2024-XX-XX |

### Panel B: DeFi Activity Timeline

- **Chart Type**: Gantt-style timeline
- **Rows**: One per protocol
- **Bars**: Active periods (first to last interaction)
- **Markers**: Individual transactions as dots

---

## Row 4: Trading Performance Analysis

### Panel A: Trade PnL Summary (Counter Widgets)

```
Total Trades:     XXX
Realized PnL:     +$XX,XXX  (or -$XX,XXX)
Win Rate:         XX%
Best Trade:       +$XX,XXX  (TOKEN_SYMBOL, DATE)
Worst Trade:      -$XX,XXX  (TOKEN_SYMBOL, DATE)
Avg Hold Time:    X.X days
```

### Panel B: PnL Per Token (Bar Chart)

- **Chart Type**: Horizontal bar chart (green for profit, red for loss)
- **X-Axis**: PnL in USD
- **Y-Axis**: Token symbol

### Source Query

```sql
WITH buys AS (
    SELECT
        token_bought_address,
        SUM(amount_usd)                                 AS total_cost,
        SUM(token_bought_amount)                        AS total_tokens_bought
    FROM dex.trades
    WHERE taker = {{wallet_address}}
      AND blockchain = 'ethereum'
      AND block_time >= NOW() - INTERVAL '{{lookback_days}}' DAY
    GROUP BY token_bought_address
),
sells AS (
    SELECT
        token_sold_address,
        SUM(amount_usd)                                 AS total_revenue,
        SUM(token_sold_amount)                          AS total_tokens_sold
    FROM dex.trades
    WHERE taker = {{wallet_address}}
      AND blockchain = 'ethereum'
      AND block_time >= NOW() - INTERVAL '{{lookback_days}}' DAY
    GROUP BY token_sold_address
)
SELECT
    t.symbol,
    COALESCE(s.total_revenue, 0) - COALESCE(b.total_cost, 0) AS realized_pnl,
    COALESCE(b.total_cost, 0)       AS cost_basis,
    COALESCE(s.total_revenue, 0)    AS revenue
FROM buys b
FULL OUTER JOIN sells s ON b.token_bought_address = s.token_sold_address
LEFT JOIN tokens.erc20 t
    ON COALESCE(b.token_bought_address, s.token_sold_address) = t.contract_address
ORDER BY ABS(COALESCE(s.total_revenue, 0) - COALESCE(b.total_cost, 0)) DESC
```

---

## Row 5: Transaction Patterns & Risk Indicators

### Panel A: Transaction Frequency by Hour (Heatmap)

- **Chart Type**: Heatmap (day-of-week x hour-of-day)
- **Metric**: Transaction count
- **Insight**: Reveals whether this is a bot (24/7 activity) or human (working hours)

### Panel B: Counterparty Analysis

- **Chart Type**: Network graph or table
- **Metric**: Most frequent counterparties (addresses this wallet interacts with)

| Counterparty | Label | TX Count | Volume (USD) | Relationship |
|-------------|-------|----------|--------------|--------------|
| 0xDEF... | Uniswap Router | XXX | $X.XM | DEX Trading |
| 0x123... | Unknown | XX | $XXX,XXX | P2P Transfer |
| 0xABC... | Aave Pool | XX | $X.XM | Lending |

### Panel C: Risk Indicators

| Indicator | Value | Status |
|-----------|-------|--------|
| Interacted with flagged addresses | Yes/No | OK / Warning |
| Tornado Cash exposure | None / Direct / Indirect | OK / Flag |
| Flash loan usage | XX times | Informational |
| Contract deployer | Yes/No | Informational |
| Multi-sig member | Yes/No | Informational |
| Average gas premium | X.X Gwei above base | Low / Normal / High |

---

## Row 6: NFT Activity (if applicable)

### Panel A: NFT Portfolio

- **Chart Type**: Image grid with floor price overlays
- **Metric**: Collection, token ID, estimated value, acquisition cost

### Panel B: NFT Trading History

| Date | Action | Collection | Token ID | Price (ETH) | Marketplace |
|------|--------|-----------|----------|-------------|-------------|
| 2024-XX-XX | Buy | BAYC | #XXXX | XX.XX | OpenSea |
| 2024-XX-XX | Sell | Azuki | #XXXX | XX.XX | Blur |

---

## Wallet Classification Logic

The dashboard auto-classifies the wallet based on behavioral patterns:

```
IF portfolio_value > $1M AND trade_count > 50:
    IF win_rate > 60%: "Smart Money"
    ELSE: "Whale"
ELIF trade_count > 500 AND avg_time_between_tx < 1 hour:
    "Bot / Automated"
ELIF unique_protocols > 10:
    "DeFi Power User"
ELIF nft_holdings > 20:
    "NFT Collector"
ELSE:
    "Retail User"
```

## Dashboard Technical Notes

- **Refresh**: On-demand (user clicks refresh or enters new address)
- **Cache**: 5-minute cache per wallet address to prevent redundant queries
- **Performance**: Most expensive query is the full transfer history scan; consider adding a block_time filter for very old wallets
- **Limitations**: Portfolio value is approximate -- does not account for tokens in LP positions, staked positions, or Layer 2 balances
