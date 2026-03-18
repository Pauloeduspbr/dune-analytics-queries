# DeFi Ecosystem Overview Dashboard

## Dashboard Layout

A comprehensive real-time view of the DeFi ecosystem across Ethereum, featuring protocol-level metrics, capital flows, and user activity trends.

---

## Row 1: Key Metrics (Counter Widgets)

| Widget | Metric | Query Logic |
|--------|--------|-------------|
| **Total Value Locked** | Sum of all tracked protocol TVLs | `SUM(tvl_usd)` from liquidity_pool_analysis |
| **24h Trading Volume** | Aggregate DEX volume across protocols | `SUM(volume_usd) WHERE block_time >= NOW() - INTERVAL '24' HOUR` |
| **Daily Active Users** | Unique wallets interacting with DeFi protocols | `COUNT(DISTINCT wallet) WHERE block_time >= NOW() - INTERVAL '24' HOUR` |
| **Total Fees Generated (24h)** | Protocol revenue from trading fees | `SUM(volume * fee_rate)` from swap events |

### Counter Details

```
TVL:       $XX.XXB  (with 24h change indicator: +X.X%)
Volume:    $XX.XXB  (with 24h change indicator)
Users:     XXX,XXX  (with 7d trend sparkline)
Fees:      $XX.XXM  (with 7d trend sparkline)
```

---

## Row 2: TVL Over Time (Area Chart) + Volume Bar Chart

### Panel A: TVL Trend (Past 90 Days)

- **Chart Type**: Stacked area chart
- **X-Axis**: Date (daily granularity)
- **Y-Axis**: TVL in USD (billions)
- **Series**: One per major protocol (Aave, Compound, Lido, MakerDAO, Uniswap, Curve)
- **Source Query**:

```sql
SELECT
    DATE_TRUNC('day', block_time)   AS date,
    protocol_name,
    SUM(tvl_usd)                    AS daily_tvl
FROM protocol_tvl_snapshots
WHERE block_time >= NOW() - INTERVAL '90' DAY
GROUP BY 1, 2
ORDER BY 1
```

### Panel B: Daily Trading Volume

- **Chart Type**: Bar chart with 7-day moving average overlay
- **X-Axis**: Date
- **Y-Axis**: Volume in USD
- **Color**: By protocol
- **Source Query**: Aggregated from `dex.trades`

---

## Row 3: Protocol Rankings (Table) + Market Share (Pie Chart)

### Panel A: Top Protocols by TVL

| Rank | Protocol | TVL (USD) | 24h Change | 7d Change | Volume/TVL | Category |
|------|----------|-----------|------------|-----------|------------|----------|
| 1 | Lido | $XX.XB | +X.X% | +X.X% | 0.XX | Liquid Staking |
| 2 | Aave | $XX.XB | +X.X% | -X.X% | 0.XX | Lending |
| 3 | MakerDAO | $XX.XB | +X.X% | +X.X% | 0.XX | CDP |
| ... | ... | ... | ... | ... | ... | ... |

### Panel B: TVL Market Share

- **Chart Type**: Donut/Pie chart
- **Segments**: Top 10 protocols + "Others"
- **Labels**: Protocol name + percentage

---

## Row 4: Stablecoin Flows + Yield Comparison

### Panel A: Stablecoin Net Flows (Sankey Diagram or Heatmap)

- **Chart Type**: Heatmap (protocol x stablecoin)
- **Color Scale**: Green (inflow) to Red (outflow)
- **Data**: Net flow of USDC/USDT/DAI per protocol (from `stablecoin_flows.sql`)

| Protocol | USDC Flow | USDT Flow | DAI Flow | Net Total |
|----------|-----------|-----------|----------|-----------|
| Aave V3 | +$XXM | +$XXM | -$XXM | +$XXM |
| Compound | -$XXM | +$XXM | +$XXM | +$XXM |
| Curve | +$XXM | -$XXM | +$XXM | +$XXM |

### Panel B: DeFi Yield Comparison

- **Chart Type**: Horizontal bar chart
- **Metric**: Current APY for USDC/ETH across protocols
- **Sort**: Descending by yield

```sql
SELECT
    protocol_name,
    token_symbol,
    supply_apy,
    borrow_apy,
    net_apy_with_rewards
FROM defi_yields
WHERE token_symbol IN ('USDC', 'WETH', 'WBTC')
ORDER BY supply_apy DESC
```

---

## Row 5: User Activity + Whale Movements

### Panel A: Daily Active Users Trend

- **Chart Type**: Line chart with area fill
- **X-Axis**: Date (last 30 days)
- **Y-Axis**: Unique wallets
- **Series**: New users vs. returning users

### Panel B: Recent Whale Transactions

- **Chart Type**: Table with conditional formatting
- **Data Source**: `whale_tracker.sql`
- **Columns**: Time, Wallet (truncated), Token, Amount (USD), Direction, Price Impact
- **Refresh**: Auto-refresh every 5 minutes

---

## Row 6: Gas Fee Overview

### Panel A: Average Gas Price (Last 24h)

- **Chart Type**: Line chart (minute-level granularity)
- **Y-Axis**: Gas price in Gwei
- **Bands**: P10 and P90 as shaded region
- **Source**: `gas_analysis.sql`

### Panel B: Cheapest Hours to Transact

- **Chart Type**: Heatmap (day-of-week x hour-of-day)
- **Color**: Green (cheap) to Red (expensive)
- **Data**: Average gas price by hour and day of week

---

## Dashboard Parameters

| Parameter | Type | Default | Description |
|-----------|------|---------|-------------|
| `days_lookback` | Number | 30 | Lookback period in days |
| `min_tvl` | Number | 1000000 | Minimum TVL filter ($) |
| `chain` | Dropdown | Ethereum | Blockchain filter |
| `protocol_category` | Multi-select | All | Filter by protocol type |

## Refresh Schedule

- **Counter widgets**: Every 10 minutes
- **Charts**: Every 30 minutes
- **Tables**: Every 15 minutes

## Data Freshness

All queries use `NOW()` as the reference timestamp, ensuring data is fresh relative to the query execution time. Dune Analytics typically has a 2-5 minute lag behind the chain tip.
