# DEFI Pilot

DEFI Pilot is a protocol for on-chain DeFi asset management. Users deposit the vault's main token and receive LP tokens representing their share of the vault. The Pilot and Platform manage the strategy through configured protocol integrations and within the vault's balance and loss limits.

Documentation: [docs.defi-pilot.com](https://docs.defi-pilot.com)

## Table of Contents

- [About the Project](#about-the-project)
- [Core Concepts](#core-concepts)
- [Architecture and Integrations](#architecture-and-integrations)
- [Key Functions](#key-functions)
- [Security](#security)
- [Supported Networks](#supported-networks)
- [Compatibility](#compatibility)
- [Getting Started](#getting-started)
- [Deployment](#deployment)
- [Testing](#testing)
- [License](#license)

## About the Project

Each strategy is a separate deployment of `ProtectorV3` with its own assets, LP token, roles, and settings. A strategy can lend, borrow, swap, provide liquidity, and collect rewards through its enabled integrations. The vault calculates net asset value (NAV) by adding its tracked balances and protocol assets and subtracting reported debt. It expresses NAV in the same main token users deposit and withdraw. A WETH strategy, for example, can hold positions in other assets and value them in WETH.

## Core Concepts

- **Strategy configuration.** The constructor sets the main token, token basket, reader addresses and permissions, fees, deposit TVL cap, and risk limits. Each strategy has a dedicated Pilot and Platform.
- **LP tokens.** Each strategy deploys a contract for non-transferable LP shares denominated in the main token's decimals. Only the vault can mint or burn its shares. `getDiscountFactor()` returns NAV per LP token, scaled by `1e27`. It returns `1e27` when LP supply is zero and zero when there is LP supply and NAV is nonpositive.
- **High-water mark (HWM).** Each holder has a recorded position value in main-token units. Deposits add the value of the net LP tokens minted to the holder, and exits reduce the mark in proportion to the LP tokens redeemed. Where the performance fee applies, the vault calculates it on the entire position's gain above the mark before redeeming any shares. The per-user cooldown applies to regular fee charges.

### Roles

| Role | Responsibilities |
| --- | --- |
| User | Grants a main-token allowance for entry, holds LP tokens, and requests withdrawals. Withdrawal proceeds are paid to the holder. |
| Pilot | Executes permitted strategy actions, processes user entries and exits, and can charge regular HWM fees. |
| Platform | Can perform the same regular vault operations as the Pilot. The two roles confirm each other's operations where a second authorization is required. The production operating model uses a dedicated 3-of-4 multisig for the Platform. |

For entry, the user approves the vault to spend the main token. The Pilot or Platform submits the deposit sized in LP tokens. The vault applies the deposit TVL cap and, when enabled, the user allowlist. A deposit into a vault with positive NAV and zero LP supply requires the other role's confirmation.

### Fees

- **Entry fee.** The vault allocates a share of the gross LP amount to the Pilot and Platform. The Platform is exempt on its own deposits.
- **Performance fee.** The vault charges the fee in LP tokens on gains above the holder's HWM and distributes it to the Pilot and Platform. Both roles are exempt on their own balances.
- **Exit fee.** The vault deducts the fee from the LP amount used to calculate the payout and mints the corresponding LP amount to the Platform. The Platform is exempt on its own withdrawals.

### Withdrawals

An LP holder can exit directly from an active, unlocked vault by requesting their full LP balance when the vault's NAV exceeds its own main-token balance by no more than `EXIT_FEE / FEE_SCALE` of NAV. A successful request that does not execute immediately emits `DecreaseRequested` for off-chain processing. The Pilot or Platform can redeem a holder's shares from an active, unlocked vault with sufficient main-token liquidity. The vault always pays the holder.

## Architecture and Integrations

| Component | Responsibility |
| --- | --- |
| [`ProtectorV3` and `ProtectorExtension`](src/ProtectorV3.sol) | The vault manages user liquidity, NAV, fees, and action execution. Its fallback delegates administrative and Circle CCTP V2 migration calls to the extension deployed by its constructor. |
| [`LpToken`](src/LpToken.sol) | Non-transferable LP balances and total supply. |
| [`ProdReader1`](src/protocolReaders/ProdReader1.sol) and [`ProdReader2`](src/protocolReaders/ProdReader2.sol) | Route contract indexes to protocol libraries that validate actions and report balances. The vault stores the position data associated with each active reader slot. |
| [`AuxRateReader`](src/protocolReaders/AuxRateReader.sol) | Optional shared registry that tracks active auxiliary assets outside the strategy's token basket and supplies their valuation rates. |

**Protocol integrations.** Each reader exposes its contract-index map through `getLibraryInfo()`. The integrations available in a strategy depend on the reader's configured network endpoints, permissions, and active slots.

| Reader | Integrations |
| --- | --- |
| `ProdReader1` | Aave V3, Compound III, Morpho markets and vaults, Uniswap V2/V3/V4 pools, PancakeSwap V3 positions, Uniswap and PancakeSwap Universal Routers, same-chain LI.FI swaps, Permit2, Merkl rewards, and wrapping or unwrapping the network's native asset. |
| `ProdReader2` | Curve, Convex, Stake DAO, Pendle PT, Fluid fTokens and T1 Vaults, and GMX V2 markets. |

**Price oracles.** The vault uses configured Chainlink feeds to convert balances to the main token. Readers use protocol-specific valuation where required. For example, the Pendle reader values PT positions using a 15-minute time-weighted price.

**Cross-chain migration.** Where Circle CCTP V2 is configured, the extension can transfer TVL held in USDC and recreate the LP balances and HWM records on the destination vault. A full migration requires vaults at the same address on both chains, both vaults paused, and confirmation by both strategy roles. Such a pair is created by one owner through the same personal [`CreateDeployer`](src/deployers/CreateDeployer.sol) on both chains, at the same deployer nonce.

## Key Functions

| Function | What it does |
| --- | --- |
| `increaseUserLiquidity(uint256 lp_amount, address user, bytes signature)` | The Pilot or Platform pulls the required main-token amount from the user's allowance and mints LP tokens. `lp_amount` is the gross LP amount before the entry fee. |
| `requestUserLiquidityDecrease(uint256 lp_amount_points)` | A holder requests withdrawal of a fraction of their LP balance. `1e18` represents 100%. The call completes an eligible direct exit or emits `DecreaseRequested`. |
| `decreaseUserLiquidity(uint256 lp_amount_points, address user)` | The Pilot or Platform redeems the specified fraction of the holder's LP balance and pays main tokens to that holder. |
| `performMultipleActions(ProtocolAction[] actions, bytes signature)` | The Pilot or Platform executes an ordered batch. Pass empty bytes for a regular batch. A valid signature from the other role authorizes emergency mode. |
| `chargeRegularHWMFees(address[] user_addresses)` | The Pilot or Platform calculates and distributes regular performance fees for users whose cooldown has elapsed. |
| `toggleActiveState(bytes signature)` | The Pilot or Platform pauses or activates the vault. Activation with outstanding LP tokens requires the other role's signature. |
| `toggleWhitelisted(address user, bytes signature)` | The Pilot or Platform changes the user's allowlist status with the other role's signature. |
| `liftActionLock()` | The counterpart of the role that submitted the last batch can release the action lock early. |
| `setReplacementHash(bytes32 replacement_hash)` | The Pilot or Platform registers a candidate for its own replacement as `keccak256(abi.encode(new_address, salt))`. |
| `replaceCounterpart(address new_address, bytes32 salt)` | The Pilot replaces the Platform, or the Platform replaces the Pilot, with a candidate registered by the replaced role or set for it at deployment. No signature is used. |
| `initForCCTPTransfer(...)` and `transferTVLViaCCTPv2AndClearData(...)` | On a paused vault, set LP balances and HWM records on the destination and send the USDC balance from the source through Circle CCTP V2, each with the other role's signature. |
| `getMainTokenTotalBalance()` | Returns the strategy's signed NAV in main-token base units. |
| `getDiscountFactor()` | Returns the scaled main-token value per LP token. |

Call `toggleActiveState`, `toggleWhitelisted`, `liftActionLock`, `setReplacementHash`, `replaceCounterpart`, `initForCCTPTransfer`, and `transferTVLViaCCTPv2AndClearData` at the vault address using the `ProtectorExtension` ABI from the Foundry build output.

## Security

- **Per-action and cumulative limits.** A regular batch takes an initial balance snapshot and rechecks tracked value and, where the action type requires it, debt after every action. Each net loss contributes to the cumulative limit as a share of NAV. A violation reverts the entire batch. The next regular batch starts with a fresh loss budget after the configured idle period.
- **Reader and token permissions.** A protocol call must target a permitted, active reader slot. The reader determines the protocol target and approval recipient, and validates the selector and calldata as required. The vault clears the token allowances it grants for a protocol call after the call completes.
- **Price and sequencer checks.** Required Chainlink basket prices must be positive and within their configured heartbeat. A regular batch checks the L2 sequencer's status when an uptime feed is configured. Failure to read a required valuation dependency can cause NAV-dependent calls to revert.
- **Action lock and reentrancy.** Every successful action batch starts a lock on entries, exit execution, and regular HWM charges. The operator who did not send the last batch can lift the lock early. Key state-changing entry points use OpenZeppelin's `ReentrancyGuardTransient`.
- **Emergency operations.** A batch signed by the other role skips vault-level balance checks, cumulative loss accounting, and the sequencer check. Reader permissions and calldata checks still apply. Either role can pause the strategy. While LP tokens are outstanding, both roles must authorize reactivation.

The Pilot and Platform are jointly trusted for emergency operations. Every funded strategy includes the production maintenance reader; a separate maintenance admin authorizes its calls for execution in a confirmed emergency batch. [Accepted security findings and operating assumptions](accepted-findings.md)

**Reporting a vulnerability.** Please do not open a public issue. Report it privately through the [Report a vulnerability](https://github.com/DEFI-Pilot-com/DeFi-Pilot-contracts/security/advisories/new) form on GitHub or by email to security@defi-pilot.com. [Security policy](SECURITY.md)

## Supported Networks

Network presets are defined for **Ethereum Mainnet** (`1`), **Arbitrum One** (`42161`), **Base** (`8453`), **OP Mainnet** (`10`), **Polygon PoS** (`137`), **BNB Smart Chain** (`56`), and **Robinhood Chain** (`4663`). Some preset heartbeats have no margin over the feed's update interval, and the BNB Smart Chain ETH/USD one is shorter than it, so NAV reads can briefly fail (`E_61`). CCTP V2 migration is enabled in the Ethereum, Arbitrum, Base, Optimism, and Polygon presets. [Network presets](test/config/DeploymentConfigV2.sol)

## Compatibility

- **Solidity.** `0.8.30`, with `via_ir = true` and 10 optimizer runs in [`foundry.toml`](foundry.toml).
- **EVM.** The vault uses transient storage for action execution and reentrancy protection. The target network must support EIP-1153. [EIP-1153](https://eips.ethereum.org/EIPS/eip-1153)
- **Foundry.** The build and local test example were verified with Forge `1.3.5-stable`.
- **Dependencies.** Git submodules pin OpenZeppelin Contracts `5.6.1`, Forge Std, Uniswap V3 Core, Uniswap V4 Core, and Uniswap V4 Periphery. See [`.gitmodules`](.gitmodules) for the upstream repositories and [`foundry.lock`](foundry.lock) for the pinned revisions.

## Getting Started

### Requirements

Install Git and Foundry. Run the installer below, then open a new terminal and run `foundryup`. [Foundry installation](https://www.getfoundry.sh/introduction/installation/)

```sh
curl -L https://foundry.paradigm.xyz | bash
```

### Installation

The recursive clone checks out the dependency revisions recorded by the project.

```sh
git clone --recurse-submodules https://github.com/DEFI-Pilot-com/DeFi-Pilot-contracts defi-pilot
cd defi-pilot
forge build
```

For a checkout you already have, initialize the dependencies with `git submodule update --init --recursive`.

## Deployment

Each strategy is a separate `ProtectorV3` deployment.

**Verifying a deployed strategy.** Open the strategy's address in the network's block explorer and check that its source code is verified with an exact match. `getProtocolReader(i)` returns the reader in slot `i`, and `AUX_READER` returns the auxiliary rate registry. Check each of them the same way. Reader libraries deployed as separate contracts are linked into the reader's bytecode, and the explorer lists their addresses with the verified reader. Compare the verified source with this repository at the matching commit, or build the project with the same library addresses and compare the bytecode with the deployed code.

**Protocol addresses.** The external protocol addresses for each network, with links to the official sources of each protocol, are listed in [`ProtocolAddressesConfig`](test/config/ProtocolAddressesConfig.sol).

## Testing

Run the local entry and exit tests without a network RPC.

```sh
forge test --match-path test/unit/money/ProtectorEntryExitTest.t.sol
```

For the full suite, set `ETHEREUM_RPC_URL`, `ARBITRUM_RPC_URL`, `BASE_RPC_URL`, `OPTIMISM_RPC_URL`, and `POLYGON_RPC_URL` in `.env` and run `forge test`. Fork tests select networks by the `[rpc_endpoints]` names in `foundry.toml`. The LI.FI integration test also uses `curl` and `python3` to fetch a live quote. [LI.FI test](test/integration/LiFiTest.t.sol)

To run only the Aave integration suite, set `OPTIMISM_RPC_URL` and run the command below.

```sh
forge test --match-path test/integration/AaveTest.t.sol
```
The [`test/`](test/) directory includes unit, fork, integration, fuzz, and invariant suites.

## License

The Business Source License 1.1 covers Pilot Technology Ltd.'s project source files marked `BUSL-1.1` and the bytecode compiled from them. The license specifies the terms for non-production use, the Additional Use Grant, and the transition to GPL-2.0-or-later. Third-party components are governed by their upstream licenses. [Full license](LICENSE)
