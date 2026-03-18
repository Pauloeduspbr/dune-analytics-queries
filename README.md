# Blockchain Analytics SQL Queries - Dune Analytics Collection

A curated collection of **production-ready SQL queries** for DeFi, NFT, and blockchain analytics built for [Dune Analytics](https://dune.com). These queries demonstrate advanced SQL techniques applied to on-chain data across Ethereum, Solana, and cross-chain protocols.

## Overview

This repository contains battle-tested queries used to extract actionable insights from blockchain data. Each query is fully commented, uses CTEs for readability, and follows Dune Analytics SQL conventions (DuneSQL / Trino engine).

### What You'll Find

| Category | Queries | Description |
|----------|---------|-------------|
| **DeFi** | 4 | Uniswap trading analysis, liquidity pool metrics, whale tracking, stablecoin flows |
| **NFT** | 2 | Floor price tracking, wash trading detection |
| **Solana** | 2 | Top programs by usage, SPL token velocity |
| **Ethereum** | 2 | Gas optimization analysis, smart money tracking |
| **Cross-Chain** | 1 | Bridge volume analysis across Wormhole and LayerZero |

## Query Index

### DeFi Analytics

| Query | Description | Use Case | Output |
|-------|-------------|----------|--------|
| [`uniswap_top_traders.sql`](queries/defi/uniswap_top_traders.sql) | Top traders by volume on Uniswap V3 (30d) | Identify high-activity wallets and market movers | Wallet, volume, trade count, avg trade size, PnL estimate |
| [`liquidity_pool_analysis.sql`](queries/defi/liquidity_pool_analysis.sql) | Liquidity pool performance metrics | Evaluate LP profitability and capital efficiency | Pool, TVL, fees, volume, fee APR, impermanent loss estimate |
| [`whale_tracker.sql`](queries/defi/whale_tracker.sql) | Track whale wallets (>$1M) and price impact | Monitor large holders for alpha signals | Wallet, holdings, transactions, price impact score |
| [`stablecoin_flows.sql`](queries/defi/stablecoin_flows.sql) | USDC/USDT/DAI inter-protocol flow analysis | Understand capital rotation between DeFi protocols | Protocol, token, deposits, withdrawals, net flow, TVL delta |

### NFT Analytics

| Query | Description | Use Case | Output |
|-------|-------------|----------|--------|
| [`collection_floor_price.sql`](queries/nft/collection_floor_price.sql) | NFT floor price tracking over time | Monitor collection health and market trends | Collection, date, floor price, volume, sales count, listed count |
| [`wash_trading_detector.sql`](queries/nft/wash_trading_detector.sql) | Detect wash trading patterns in NFT sales | Identify artificial volume and flag suspicious activity | Buyer, seller, collection, trade count, circular flow score |

### Solana Analytics

| Query | Description | Use Case | Output |
|-------|-------------|----------|--------|
| [`top_programs_by_transactions.sql`](queries/solana/top_programs_by_transactions.sql) | Most-used Solana programs by tx count | Understand ecosystem activity and growth trends | Program, tx count, unique signers, success rate, daily trend |
| [`token_velocity.sql`](queries/solana/token_velocity.sql) | SPL token velocity (volume / market cap) | Gauge token utility vs. speculation | Token, velocity, volume, market cap, holder count |

### Ethereum Analytics

| Query | Description | Use Case | Output |
|-------|-------------|----------|--------|
| [`gas_analysis.sql`](queries/ethereum/gas_analysis.sql) | Gas fee analysis with hourly/daily breakdowns | Find optimal transaction timing, identify gas guzzlers | Hour, avg gas, median gas, top consumers, savings estimate |
| [`smart_money_tracker.sql`](queries/ethereum/smart_money_tracker.sql) | Track wallets that buy before price pumps | Discover informed wallets for signal generation | Wallet, win rate, avg return, tokens traded, conviction score |

### Cross-Chain Analytics

| Query | Description | Use Case | Output |
|-------|-------------|----------|--------|
| [`bridge_volume.sql`](queries/cross_chain/bridge_volume.sql) | Cross-chain bridge volume (Wormhole, LayerZero) | Analyze capital flows between chains | Bridge, source chain, dest chain, volume, tx count, avg size |

## Dashboards

Pre-designed dashboard layouts for Dune Analytics:

- [`defi_overview.md`](dashboards/defi_overview.md) -- DeFi ecosystem dashboard with TVL, volume, active users, and protocol rankings
- [`wallet_profiler.md`](dashboards/wallet_profiler.md) -- Individual wallet profiling dashboard with activity, PnL, and risk scoring

## Tech Stack

- **Query Engine**: DuneSQL (Trino-based) and PostgreSQL-compatible syntax
- **Data Sources**: Dune Analytics decoded tables, raw blockchain data, price feeds
- **Chains**: Ethereum, Solana, Polygon, Arbitrum, Optimism, Base

## How to Use

1. **Browse** the queries in this repository
2. **Copy** any query into [Dune Analytics](https://dune.com/browse/queries)
3. **Customize** parameters (date ranges, addresses, thresholds) to fit your needs
4. **Fork** queries on Dune to build your own dashboards

### Query Parameters

Most queries use Dune's `{{parameter}}` syntax for configurable inputs:

```sql
-- Example: adjust the lookback window
WHERE block_time >= NOW() - INTERVAL '{{days_lookback}}' DAY
```

## Data Sources Reference

| Table | Description |
|-------|-------------|
| `ethereum.transactions` | Raw Ethereum transactions |
| `ethereum.traces` | Internal transactions and contract calls |
| `tokens.erc20` | ERC-20 token metadata |
| `prices.usd` | Token prices (minute-level) |
| `uniswap_v3_ethereum.Pair_evt_Swap` | Decoded Uniswap V3 swap events |
| `nft.trades` | Aggregated NFT trades across marketplaces |
| `solana.transactions` | Raw Solana transactions |
| `solana.account_activity` | Solana account interactions |

## Author

**Paulo** -- Blockchain Data Analyst & Web3 Developer

- Focused on DeFi analytics, on-chain intelligence, and data-driven trading strategies
- Building at the intersection of data engineering and decentralized finance

## License

This project is licensed under the MIT License. See [LICENSE](LICENSE) for details.

---

*Queries are written for Dune Analytics V2 (DuneSQL engine). Some queries may need minor syntax adjustments for Dune V1 (PostgreSQL engine).*
