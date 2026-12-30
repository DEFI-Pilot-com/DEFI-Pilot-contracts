# Accepted security findings

This file tracks audit findings that are known to the team and accepted as part of the protocol design, deployment process, or operational model.

The operational conditions below state what the off-chain services that operate a strategy must ensure. The detailed monitoring rules and their thresholds are maintained by the platform and are not published.

## ProtectorV3

### Trust assumptions

Location: the whole system; see "Roles and their powers" for the roles.

The current Protector model fully trusts its four roles: the pilot, the platform, the maintenance admin and the aux registry admin. None of them acts against the holders or takes funds for its own needs, and none of them discloses its private keys. This is an assumption of the model, not a property enforced by the bytecode.

Consequences:

- Reader permissions, the balance guard (`ACTION_BALANCE_DELTA_LIMIT`, `ACTION_BALANCE_ROUNDING_LIMIT`, `ACCUMULATED_DECREASE_LIMIT`), the 1.05 health-factor buffer of the lending readers and the action lock protect against mistakes, faulty integrations and misbehaving external protocols. They are not a boundary against a malicious or compromised role, and holders must not rely on them as such.
- The balance limits are measured at the Protector's oracle prices, not at realisable value, and only inside the Protector's own transactions. A market-driven liquidation, the execution of a GMX request or the sale of tokens outside the accounted set is not measured. Production configurations must set these limits conservatively.
- A finding whose only precondition is that a role acts maliciously or that its key is compromised is accepted under this assumption, whichever power of the role it uses: trades, position risk, approvals, the choice of pools and markets, or the timing of entries, exits and fees. Such findings are not listed separately in this file.
- Findings that do not depend on the honesty of the roles are accepted on their own grounds: actions of third parties, failures of oracles and external protocols, honest mistakes of the operators, and the design of the contract.
- Monitoring that detects mistakes and external failures is kept. Monitoring whose only purpose was to detect a malicious role is not a condition of acceptance.

Losing a key is not covered by this assumption: a lost or unavailable key is handled by role replacement, see "Pilot and platform are replaced through stored candidates".

### Roles and their powers

Location: `src/ProtectorV3.sol` (`ProtectorStorage`, `ProtectorExtension`, `ProtectorV3`), `src/protocolReaders/maintenanceReader.sol`, and `src/protocolReaders/AuxRateReader.sol`.

The system has four roles. Two of them, pilot and platform, belong to each Protector. The other two, the maintenance admin and the aux registry admin, belong to separate readers and are not strategy roles. The aux registry is optional. Every funded Protector includes the production maintenance reader, with the permission bits of the contract indexes it will use set at deployment. Several acceptances below rely on it as the only exit when a regular reader refuses a call, and neither the reader list nor `contract_permissions` can be changed after deployment. All four roles are trusted, see "Trust assumptions".

| Role | Holder | Scope |
| --- | --- | --- |
| Pilot | operational address of the strategy manager | one Protector |
| Platform | dedicated 3-of-4 multisig | one Protector |
| Maintenance admin | a multisig separate from the pilot and the platform of every Protector that includes the reader: the client's own 3-of-4 multisig or a dedicated multisig of the company | every Protector that includes the maintenance reader |
| Aux registry admin | a 3-of-4 multisig of the company; it may be the platform multisig or share signers with it | every Protector that references the registry |

#### Protector: pilot and platform

Pilot and platform are symmetric. When an operation requires confirmation, the confirmation must be a signature of the other role (`_confirmer`, `_signedByConfirmer`).

| Operation | Initiated by | Confirmed by | Code |
| --- | --- | --- | --- |
| Normal strategy actions, within `ACTION_BALANCE_DELTA_LIMIT` and `ACCUMULATED_DECREASE_LIMIT` | pilot or platform | not required | `performMultipleActions` without signature |
| Depositing for a user; tokens are pulled from the user's address under the user's own approval | pilot or platform | not required | `increaseUserLiquidity` |
| Depositing into a Protector that has no LP supply and a positive NAV | pilot or platform | the other role | `increaseUserLiquidity` |
| Exiting a user; proceeds are always paid to the user's own address | pilot or platform | not required | `decreaseUserLiquidity` |
| Charging regular HWM fees, at most once per `REGULAR_HWM_FEE_COOLDOWN` per user | pilot or platform | not required | `chargeRegularHWMFees` |
| Emergency actions, with balance checks and accumulated decrease accounting skipped | pilot or platform | the other role | `performMultipleActions` with signature |
| Cross-chain transfer of TVL and user state via CCTP, only while the Protector is frozen | pilot or platform | the other role | `initForCCTPTransfer`, `transferTVLViaCCTPv2AndClearData` |
| Freezing the Protector | pilot or platform | not required | `toggleActiveState` |
| Activating a Protector that has no LP supply | pilot or platform | not required | `toggleActiveState` |
| Reactivating a Protector that has LP supply | pilot or platform | the other role | `toggleActiveState` |
| Whitelist changes | pilot or platform | the other role | `toggleWhitelisted` |
| Registering a candidate to replace the caller | pilot or platform | not required | `setReplacementHash` |
| Replacing the platform address | pilot | the platform's stored candidate, no signature | `replaceCounterpart` |
| Replacing the pilot address | platform | the pilot's stored candidate, no signature | `replaceCounterpart` |
| Lifting the action lock | the counterpart of the sender of the last batch | not required | `liftActionLock` |

An instance without LP supply, for example one that only collects rewards or a source after a migration, accepts its first entry without the other role's confirmation while its NAV is zero. Tokens that sit on it but are not accounted then belong to that first holder. This is accepted: rewards are moved on before they accumulate.

The contract does not check that a user asked to enter or exit; the pilot and the platform validate the user's instruction off-chain. The platform interface requests an approval only for the amount being deposited. The entry fee is split between the pilot and the platform by `HWM_FEE_PROPORTION`, and the exit fee goes to the platform. A user's own path is `requestUserLiquidityDecrease`. A full exit can execute at once with the action lock off and a gap from local main-token balance to NAV between zero and `EXIT_FEE / FEE_SCALE` of NAV, inclusive. Requests outside those conditions emit `DecreaseRequested` for pilot or platform execution. Depositing, exiting a user and charging HWM fees are closed during the action lock, see "Entry, exit and HWM charges are locked after every action batch". All exit paths revert while the Protector is frozen.

Most confirmation signatures are bound to the chain, the Protector address and a nonce (`_verifyConfirmerWithNonce`). `initForCCTPTransfer` builds its own digest in `_cctpInitDigest` with the same chain, address and nonce binding. The CCTP transfer signature (`transferTVLViaCCTPv2AndClearData`) covers the destination domain, the source Protector address, the function selector, the fee cap and the deadline. The digest omits the source chain ID and nonce. A compatible Protector at that address on another source chain can accept the same transfer signature through the deadline if its confirmer validates it. The digest has no amount either, so on the same chain the signature can be used again until the deadline, for any USDC balance present at that time; it is therefore given with a short deadline. Address replacement uses no signature.

Address replacement is designed for recovery from a lost or unavailable key. Each holder registers a backup address as a candidate in advance, and if its key is lost, the other role puts that candidate into the role. The details are in "Pilot and platform are replaced through stored candidates".

Freezing is unilateral by design: either role can stop the Protector on its own if it detects a problem. Reactivating a Protector that has users needs both roles. Until then `performMultipleActions` reverts with `E_50`, emergency batches included.

#### Maintenance reader: maintenance admin

The maintenance admin edits the maintenance reader's permission tables. It decides which calls, by selector or by exact calldata, the Protector may execute through this reader, and which action type, callee and approval receiver apply to each (`changeDataBySelector`, `changeDataByCalldata`). Nobody confirms these changes, but an entry takes effect for a Protector only after an emergency batch commits its hash in `reader_data`, see "Production maintenance reader is an emergency escape hatch".

The admin approves a call but cannot execute it. Maintenance calls can run only through the emergency path: in normal mode the reader's canary reverts the whole transaction. A maintenance action therefore needs three parties: the maintenance admin to allow it, and pilot and platform together to execute it. While the maintenance admin is also the pilot or the platform of a Protector, the reader refuses to authorise any action for that Protector (`maintainerIsNotPilotOrPlatform`, checked on every permission read). While any slot of this reader is active, every NAV read of the Protector reverts until an emergency batch deactivates it.

The maintenance admin is set once in the constructor. It is a multisig that is not the pilot or the platform of any Protector that includes the reader.

#### Aux rate registry: aux registry admin

The aux registry admin manages the list of tokens outside the basket that Protectors may account for, and their prices. Nobody confirms its changes. Each change emits `AuxTokenConfigChanged`.

| Operation | Code | Effect |
| --- | --- | --- |
| Listing a token | `addAuxToken` | the token becomes available for Protectors to activate |
| Replacing a token's price feeds | `setAuxTokenFeeds` | the token's price changes, to any value within the bounds the same admin sets, for every Protector that activated it, with no per-Protector approval |
| Replacing a token's price bounds | `setAuxTokenBounds` | if the current price is outside the new bounds, every rate read of the token reverts: every regular batch of every Protector that activated it, and every NAV read of those that hold it or have an active slot priced with it |
| Disabling a token (removal) | `setAuxTokenEnabled` | new Protectors can no longer activate the token; Protectors that already activated it keep accounting for it and pricing it |

The registry is shared: a single change applies to every Protector that references it. `admin` is set once in the constructor and has no setter. This is intentional: the address of the role never changes, and the people behind it are replaced inside the multisig, which rotates its owners without changing its address.

The structure of the roles is part of the model: platform, maintenance admin and aux registry admin are held by multisigs, never by externally owned accounts. The maintenance admin is never the pilot or the platform of a Protector it affects, and the reader enforces this. The aux registry admin may be the platform multisig; the platform alone can then change the price of every aux token of the Protectors it operates, which is within "Trust assumptions". The contracts do not check that a role address is a multisig. The role addresses and the signer sets are verified by the platform's deployment process and are not recorded in this repository.

### Position tokens are not listed, and each reader is connected once

Location: `src/ProtectorV3.sol`, constructor (`tokens`, `protocol_readers`); `src/protocolReaders/AuxRateReader.sol`, `addAuxToken`; every reader library that reports a position from a token balance of the Protector.

A reader library reports a position by reading the Protector's balance of the protocol's position token: an aToken, a Comet, fToken or vault share, a Curve or Uniswap V2 LP token, a Convex or Stake DAO stake, a Pendle PT, a GM token. No library checks whether that token is also a basket token or an active aux token. If it is, the position is counted twice, once by its reader and once as a token balance. The same happens when two reader instances with the same library are connected to one Protector and the same position is bound in both: slot uniqueness is checked inside one reader instance only. The balance guard does not reliably reject either case, because the double count is in the snapshot before and after an action.

This is accepted because it is excluded by configuration, not by code. The aux registry admin does not list position tokens of protocols that have a reader, and baskets do not include them. A funded Protector includes `maintenanceReader`, `ProdReader1`, `ProdReader2` where it is deployed, and the aux registry if it uses aux tokens, each at most once. The pilot and the platform verify the reader list at deployment, and it cannot be changed afterwards.

### Pilot and platform are replaced through stored candidates

Location: `src/ProtectorV3.sol`, `replacement_hashes`, `setReplacementHash`, `replaceCounterpart`, and the constructor (`pilot_replacement_hash`, `platform_replacement_hash`).

A role is replaced in two steps. First, a candidate is stored for the holder: `keccak256(abi.encode(new_address, salt))`. The holder registers it with `setReplacementHash`, and that write is its consent. A candidate can also be set at deployment through `Config`; there the deployer writes it. Protectors are deployed through the platform's web2 deployment client, the page and the server that hold the platform's candidate hash, and this client is trusted to write only the candidates of the two roles. Later, the counterpart calls `replaceCounterpart(new_address, salt)`: the platform replaces the pilot and the pilot replaces the platform. The hash must be registered as a candidate of the current holder of the replaced role, otherwise the call reverts with `E_63`; `new_address` must not be zero, the pilot or the platform (`E_59`). There is no path by which one role replaces the other without a candidate stored for the other.

This is intentional. No signature is checked when the replacement runs, so the replaced side cannot revoke its consent, a contract signer included. The previous design used a pre-signed signature, and a Safe pilot could invalidate it by changing its owners, threshold or fallback handler, and then pause the strategy for good. Neither call requires the Protector to be active, so a role can be replaced while the Protector is frozen.

The following consequences are accepted.

A candidate cannot be overwritten or deleted, and a used one stays in storage. While its holder keeps the role, the only way to retire a candidate is to replace that holder, because candidates are kept per holder address. A candidate key is kept with the same controls as a role key; its disclosure is excluded by "Trust assumptions".

The counterpart chooses the candidate, so it can pick only from what the holder registered. The counterpart therefore gets `(new_address, salt)` from the holder when the candidate is registered and checks the hash against `replacement_hashes` off-chain before relying on it.

Candidates are stored separately on every Protector instance and every chain, so registration is repeated for each instance. A new holder has no candidates until it registers them, and until then it cannot be replaced. The candidates of the replaced holder work against that address again if it ever holds the pilot or the platform role again, so a removed address is not given a role again unless its old candidates are acceptable. The replacement address must also differ from the maintainer of `maintenanceReader`, because `maintainerIsNotPilotOrPlatform` would otherwise disable that reader.

A replacement does not move LP. The replaced address keeps its LP and pays fees as a regular holder: at its next charge or exit it pays the HWM fee on everything above its HWM, which for a role that was paid in fee LP is most of its balance, and at exit the exit fee. While in the role, only the platform was exempt from the exit fee. Replacement is meant for a lost or compromised key, where this is accepted. Before a planned replacement, after charging the users, the counterpart can call `chargeRegularHWMFees` for the holder alone while it still has the role: this raises its HWM to its NAV without a fee, subject to the regular cooldown.

A candidate must not be the other role's address or one of its candidates. `replaceCounterpart` rejects an address that currently holds a role (`E_59`), so such a candidate becomes unusable once the other replacement has happened, and its holder can then no longer be replaced. The contract does not check this at registration; the counterpart checks it when it receives `(new_address, salt)`.

The contract cannot tell that a candidate exists: there is no getter and no event for it. Off-chain code checks a known hash in `replacement_hashes` with `eth_getStorageAt`; it cannot list the stored candidates from storage; their hashes are visible in transaction calldata. A holder without a candidate cannot be replaced. If that holder's key is lost, the Protector must not be frozen: reactivating it needs that same holder's signature, so user funds would stay locked. While it stays active, the other role alone closes the positions through regular batches and exits the holders. If a candidate is stored, the role is replaced first. Storing and checking the pilot's and the platform's candidates is therefore an operational precondition for letting users in, and it is repeated right after every replacement.

### Entry, exit and HWM charges are locked after every action batch

Location: `src/ProtectorV3.sol`, `performMultipleActions`, `liftActionLock`, `onlyUnlocked`, `requestUserLiquidityDecrease`, and `ACTION_LOCK_SECONDS`.

NAV can be off for a while right after an action batch. Every `performMultipleActions` call therefore stores `block.timestamp + ACTION_LOCK_SECONDS` as the end of a lock, emergency and empty batches included. Until then `increaseUserLiquidity`, `decreaseUserLiquidity` and `chargeRegularHWMFees` revert with `E_26`, and `requestUserLiquidityDecrease` only emits `DecreaseRequested`. `initForCCTPTransfer` and `transferTVLViaCCTPv2AndClearData` are not locked, because they run only while the Protector is frozen.

`liftActionLock` clears the lock. Only the counterpart of the sender of the last batch may call it, otherwise it reverts with `E_72`, and it needs no signature. Before any batch the pilot may call it too, with no effect. Nobody can lift the lock of its own batch, but the right follows only the last batch: after a pilot batch and then a platform batch, the pilot can clear the whole lock. Lifting early exposes entries and exits to whatever made NAV unreliable; this is within the trust placed in the two roles together.

The following consequences are accepted.

The lock has one fixed length, and it does not check that NAV has settled. A valuation that stays wrong for longer than `ACTION_LOCK_SECONDS` is not covered. There is no getter for the length or for the end of the lock.

The constructor requires a positive `ACTION_LOCK_SECONDS` and sets no upper bound. The end of the lock is stored as `uint40(block.timestamp + ACTION_LOCK_SECONDS)`, so a value from `2^40 - block.timestamp` to `2^40 - 1` wraps the end into the past and turns the lock off: entries and exits stay open right after a batch, including an exit requested from inside a batch while NAV is inflated. In the same way, `REGULAR_HWM_FEE_COOLDOWN` or `ACCUMULATED_DECREASE_EXPIRY_SECONDS` near the `uint40` maximum make `chargeRegularHWMFees`, or every regular batch after the first, revert with a panic. This is accepted because Protectors are deployed through the platform interface, which sets these durations itself, and the deployment is checked by several roles; the pilot does not enter them by hand. A Protector deployed in any other way must have these three durations checked to be far below the `uint40` maximum.

Every batch starts the lock, so batches sent more often than once per `ACTION_LOCK_SECONDS` keep the user's own exit path queued. A strategy operated continuously serves exits through `decreaseUserLiquidity` once the lock expires or the counterpart lifts it.

### Confirmed operations use state-bound signatures

Location: `src/ProtectorV3.sol`, `_verifyConfirmerWithNonce`, `_cctpInitDigest`.

Operations confirmed through `_verifyConfirmerWithNonce` (`toggleActiveState`, `toggleWhitelisted`, `increaseUserLiquidity`, emergency `performMultipleActions`) bind the signature to `block.chainid`, `address(this)`, the current `state`, and `keccak256(abi.encode(function selector, all decoded arguments except signature))`. `initForCCTPTransfer` binds the same chain, address and state, but hashes its arguments directly without a selector (`_cctpInitDigest`). Verification increments `state`, so a valid confirmation cannot be replayed after use or reused on another chain or Protector instance.

The signature is a separate proof and does not participate in the operation hash. Decoded arguments are re-encoded in full, so their inclusion does not depend on their position in incoming calldata or on the signature length. This supports variable-length ERC-1271 signatures without allowing an ignored signature suffix to carry unsigned actions.

For emergency batches, the immutable extension computes this hash through its pure `getActionsHash(bytes)` method called directly by the Protector. It decodes the full arguments and returns the same canonical hash; signature verification and nonce consumption remain in the Protector.

An invalid non-empty signature in `performMultipleActions` does not revert: the batch runs in regular mode and the nonce is consumed. Either role can therefore invalidate the outstanding confirmations of the other role while it can send a batch, that is while the Protector is active or has no LP supply. This also serves as a way to revoke a confirmation given by mistake. Such a batch starts the action lock and restarts the accumulated-decrease timer like any regular batch. If the batch reverts, for example because the NAV cannot be read, a state toggle still invalidates them. The CCTP transfer signature is not bound to the nonce and stays valid until its deadline. While a Protector with LP supply is frozen, a confirmation that was already given, for example for reactivation, cannot be revoked. Every state toggle also changes `state`, so a confirmation signed for the previous value cannot be used unless `state` returns to exactly that value. Later toggles can do this only within the same block timestamp and only while no LP is outstanding.

The earlier raw-calldata trimming scheme did not enforce that decoded actions were outside the excluded signature region. Its description here addressed length changes and replay, not that overlap, and must not be read as acceptance of unsigned actions. The source was fixed on 2026-11-13.

### A broken valuation dependency halts NAV reads by design

Location: `src/protocolReaders/ProdReader1.sol` and `ProdReader2.sol`, `getTokenBalances` and every reader library they call; `src/ProtectorV3.sol`, `getMainTokenTotalBalance`, `_getMainTokenTotalBalanceWithTracking` and `requestUserLiquidityDecrease`.

Price reads and position valuations in the balance-reading path are not wrapped in `try`/`catch`. If a price oracle, a protocol resolver or a reader library reverts, the whole NAV computation reverts, and with it deposits, both user exit paths, fee charging and every non-emergency action. A known instance is the Pendle oracle: `pendleLibrary` calls `getPtToAssetRate`, or `getPtToSyRate` and `previewRedeem` when only the yield token is accounted, with a fixed 900-second TWAP duration, which reverts once the market's observation buffer no longer covers that window. A stale aux rate is the same class of failure.

This is intentional, and it must not be "fixed" by catching the revert and reporting the position as zero. A silent zero removes value from NAV without anyone noticing: exiting users would be paid less than their share, remaining holders would absorb the difference, and the loss would be indistinguishable from ordinary market movement. A revert is a signal. It stops all value movement at once, the team sees the failure immediately, and the two strategy roles recover the position through an emergency action, which skips the balance snapshots but not the reader checks. Availability is deliberately traded for the integrity of the accounting.

The exceptions are narrow. Some lookups in the balance path are wrapped in `try`/`catch`. They fall into five groups.

- The `ownerOf` lookups in `uniswapV3PoolLibrary`, `uniswapV4PoolLibrary` and `pancakeLibrary` report the position as absent if the call fails. These calls revert only for a burned token id, and a burned position holds nothing, so absent is the correct answer. The position managers are immutable, so there is nothing else for these calls to fail on. Without the `try`, a `burn` action would revert, because the balance snapshot after it would read the burned id. In `pancakeLibrary`, a failed `userPositionInfos` lookup reverts the balance read so a staked position cannot drop out of NAV this way.
- Curve meta registry reads in `CurveLpValuation`: coins and balances. Missing coins or balances lead to valuation errors such as `CRV: no coins`, `CRV: coin count` or `CRV: pool balance`. Direct Curve slots take the LP token from the fixed allowlist and revert with `CRV: pool` on a lookup miss. Convex and Stake DAO use the same list to find the pool of an LP token. A nonzero Convex stake with no matching pool reverts with `CVX: pool`. On a lookup miss for a previously registered vault, Stake DAO reports the asset itself if accounted, or reverts with `SDAO: pool`. New Stake DAO slots require a listed Curve LP.
- `get_underlying_coins` in `CurveLpValuation`, for a stableswap pool without `stored_rates`, is a deliberate fallback. When it fails, the valuation uses `get_coins` instead. For a plain pool the coins are the same and the value is correct. For a lending or meta pool the coins are the wrapped ones, which are not accounted, and the position is reported as absent. The registry answers this call for every known pool type that was checked (factory plain, NG, old native, 2pool, 3pool, Aave lending), so it can fail only if the registry breaks while `get_coins` still works. This residual is accepted.
- Optional pool functions in `CurveLpValuation`: `gamma()` tells a cryptoswap pool from a stableswap pool, and `stored_rates()`, read with a low-level `staticcall`, gives coin rates. A pool without `stored_rates` is valued at par rates by design. When the rate source of a pool that has `stored_rates` fails, `get_virtual_price` reverts first, because it is read without `try` before the rates.
- Convex reward hook reads on sidechains in `convexRewardsLibrary`: `poolRewardLength`, and `rewardToken` and `earned` of each hook entry. A failure counts as no reward from the hook or from that entry, because the claim swallows the same failures and pays nothing for them. The difference is accepted: it is limited to pending hook rewards, not principal, and an entry whose `rewardToken` or `earned` fails while its `getReward` works is reported as 0 until it is claimed. The opposite case, an entry whose `earned` works and whose `getReward` reverts, is reported and never paid. An entry without code makes the whole hook count as zero, and a repeated entry counts once. `try` does not catch an answer that cannot be decoded, so it reverts, and `poolRewardList` is not wrapped. The same hook reads run for Stake DAO sidecars on sidechains, through `ConvexRewardsLibrary.getSidechainRewardBalance`. CRV that the gauge factory cannot pay, because its CRV balance together with the gauge's is below the amount to mint, is counted as zero for the same reason: the voter proxy swallows the failed mint.

Besides `try`, some reads use a low-level `staticcall` whose failure is handled: `_getPoolInfo` in `convexDepositLibrary` returns zeros and the caller then reverts with `CVX: pool info`; `CurveGaugeRewards` probes two `period_timestamp` ABIs and `inflation_params()`, and falls back to the other ABI, which is read without `try`. None of them yields a silent zero.

No price read is protected this way. Apart from the cases named above, no failed amount read turns into a silent zero.

A position can still be reported as absent, in whole or in part, without a failed read. First, every reader drops an asset in a token that is neither a basket token nor an active aux token. These are not reported at all: a Curve, Uniswap V2, V3, V4 or Pancake position with such a coin or pair token; a Pendle PT whose asset and yield token are both unaccounted; a Morpho market with a debt in such a loan token; a Fluid T1 position with such a collateral or debt token; the base supply of a Comet with such a base token; an earn-vault or fToken position with such an asset. Aave reports only the reserves of accounted tokens. The staking reward of a Pancake position is a separate entry in its own token, and it is reported or dropped independently of the pair. Second, a Uniswap V3, V4, Pancake or Fluid T1 slot reports nothing when its NFT is not owned by the Protector, and a Fluid T1 slot also when the NFT no longer belongs to the slot's vault. Third, the GMX reader values only the first 100 pending deposits and the first 100 pending withdrawals of the Protector. In `gmxLibrary`, GM, pending deposits and pending withdrawals of a market are valued at zero when a market token has no price at all or when the conservative GM price is not positive, see "GMX positions are valued at zero while the GM price is not available"; a stale price reverts. Deactivating an aux index that such a position depends on can reduce NAV. A regular batch rejects that decrease with `E_55`. An emergency batch skips this check. See "An emergency action may leave the NAV incomplete, including dropping a debt or a collateral".

For an active Comet slot with an unaccounted base token, the reader still calls `borrowBalanceOf`. A failed read reverts NAV. A nonzero debt reverts with `CMT: hidden debt` before the regular batch can check for a balance decrease.

The Uniswap V2 reader takes the Protector's share of a pair by `totalSupply`, before the protocol fee that the next mint or burn of the pair issues to `feeTo`. While that fee is pending, the position is overstated by its share of it, 0.03% in the measured case. The Pendle reader accepts a slot for a market that has already expired; PT in such a slot is redeemed normally. The gas of a NAV read grows with the length of the shared aux registry and with the number of active slots. A read or a batch that no longer fits a transaction is recovered by deactivating slots in an emergency batch.

This supersedes the earlier justification in this file, which accepted the behaviour on the grounds that audited readers and verified feeds "are not expected to revert". They can revert, the code does not defend against it, and that is the intended behaviour.

Accepting this carries two operational conditions. First, the emergency recovery path must be exercised and documented, because the acceptance rests on it entirely; the owner confirmed on 2026-11-27 that it has been exercised and verified. Second, every new external call added to the balance-reading path widens the set of failures that can halt the protector, and must therefore be added knowingly and named as such in the change description.

Such changes were made on 2026-10-23, 2026-10-30, 2026-11-16, 2026-11-19, 2026-12-01, 2026-12-02 and 2026-12-23. On 2026-10-30 `gmxLibrary` added `getDepositAmountOut` of the GMX Reader for every pending deposit. On 2026-12-23 `compoundCometLibrary` added `borrowBalanceOf` for a slot whose base token is not accounted. On 2026-10-23 `pancakeLibrary` added 10 calls for a staked position, to the farm, CAKE, the pool and the LMPool; if any of them fails, NAV reverts. `convexRewardsLibrary` added 22 calls on sidechains when the pool has reward slots and the Protector has a stake, to the reward pool, the booster, the Curve gauge, the gauge factory, CRV, the reward hook and its entries; if any of them fails, NAV reverts, except for the hook reads named above. On 2026-11-19 `StakeDAORewardsLibrary` added the protocol controller, strategy, locker, allocator, sidecar and Curve gauge projection calls (`CurveGaugeRewards`), and `convexRewardsLibrary` added the `pid()` and `token()` reads of L1 stash wrappers. A required read failure still reverts NAV. Inconsistent pending totals revert with `SDAO: pending` or `SDAO: credits`. All of them change only the reported rewards, so a failure can halt the Protector over a small part of its value. Recovery is the same emergency path. On 2026-11-16 `gmxLibrary` added a second `getMarketTokenPrice` call of the GMX Reader for every priced market slot and every priced pending withdrawal. On 2026-12-01 the Ethereum Stake DAO projection added `controller()` of the CRV minter and `time_weight(gauge)` and `time_total()` of the gauge controller. On 2026-12-02 `StakeDAORewardsLibrary` added `POLICY()` of the reward vault and `MIN_MEANINGFUL_REWARDS()` of the accountant. Reserved fees above the pending total, or fees above the new rewards, revert with an arithmetic panic rather than with `SDAO: pending` or `SDAO: credits`.

Since 2026-12-01, the Ethereum Stake DAO locker gauge projection adds CRV only up to the earlier of the controller's gauge and total checkpoints, capped at the current block time. It keeps the stored gauge integral and counts zero emissions after that limit. Pending CRV can therefore be understated until the controller is checkpointed. This replaces the `SDAO: gauge weights` revert.

### A gift of a token with an unreadable feed halts NAV reads

Location: `src/ProtectorV3.sol`, `_getMainTokenTotalBalanceWithTracking`, `_convertToMainToken` and `_getCachedPrice` (`E_60`, `E_61`), `receive`; `src/protocolReaders/AuxRateReader.sol`, `getAuxRate`.

In its own balance loop the Protector reads the price of a basket token only when the token's combined wallet and protocol balance is not zero; the native coin is read as `NATIVE_INDEX`. While a Uniswap V2, V3, V4, Pancake or Curve position is not empty, its reader reads the price of every non-synthetic basket token anyway (for Uniswap V4, even if the bound NFT is empty), so a stale basket feed halts NAV without a gift, see "A gift into a slot's position can block normal slot removal". Anyone can send the Protector a basket token, an active aux token or the native coin. A gift of 1 wei is enough to make that token's feed a dependency of NAV. If the feed is stale, paused or returns a non-positive answer, every NAV read reverts, as described in "A broken valuation dependency halts NAV reads by design": deposits, both user exit paths, fee charging, regular batches and the CCTP transfer stop. A Protector that does not hold the token at all is affected in the same way, and so is every Protector whose main-token feed is stale while it holds any dust of another token.

An emergency batch does not read NAV and can move the dust out, but anyone can send it again at the cost of gas. While the feed is temporarily unreadable, the halt ends when the feed updates again: the dust is then priced normally and does not need to be removed. A feed that is retired permanently is different:

- Aux token: the aux registry admin can replace its feeds (`setAuxTokenFeeds`), or the pilot and the platform remove its aux slot through an emergency batch. An inactive aux token is not accounted, so further gifts of it are ignored.
- Basket token: the token list and the feeds are immutable after deployment. Neither the token nor its feed can be replaced or removed, so a third party can keep the Protector halted by repeating the gift.

This is accepted. The gift moves no value out of the Protector, and the halt is the intended loud failure of a broken valuation dependency. Basket tokens are limited to major tokens used across the main protocols, with widely used Chainlink feeds: such a feed is unlikely to be retired, and a failure of it would affect DeFi far beyond the Protector. Aux tokens, whose feeds are more likely to change, can be reconfigured or removed as described above. A dust threshold is not introduced for the reason given in "A gift into a slot's position can block normal slot removal": an outsider would send slightly more.

Operational conditions:

1. The off-chain monitor checks the feed of every basket and active aux token of each Protector, including tokens the Protector does not hold, and alerts when a feed is stale or returns a non-positive answer, and on Chainlink deprecation notices for these feeds.
2. When a token's feed is broken, the pilot either freezes the strategy, or has the aux registry admin replace the feeds of an aux token, or removes the aux token from the Protector through an emergency batch.
3. A basket token cannot be reconfigured. In the unlikely case that a basket token's feed is announced for retirement, the strategy is wound down while the feed still works: positions are unwound, holders exit through the regular path, and the strategy continues, if needed, on a new Protector without that token.

### Direct full self-exit is a best-effort shortcut

Location: `src/ProtectorV3.sol`, `requestUserLiquidityDecrease`.

A user can complete a full withdrawal directly when the Protector is active, the action lock is off, and NAV exceeds the local main-token balance by at most `EXIT_FEE / FEE_SCALE` of NAV. The gap can be zero. Requests outside these conditions emit `DecreaseRequested` for pilot or platform execution. A frozen Protector reverts with `E_01`. While no lock is on, a NAV read that reverts makes the whole call revert, a partial request included.

This addresses the reported dust/ETH self-exit observation. A donation can still move the gap above the tolerance, especially when NAV is small. A zero exit fee sets the tolerance to zero. The payout uses the full oracle-valued NAV, and `E_32` still applies if the payout exceeds the local main-token balance. This can occur when the platform is exempt from the exit fee or the LP fee rounds down. Normal exits are processed by the pilot or platform, and the operational flow can use EIP-7702 delegated batching to process queued withdrawals while skipping requests that cannot be completed in a given pass.

### User withdrawal request intentionally has no reentrancy guard

Location: `src/ProtectorV3.sol`, `requestUserLiquidityDecrease` and `_decreaseUserLiquidity`.

`requestUserLiquidityDecrease` is not marked `nonReentrant`. The direct-exit path burns the user's LP before `MAIN_TOKEN.safeTransfer`, so a reentrant direct exit by the same user, which is always a full exit, reverts with `E_30`. It is not full checks-effects-interactions: the HWM update and the exit-fee mint to the platform run after the transfer, so during a transfer hook the LP supply excludes the pending exit fee, and a reentrant direct exit by another holder would be priced slightly high.

This is accepted only because main tokens never have transfer hooks: production strategies use main tokens such as WETH or USDC. A main token with sender or receiver hooks is unsupported, see "Only standard ERC-20 tokens are supported". Adding a reentrancy guard would be a defense-in-depth hardening, not a required fix for the current deployment model.

### Chainlink feed validation uses price and heartbeat checks

Location: `src/ProtectorV3.sol`, `_getCachedPrice` and `performMultipleActions`; `src/protocolReaders/AuxRateReader.sol`; `src/protocolReaders/gmxLibrary.sol`.

The contract requires positive feed prices (`E_60`) and a price younger than the configured heartbeat (`E_61`). In a regular batch ProtectorV3 pins the basket prices used in its balance snapshots in transient storage for the rest of the transaction; entries, exits, HWM charges and view calls read the feeds on every NAV computation. Readers such as `gmxLibrary` and `AuxRateReader` read feeds themselves, with the same two checks. Round completeness and sanity bounds are not checked for basket tokens. Aux tokens priced through `AuxRateReader` are additionally bounded by the registry's `min_rate` and `max_rate`, applied to the product of the token's feed chain, the price of one whole token in USD or ETH, before conversion into the main token. The L2 sequencer feed, when configured, is checked only at the start of a regular `performMultipleActions` (`E_51`), without a grace period; entries, exits and regular HWM charges do not check it, so after an L2 outage they can run at a price that is fresh by heartbeat but behind the market.

This is accepted because the deployed feeds are manually curated for each strategy, and the current checks are considered sufficient for the intended official Chainlink feed set. The configured heartbeat must exceed the feed's own heartbeat by a margin; with an equal value NAV reads revert with `E_61` for the seconds by which a regular update is late. Entries, exits and HWM charges are not additionally stopped during an L2 sequencer outage.

### Pendle TWAP lag is managed by operators

Location: `src/protocolReaders/pendleLibrary.sol`, `addTokenBalances`; `src/ProtectorV3.sol`, entry, exit and HWM paths.

PT is valued at the 15-minute TWAP in every balance calculation, including entry, exit, HWM and batch checks. This replaces the July 23 decision to retain immediate sensitivity to a lower spot through `min(spot, TWAP)`. The owner accepts a single valuation and moves the response to spot/TWAP divergence to the operators. Entries and exits are executed manually by the pilot or the platform. Before an entry or exit request is approved and before a regular HWM charge, the operators' tooling checks the spot/TWAP divergence of the Pendle markets, and for the Curve pools only an overstated valuation, against a threshold set off-chain, independently of the on-chain action limits, and warns the pilot when the divergence is exceeded.

After a spot fall, TWAP may remain higher. An exit executed against that higher NAV overpays the exiting holder at the expense of the remaining holders, and regular HWM charges and HWM crystallised on exit can use a value above what is currently realisable. The balance limits of protocol actions do not prevent this. The operators suspend entries, exits and regular HWM charges when the divergence is rejected by the monitoring rule.

For each active market with a nonzero PT balance, compare spot and 15-minute TWAP in the same block. Use `getPtToAssetRate` with periods of 0 and 900 seconds for the asset path, or use `getPtToSyRate` with the same periods and the same `previewRedeem` conversion for the yield-token path. Check divergence in both directions before, after and between strategy PT sales. Record the Protector, market, PT balance, both rates and block number. Report failed reads explicitly.

Both roles suspend entries, exits and regular HWM charges when the divergence meets the owner's rejection criterion. Recheck the observation before submitting any of these calls, including after the action lock expires. Monitor executed entries, exits and HWM fees by either role, including fees charged on exit. For alerts, record the submitting role, recipient, Protector, market, transaction hash and block number.

The suspension is an operational policy, not an on-chain block, and monitoring can miss an operation or react after it is included.

A direct user request still executes only for a full LP exit, while active and unlocked, when NAV exceeds the local main-token balance by at most `EXIT_FEE / FEE_SCALE` of NAV, see "Direct full self-exit is a best-effort shortcut". This is a numeric condition, not a ban whenever PT is held. A holder can exit directly, without any operator check of the spot/TWAP divergence, while PT and all other positions together are worth no more than that tolerance. Such an exit can overpay by at most the tolerance multiplied by the divergence, and the holder pays the exit fee on the whole amount. When the monitoring rule rejects the divergence, the operators stop this path only by freezing the Protector or by keeping the action lock on. If the active request passes its input and LP checks but does not qualify for direct execution, it is queued for an operator. A frozen Protector still reverts with `E_01`. Outside the action lock, a failure in the NAV read reverts the request rather than queueing it; during the lock NAV is not read and the request is queued.

TWAP damps a one-block change in the market's implied rate, but it still uses current SY/PY indexes and SY conversion quotes. Sustained manipulation or a temporarily elevated TWAP remains a risk. Unlike `min(spot, TWAP)`, TWAP alone does not fall back to the lower spot when spot returns after an upward distortion. The cost and duration needed to distort it are market-dependent, not a guaranteed requirement to hold a price for the entire window. Oracle failures still revert and Pendle minimum-output checks from TWAP remain in place.

### Constructor parameter bounds are checked during deployment operations

Location: `src/ProtectorV3.sol`, constructor.

Some configuration values, including fee bounds and role addresses, are not fully constrained on-chain. Not checked on-chain: fee rates and `HWM_FEE_PROPORTION` against `FEE_SCALE`, non-zero role addresses, balance and accumulated-decrease limits, `MAX_MT_TOTAL_TVL`, the three durations against the `uint40` range, the declared `token_decimals` and `feed_decimals` of every basket token, the `price_feed`, `heartbeat_minutes`, `is_usd_denominated` and `is_synthetic` of every token, that the WETH feed is ETH/USD and that the WETH entry is not synthetic, that `aux_reader_index` points to an aux registry, `contract_permissions`, the CCTP addresses and domain, and the sequencer feed. The Protector reads the main token's own decimals, but the reader libraries use the declared values, the main token's included. The constructor only requires the main token, native wrapper and USDC entries not to be synthetic. A token or reader list longer than 255 entries is truncated before its length is checked. A wrong decimals entry misprices that token in every NAV read. Incorrect values could create unusable or economically invalid deployments.

This is accepted because deployments are reviewed manually by the pilot and platform before use. Configuration validation is part of the deployment process rather than fully enforced in bytecode.

### Only standard ERC-20 tokens are supported

Location: `src/ProtectorV3.sol` and the protocol readers in `src/protocolReaders/`.

The Protector and its readers assume every token behaves as a standard ERC-20. This covers the main token, basket tokens, aux tokens, and reward tokens that arrive at the Protector. Standard means four things. A transfer moves exactly the requested amount. A balance changes only through transfers. Nobody can spend the owner's tokens without an approval the owner granted. A transfer does not call the sender or the receiver.

Tokens that break this assumption are not protected by the Protector's checks. Examples are fee-on-transfer tokens, rebasing tokens, tokens with transfer hooks such as ERC-777, and tokens with built-in approvals, such as a hardcoded infinite approval to Permit2 (the default in recent Solady ERC20, `_givePermit2InfiniteAllowance()`) or to the token's creator. With such a token the Protector's accounting can be wrong, a hook can reenter the direct exit, and a built-in approval lets a Permit2 spender move the token out past the balance guard.

This is accepted for two reasons. First, strategies use large official tokens. On 2026-09-25 all 95 token–network pairs in the strategy database on Ethereum, Arbitrum, Polygon, Base, and OP were checked: `allowance(random, Permit2)` is zero for every one. BSC and Robinhood Chain were added later, and their tokens are checked when they are listed. Second, the Protector cannot defend itself against every non-standard behaviour. The behaviour of a token is reviewed before it is listed in a basket or in the aux registry. A token known to break the assumption is listed only if it belongs to one of the two accepted groups:

- Rebasing coins of allowlisted Curve pools, such as stETH. Their balance grows without transfers, which raises the NAV between actions, and a transfer can move one or two base units less than requested, which stays within the dust floor.
- Tokens with a built-in allowance to Permit2, for example the Uniswap wrapper tokens on Robinhood Chain. A spender that the Protector approved in Permit2 can move such a token out at any time, past the balance guard. The pilot and the platform do not grant such a Permit2 allowance; this is within "Trust assumptions".

### CCTP migration loops over all migrated users

Location: `src/ProtectorV3.sol`, `initForCCTPTransfer` and `transferTVLViaCCTPv2AndClearData`.

CCTP migration functions process the provided user list in a single transaction. A very large number of users with non-zero LP balances could exceed the per-transaction gas limit.

This is accepted because strategies are not expected to have a large number of LP holders. If a strategy ever has too many users to migrate safely in one transaction, that strategy should not be migrated with this flow. In practice, CCTP is primarily used to pull rewards from other networks, where there are usually zero LP users.

The destination-side initialization path is the limiting side because it writes HWM data and mints LP balances for each user. A fork measurement on Arbitrum with the real Circle `MessageTransmitter` gives the 30M execution-gas boundary at 414 non-zero users: 413 users cost about 29.91M gas, 414 users about 29.998M gas, and 415 users about 30.09M gas. Operationally, migrations should stay below that hard edge because 414 users leaves only about 2.4k gas of margin in the measured environment. The zero-user reward-pull flow is not affected by this limit. The measurement predates the non-transferable `LpToken` of 2026-12-09, whose mint emits one fewer indexed topic and does not read an owner from storage, about 0.45k gas less per user. The boundary is therefore about two users higher. Ethereum, Base and OP cap one transaction at 2^24 gas, calldata included, which fits about 225 new holders.

One transfer is a single `depositForBurn` of the whole USDC balance. Circle limits the amount of one burn (`burnLimitsPerMessage`, 10,000,000 USDC on Ethereum, Arbitrum, Base, OP and Polygon on 2026-11-18) and requires a positive amount and a `max_fee` below it. A transfer outside these bounds reverts and the Protector stays frozen, so a strategy above the burn limit is not migrated with this flow.

### CCTP confirmation data is bound to current state

Location: `src/ProtectorV3.sol`, `handleReceiveFinalizedMessage` and `transferTVLViaCCTPv2AndClearData`.

CCTP receive data is stored under a key that includes the Protector's `state` at the moment the message is received, and is accepted only with finality threshold 2000 or higher. If a state-changing or nonce-incrementing operation is executed between `handleReceiveFinalizedMessage` and `transferTVLViaCCTPv2AndClearData`, the stored confirmation is no longer reachable by the transfer path and the migration transfer reverts, unless the transferred LP total is zero.

A confirmation message does not expire. An attested message relayed later is stored under the state current at relay time, and the last relayed message overwrites the previous one, so repeating `initForCCTPTransfer` does not revoke the hash of an earlier initialisation whose message is still undelivered. The stored hash must still match the source's LP and HWM data, and the transfer needs the other role's signature.

The destination Protector is activated only after the USDC has arrived; otherwise a holder's own exit can burn LP for an understated or zero payout.

The timing dependency is accepted for this operator-run flow. Operators should avoid unrelated confirmed operations between receiving the confirmation and sending the transfer. The receive hook checks the configured Circle message transmitter and the finality threshold, and requires the remote sender address to match the local Protector's address. The zero-LP path skips LP/HWM confirmation for incentive collection and still requires pilot/platform authorization plus a confirmation signature from the other role.

Circle lets anyone relay an attested message, because the confirmation is sent with a zero `destinationCaller`. A third party that holds an earlier undelivered confirmation can relay it after the current one. It overwrites the stored hash, and the transfer reverts with `E_93` until a new confirmation from `initForCCTPTransfer` is relayed; a delivered message cannot be relayed again. This delays the migration while the Protector stays frozen and moves no funds. This is accepted.

The source Protector uses its own address as the CCTP mint recipient on the destination chain. By the system model that address holds the strategy's Protector on the destination chain: both are created at the same nonce of the same `CreateDeployer`. A Protector deployed in any other way has no such pair. The owner of that `CreateDeployer` is treated as the pilot's key and is covered by "Trust assumptions". The pilot and the platform therefore do not verify the code at the destination address before signing the transfer.

For both LP migration and incentive collection, `transferTVLViaCCTPv2AndClearData` sends the full local USDC balance. It values the USDC in the main token and allows a NAV gap from zero through `EXIT_FEE / FEE_SCALE` of NAV. A gap outside this range reverts with `E_91`. Other assets and positions stay on the source. After LP migration the destination share value reflects the assets received there.

### CCTP destination-side setup is confirmed and covers the whole LP supply

Location: `src/ProtectorV3.sol`, `initForCCTPTransfer`.

The destination side of a CCTP migration sets LP balances and rewrites `hwm_registry` for the supplied user list. It requires a confirmation signature from the other strategy role over `_cctpInitDigest`, which includes `block.chainid`, the destination Protector address, its current `state`, `source`, and the full `users`, `lps` and `hwms` arrays. The call advances the nonce. This signature is separate from the migration hash sent to the source chain and from the signature required to send the source TVL.

After setting the listed balances, `initForCCTPTransfer` requires the destination LP total supply to equal the sum of `lps`, otherwise it reverts with `E_83` before sending the confirmation message. Users are strictly sorted without duplicates, so this excludes any positive LP balance outside the signed list. A failed call rolls back all LP, HWM and nonce changes.

Initialization can be repeated with a fresh signature; an earlier undelivered confirmation is not revoked, see "CCTP confirmation data is bound to current state". Any previous destination holder who is no longer part of the migration must be included with `lps[i] == 0` to burn the old LP. Use the same ordered list on the source, including those zero-balance entries, with matching HWM data. The source side separately checks the migration hash against its LP and HWM data and requires its LP supply to be zero after burning every listed balance.

### Synthetic-token filtering preserves token indexes

Location: `src/ProtectorV3.sol`, `getTokensInfo`, `getAuxTokensInfo` and `_resolveSlot`; `src/protocolReaders/AuxRateReader.sol`, `getAuxTokens`; `src/protocolReaders/libraries/BalanceAccumulator.sol`.

When `getTokensInfo(..., no_synthetic = true)` skips a synthetic token, it leaves the corresponding array slot as `address(0)` instead of compacting the token list. This preserves token indexes for readers that map balances back into Protector token indexes. `getAuxTokensInfo(false)` has the same zero holes for inactive and synthetic aux slots.

This is accepted because the lookup helpers (`findPriceSlot`, `priceSlot`) do not skip zero entries themselves, but every current caller rejects `address(0)` before the lookup (`_isAccountedToken`), maps native `address(0)` to the native wrapper first (`_resolveNative`), or drops zero-address entries in `reportBalance` and `addBalance`. Future readers must apply the same rule before calling the lookup helpers and must not treat a zero-address hole as a valid tracked token. `_resolveSlot` in the Protector matches a reported token against the same arrays; it never receives the zero address with a non-zero amount, because `reportBalance` and `addBalance` drop it.

### Discount-factor and HWM accounting invariants are intentional

Location: `src/ProtectorV3.sol`, `_decreaseUserLiquidity`, `_chargeHWMFeeAndUpdateHWM`, `_distributeFees`, and `getDiscountFactor`.

Withdrawal accounting computes the discount factor before the HWM fee flow. The HWM fee flow burns fee LP and mints the same LP amount to the fee recipients, so total LP supply is preserved and the previously computed discount factor remains valid for the withdrawal.

On an exit the HWM is raised to the current NAV when the NAV is above it, the HWM fee being charged on that gain, and is then reduced in proportion to the LP burned. If the strategy is truly underwater and the discount factor is zero, the payout is zero because NAV is zero or negative. A negative NAV sends user requests to the queue. With zero NAV and an empty local main-token balance, the gap is zero.

An exit executed while NAV is temporarily understated or non-positive burns the user's LP for the understated payout, and the difference accrues to the remaining holders once NAV recovers. For operator exits this is excluded operationally, see the operational conditions of "An emergency action may leave the NAV incomplete, including dropping a debt or a collateral". A holder's own direct exit is not in the operators' hands. It executes whenever the understated NAV is within the exit-fee tolerance of the local main-token balance, which is the case when everything outside the wallet has dropped out of the valuation. It is stopped only by freezing the Protector or while the action lock is on.

### HWM fee crystallisation on exit is not bounded by the regular charging cooldown

Location: `src/ProtectorV3.sol`, `_decreaseUserLiquidity`, `_chargeHWMFeeAndUpdateHWM`, and `chargeRegularHWMFees`.

The `REGULAR_HWM_FEE_COOLDOWN` check exists in one place only, in `chargeRegularHWMFees`, which also advances `last_regular_update`. The exit path reaches the same `_chargeHWMFeeAndUpdateHWM` through `_decreaseUserLiquidity` without consulting that cooldown and without advancing the timestamp, and it charges the fee on the user's whole position rather than on the fraction being withdrawn, because `lp_amount_points` is not applied until after the fee call returns. An operator can therefore crystallise a user's high-water mark outside the regular schedule.

When the value of the holder's LP exceeds their HWM, the contract calculates the fee on the gain and records the position value before the fee as the new HWM. The fee is paid in LP, so the holder has fewer shares exposed to subsequent price changes.

Total fees depend on the timing of charges. An early charge can lower the total fee even when the LP price rises throughout, because subsequent gains accrue on fewer shares. A charge at an interim peak can also collect a fee on gains that are gone by the next scheduled charge. A full exit clears the holder's HWM, so after a re-entry during a drawdown the recovery is subject to the HWM fee. This dependence on timing is accepted.

The regular cooldown runs from the date the regular charge actually executes. Delaying a regular charge moves the next eligible date.

`_decreaseUserLiquidity` rejects `lp_amount_points == 0` with `E_31`. This does not guarantee that funds move: the withdrawn LP is `lp_balance * lp_amount_points / 1e18`, which rounds to zero whenever `lp_amount_points < 1e18 / lp_balance`. LP amounts use the main token's decimals, so for a 6-decimal main token `lp_amount_points = 1` withdraws nothing for any holder below 1e12 tokens. Such a call still crystallises the whole position, because the fee is computed from the full LP balance before `lp_amount_points` is applied.

This is accepted. Either strategy role can reach this state for any holder: `decreaseUserLiquidity` does not check that the user queued a request, and a share as small as one point is enough. The direct self-exit takes only 100%. At most dust of the main token moves and the other holders are not affected, but the holder's fee LP is burned and the same amount is minted to the pilot and the platform. Compared with the next regular charge, the call moves the charge earlier. Made at an interim peak, it also collects a fee on gains that are gone by the next regular charge, as described above.

One implementation detail is recorded here because it constrains a future change rather than the current code. `chargeRegularHWMFees` writes `last_regular_update` before it calls `_chargeHWMFeeAndUpdateHWM`, so the window is consumed whether or not a fee was actually taken. Under the current `onlyPilotOrPlatform` gate this is harmless, because only the fee recipient can burn its own window. It stops being harmless if charging is ever opened to anyone: a user could then call the function every period while NAV sits below the mark, consume the window with a zero charge, and never pay the fee at all. Moving that write under a "the fee was actually charged" condition is a precondition for opening the function, not an improvement on its own.

### Emergency actions intentionally bypass balance checks

Location: `src/ProtectorV3.sol`, `performMultipleActions`.

Normal strategy actions are checked against before and after balance snapshots, configured loss limits, and the accumulated decrease limit. When a relative delta or rounding check applies to a mixed balance change, it uses the larger of the tracked increase and decrease as its base. The difference must fit within either the relative limit or the rounding floor (`_deltaFloor`). A tracked decrease with no tracked increase is allowed only up to the rounding floor. A larger pure decrease reverts with `E_56`.

When one strategy role calls `performMultipleActions` with a valid confirmation signature from the other role, the batch skips balance checks and accumulated decrease accounting. Flash-loan callbacks in the batch also skip their initial snapshot and per-action balance checks. Every relative amount is replaced with zero, so the executed action can differ from the signed bytes. Reader validation and callback restrictions still apply. This lets the two roles recover positions when NAV cannot be calculated. The emergency mode also skips the sequencer check (`E_51`). It is not available while a Protector with LP supply is frozen (`E_50`), and it starts the action lock like any batch.

### An emergency action may leave the NAV incomplete, including dropping a debt or a collateral

Location: `src/ProtectorV3.sol`, `performMultipleActions` (emergency mode skips the balance snapshots), `_activateContractAndStoreReaderData` (slot removal); lending readers `aaveLibrary.sol`, `compoundCometLibrary.sol`, `fluidVaultT1Library.sol`, `morphoMarketLibrary.sol`; `src/protocolReaders/AuxRateReader.sol` (aux slots).

An emergency action skips the balance checks entirely (see "Emergency actions intentionally bypass balance checks"). The reader calldata checks still apply, but nothing compares the NAV before and after. In particular, an emergency action may remove a reader slot or an aux slot while a position is still open in it. The effect on NAV depends on the lending position.

- Removing a debt token makes Aave stop reporting that debt. For a debt-only exposure to the removed token, the NAV rises by the debt amount. Any deposits in the same removed token also leave accounting. Morpho drops the whole market when a nonzero debt has an unaccounted loan token, removing its collateral and any loan-token supply as well as its debt; for a collateral-and-debt position, the NAV falls by the collateral net of the debt.
- If a Comet slot stays active after its base token is removed, a nonzero base debt makes the next NAV read revert with `CMT: hidden debt`. With zero debt, the reader still reports collateral and omits the base supply.
- Where collateral and debt are accounted independently, removing the collateral token drops the collateral from the NAV while the debt stays, so the NAV falls and may become negative. Fluid T1 instead drops the whole position if either nonzero leg has an unaccounted token. Removing a reader slot drops everything that slot reports.

This is used on purpose. Removing an aux slot is the standard way to recover a Protector whose NAV reads are blocked by a broken feed (see "A broken valuation dependency halts NAV reads by design"), and the operators may need to drop a collateral or a debt from tracking to do it.

This is accepted. An emergency action is sent by one strategy role and confirmed by the signature of the other, and the platform is a dedicated 3-of-4 multisig. The emergency path is a recovery tool of the two trusted roles together and may leave the NAV temporarily incomplete.

Operational conditions:

1. Before an emergency action that removes a slot with an open position, the signers check its effect on the NAV. The platform console must compute the NAV after the batch on the Protector itself and ask for separate consent when the batch changes slots and the NAV.
2. The pilot and the platform do not leave the NAV incomplete. When an emergency batch removes a position from tracking, the same batch returns its funds to the NAV: the debt is repaid and the collateral withdrawn before the slot is removed, or the recovered assets are converted into an accounted token. If the payout comes later, as with GMX, the slot is removed only after it arrives. Entries, operator exits, HWM charges and CCTP transfers are not executed while the NAV is incomplete.

These are requirements for the operators and platform tooling, not checks enforced by ProtectorV3. The console implementation is outside the scope of this repository and is not verified here.

### GMX positions are valued at zero while the GM price is not available

Location: `src/protocolReaders/gmxLibrary.sol`, `_aggregateDepositsIntoBalances`, `_buildDepositCtx` and the GM balance and pending withdrawal valuation.

A pending GMX deposit is valued at the lower of the deposited tokens' value after the deposit and withdrawal fees and the value of the quoted GM output after the withdrawal fee. The GMX deposit quote already includes the deposit fee and price impact. GM is priced at the lower of the prices returned by the GMX Reader under the withdrawal and trader PnL caps.

A pending deposit, a pending withdrawal and the GM balance of the slot's market are valued at zero in either of the following cases.

- The strategy has no tracked price for the market's index, long, or short token. For example, the index token's aux slot was deactivated during emergency recovery.
- The selected GM price is not positive. The GMX Reader caps the counted trader profit, so the price is not negative; the reader treats a non-positive price as zero only defensively.

If a required price feed is stale or reverts, or a required GMX Reader call reverts, the NAV calculation reverts.

This is accepted. If a price was removed in an emergency, the incomplete NAV is covered by [An emergency action may leave the NAV incomplete, including dropping a debt or a collateral](#an-emergency-action-may-leave-the-nav-incomplete-including-dropping-a-debt-or-a-collateral): until the NAV is complete again, the operators do not execute entries, operator exits or HWM charges. A price that was present when a request was created can be missing later only after an emergency batch: a GMX position cannot be opened with a market token that has no price, because the reader rejects the deposit (`_isPricedToken`, `E_41`), and a regular batch cannot remove the price later, because deactivating the aux slot lowers the NAV and is rejected with `E_55`. The funds are not lost: GM stays on the Protector's balance and pending requests stay with GMX; only their valuation is missing. For pending requests the understatement is temporary: the keeper executes the request or it is cancelled (after the request expiration, in a regular or an emergency batch: the reader allows the Protector to cancel its own request) and the tokens come back. GM held on the balance would stay valued at zero until the price is restored. Under "Trust assumptions" this does not happen: when an emergency batch removes the price of a market token, the pilot and the platform unwind the positions that depend on it in the same recovery, so that no holder's balance is affected (see condition 2 of "An emergency action may leave the NAV incomplete, including dropping a debt or a collateral").

Operational condition: the off-chain monitor alerts when a GM market with a pending deposit or withdrawal of a Protector has a pool value at or below zero, and when a pending request of a Protector is valued at zero while its tokens are tracked.

### GMX requests are executed outside the Protector's transactions

Location: `src/protocolReaders/gmxLibrary.sol`.

- Execution. A GM deposit or withdrawal is created in a batch and executed later by a GMX keeper. The balance guard measures only the creation. The price impact, the fees and the pool composition at execution are bounded by the minimum output the reader requires, the quote less `ACTION_BALANCE_DELTA_LIMIT`, which GMX enforces. Within that bound the loss is not seen by the guard and is not added to `ACCUMULATED_DECREASE_LIMIT`. A request of another account executed in between changes the result. If the minimum output is not met, GMX cancels the request and returns the funds; the pilot repeats it.
- One request per market. While a request of the Protector is pending in a market, the reader rejects a new request in that market. An urgent exit first waits for the pending request to execute, or cancels it after it expires.
- First 100 requests. The reader values the first 100 pending deposits and the first 100 pending withdrawals of the Protector. Further requests are not in the NAV, and the pilot does not keep more.
- Disabled market, retired router. The reader calls the ExchangeRouter fixed at its deployment. If GMX retires that router, the position is moved through `maintenanceReader`, and GMX is not used in that Protector afterwards. While GMX keeps a market disabled, its GM stays in NAV but cannot be redeemed.
- Emergency withdrawals. The minimum-output check of a withdrawal uses the Protector's prices in an emergency batch too, so a withdrawal while a market-token feed is stale goes through `maintenanceReader`. At execution GMX also checks its own Chainlink feeds and rejects one older than 25 hours.
- Synthetic index tokens. A synthetic aux entry for a GMX index token must declare the decimals that GMX uses for that token. The registry does not check these decimals. A wrong value misprices GM, sometimes by only a few percent, and the rate bounds do not detect it.

This is accepted under "Trust assumptions" and the three-party maintenance path.

### The accumulated decrease budget does not refill while the protector is in use

Location: `src/ProtectorV3.sol`, `performMultipleActions`, `accumulated_total_decrease`, and `ACCUMULATED_DECREASE_EXPIRY_SECONDS`.

Every non-emergency batch writes `last_decreased = block.timestamp`, including a batch that causes no decrease at all. The accumulated counter is carried into the next batch whenever `block.timestamp < last_decreased + ACCUMULATED_DECREASE_EXPIRY_SECONDS`, and is reset to zero otherwise. The period is therefore measured from the last activity of any kind, not from the last loss.

This is intentional. `ACCUMULATED_DECREASE_LIMIT` is meant to be a budget for a strategy under operation, not an allowance that is handed out again every period. A strategy that keeps transacting never reaches a fresh window. Clearing the counter requires both roles to stand the protector down completely for the full period.

The accepted cost is that legitimate decreases accumulate over the working life of an active strategy, and a strategy that has been operated continuously will eventually be stopped by `E_58` until it is idle for the full period. The emergency path stays available throughout, since emergency batches neither check the counter nor refresh the timer.

The decrease points of an action are computed as `delta * 1e18 / uint256(total_balance)`. A negative NAV after an action is cast to a huge number, so the action adds about zero to the counter, and a NAV of exactly zero reverts with a division panic instead of `E_58`. This is accepted: a negative NAV needs an effective loan-to-value above 99%, beyond the 98% maximum measured through the current readers on 2026-08-26, and under "Trust assumptions" the operators unwind the positions long before that.

### Tokens outside the accounted set are not seen by the balance guard

Location: `src/protocolReaders/uniswapSwapLibrary.sol`, `pancakeSwapLibrary.sol`, `lifiLibrary.sol`; reward libraries `merklLibrary`, `convexRewardsLibrary`, `stakeDAORewardsLibrary`, `compoundRewardsLibrary`; `src/protocolReaders/libraries/BalanceAccumulator.sol`, `addBalance`.

A token is accounted only if it is in the basket or in an aux slot that is active on this Protector. Any other token is invisible to NAV and to both balance limits. In practice these are protocol rewards: they arrive when the pilot claims them, and they stay unaccounted until their aux slot is activated.

The swap gates check the recipient and the last token of the route (for Uniswap V4: the settle and take currencies and the absence of hooks), not the token being sold, the amount or the minimum output. A sale of an unaccounted token at a bad price is therefore not seen by the guard; a sale of an accounted token is.

Rewards that are not accounted are also missing from the NAV. Every reward token that has a price source is therefore listed in the aux registry, and the pilot activates its aux slot on the Protector before claiming it, so that the reward is accounted like any basket token. The value of rewards that cannot be listed because no price source exists, and of listed rewards between the claim and the activation of their slot, is accepted as small relative to the Protector's balance. For a Convex stake the pilot also keeps the pool's rewards slot active while the stake is open. The pilot does not deactivate the aux slot of a reward token while a position that earns it is open. Deactivation at a zero balance passes the balance guard, and from then on the reward leaves the NAV and the guard as it is claimed; for a staked position this can be its whole yield.

### Native value left in the callee can be taken by anyone

Location: `src/ProtectorV3.sol`, `_performAction` (`_callee.call{value: action.native_value}`); the readers of payable targets: Uniswap V3 and PancakeSwap position managers, Uniswap and PancakeSwap Universal Routers, Uniswap V4 PositionManager, GMX ExchangeRouter, Pendle Router, Curve pools, Fluid T1 vaults (`operate`), Fluid fTokens (`depositNative`), the wrapped native token (`deposit`).

The pilot sets `native_value` of an action freely, and the readers do not see it: `getActionTypeBySelector` and `getActionTypeByCalldata` receive only the selector or the calldata. A payable target that does not spend all of it keeps the rest, and several of them let any caller take it in a separate transaction: `refundETH` of the position managers, `SWEEP` of the routers and of PositionManager V4, `sendNativeToken` of the GMX router, a Pendle multicall. An honest mistake therefore leaves the remainder to whoever takes it first. In the Curve pools the remainder becomes a reserve shared by all LPs or stays in the pool.

The native coin is valued as the wrapped native token, so native value that leaves the Protector is seen by the balance guard as a decrease of that token and is bounded by the action's balance rule. It reaches `ACCUMULATED_DECREASE_LIMIT` only when the action's tracked decrease exceeds its tracked increase. An action whose increase at oracle prices covers the lost native value, for example a removal of DEX liquidity that pays more than the position was valued at, passes the rule and adds nothing to the counter. A repeated mistake of this kind is therefore not stopped by the accumulated limit. An emergency batch is not bounded by the guard; it requires the other strategy role's signature ("Emergency actions intentionally bypass balance checks").

This is accepted. A check in the Protector that the callee's native balance does not grow was prototyped and works, but it needs moving the flash-loan callbacks to ProtectorExtension to fit the bytecode limit and is not adopted.

Operational conditions:

1. For a native Universal Router V4 swap, send `amountIn` and use a final ETH `SWEEP` in the same call to return the router's remaining ETH to the Protector. Use `SWEEP(address(0), Protector)` after a native PositionManager V4 operation. Send exactly the sum of `sendWnt` in a GMX multicall, `netTokenIn` in a native Pendle entry, and the ETH leg of a Curve native entry. Send exactly the amount to wrap in `deposit()` of the wrapped native token, exactly the native collateral or the native repayment of a Fluid T1 `operate`, and exactly the amount of a Fluid fToken `depositNative`. Send no native value for any other action.
2. The off-chain monitor compares the native value of each Protector action with what the target spent and alerts on a remainder.

### Losses inside a flash-loan callback reach the accumulated decrease only by their net result

Location: `src/ProtectorV3.sol`, `performCallbackActions`, `performMultipleActions`, `_requireAllowedBalanceChange`.

In a regular batch, every nested action of a flash-loan callback is checked against its own balance rule, including `ACTION_BALANCE_DELTA_LIMIT`, but its decrease points are discarded. The accumulated decrease counter sees the flash loan as one outer action, measured from before the loan to after the whole callback. A loss in one nested action is therefore offset by a gain in another: a swap that loses 1 % followed by an action that gains 1 % adds 1 % to the counter in a regular batch and 0 % inside a flash loan.

The hidden loss is bounded by the measured gain that offsets it. That gain is measured at the Protector's oracle prices, so it can come from rewards entering the accounted set, and also from any swap or deposit that is favourable at the oracle price but not at the market price, for example a purchase of a token whose feed lags above the market within its deviation threshold or heartbeat. A loss of the same size inside the same loan is then not counted, and the NAV stays overstated until the feed updates. Between nested actions this is bounded per nested action by `ACTION_BALANCE_DELTA_LIMIT` and by the available oracle deviation, not by `ACCUMULATED_DECREASE_LIMIT`. The same netting happens inside one action, where no per-step limit applies: a multi-step LiFi route, the code of a route token in a Universal Router swap, a contract passed in `approved_tokens`, or a reward claim, which is checked only by the sign of the summed change. An increase that a third party credits to the Protector inside the action hides a loss of the same size.

This is accepted. Adding nested points to the counter needs the loss in absolute units, because inside the loan the total balance includes the borrowed funds and would dilute the points, and it costs runtime bytecode that `ProtectorV3` does not have.

### Position health is managed by the pilot, and liquidation losses are outside the balance guard

Location: `_isHealthyAfter` in `src/protocolReaders/aaveLibrary.sol`, `compoundCometLibrary.sol`, `fluidVaultT1Library.sol` and `morphoMarketLibrary.sol`.

Aave V3, Compound III, Fluid T1 and Morpho Blue reject borrowing and collateral withdrawals with `E_41` when the projected liquidation health factor is below 1.05. Aave also rejects an eMode category change (`setUserEMode`) with `E_41` when the health factor projected in the new category is below 1.05. The calculation uses the protocol's own liquidation oracle and threshold, including Aave eMode. Repayment and collateral deposits remain possible below 1.05. A debt-free position may withdraw all collateral, provided the reads of the check succeed: the Aave check reads the account data, and with it the price of every collateral reserve of the account, before it looks at the debt.

Fluid T1 projects the resolver's collateral and net debt in token units. It rounds the borrow fee up and allows for one tick by checking `ceil(projected debt × 1.0015) + 2` in the smallest debt token units. This can reject an operation near the limit. The estimate does not reproduce the vault's storage rounding. When almost all debt is repaid and collateral withdrawn together, rounding of the original debt can be material relative to the small balance left. A combined repayment and withdrawal may stay below 1.05 if the projected debt-to-collateral ratio does not increase. The vault applies its own collateral factor and rounding rules.

This bounds direct borrowing and collateral withdrawal through the lending libraries and closes the single-transaction leveraged self-liquidation built from direct lending calls. The check does not run when an aToken or a Comet token is swapped, which also lowers the health factor, so the operators do not sell a position token while the position has debt in the same protocol. The buffer is not a guarantee against liquidation after a real price movement or later interest accrual larger than the remaining margin. Liquidations occur outside the Protector's own transactions, so neither `ACTION_BALANCE_DELTA_LIMIT` nor `ACCUMULATED_DECREASE_LIMIT` measures the resulting loss.

Direct borrowing beyond the buffer through an explicit lending call requires a three-party recovery path: the maintenance admin writes the table entry in `maintenanceReader`, and both operator roles commit its hash and execute the call in one emergency batch. Emergency mode alone does not bypass a regular reader's HF check. The batch activates the committed maintenance slot, performs the operation and disables that slot; NAV reads revert while it is active.

This residual risk is accepted under the following requirements:

1. Monitor every borrowing position's health factor using its protocol's liquidation oracle and threshold. Alert on every liquidation and whenever HF falls below 1.05, including after market movement or interest accrual.
2. Restore the position promptly by repaying or adding collateral. Either operator role can do this through an ordinary batch without an emergency signature while the NAV can be read. When it cannot, for example because the oracle of a Fluid T1 vault does not answer, which includes the grace period of the Fluid oracles after an L2 sequencer outage, every ordinary batch reverts on the balance snapshot. A repayment or added collateral is then sent as an emergency batch signed by the other role; while the Fluid oracle is silent, a withdrawal also needs `maintenanceReader`. The other role's signature is also needed when a token of a Fluid T1 position is an aux token and rounding makes the ordinary batch fail with `E_56`. Further direct borrowing or collateral withdrawal with a projected HF below 1.05 is refused, except for a simultaneous Fluid T1 repayment and withdrawal that does not increase the projected debt-to-collateral ratio.
3. Treat a swap or a Permit2 approval of an aToken or a Comet token while the Protector has debt in the same protocol as a monitoring signal, and check the health factor after it.
4. Treat liquidation as an incident: check the preceding position changes and the price movement that caused it.
5. Before deploying each looping strategy, verify that its target LTV is at most `liquidationThreshold / 1.05`, with margin for rounding, execution and interest. At a 95% threshold this permits about 90.48% LTV and 10.5x theoretical loop leverage.

Losses from market-driven liquidations before monitoring reacts remain accepted.

### A gift into a slot's position can block normal slot removal

Location: `src/ProtectorV3.sol`, `_requireAllowedBalanceChange`, the `ALLOWED_WITHOUT_BALANCE_DECREASE_AND_NEGATIVE_BALANCE_CHANGE` branch (error `E_55`); `src/protocolReaders/gmxLibrary.sol`, valuation of GM tokens of an active slot.

Removing a protocol slot is allowed only when the NAV does not decrease at all. Anyone can transfer a protocol position token to the Protector: GM tokens of the slot's GMX market, an aux token, lending shares, Curve LP, Stake DAO vault shares, Pendle PT, a Uniswap V2 LP token. NFT positions are bound to a token id in `reader_data`, so a gifted NFT is not counted. Liquidity added by a third party to the bound NFT itself is counted: the Uniswap V3 and PancakeSwap V3 position managers let anyone increase the liquidity of any position. While the slot is active, the reader counts the gift as part of the NAV. When the pilot removes the slot, the gift drops out of the NAV, the guard sees a decrease and rejects the action with `E_55`. Exiting "everything" in the same batch is often impossible: exits from LP, shares, PT and GM are given as exact amounts, and the GMX exit is two-step (request, then keeper execution), so a new gift can arrive between the steps. The cost of the gift is negligible: about 2·10⁻¹² $ of GM, 1–10 wei of lending shares, about 0.00001 $ of Curve LP, 0.001 ARB for aux.

This is accepted. A gift does not move value out of the Protector: it is counted in the NAV like any other balance, and the strategy keeps working with the slot active as long as the prices its reader needs can be read. Apart from the cases described below, the only consequence is that the slot can not be removed by a normal batch.

Two cases have a wider effect. First, while a Uniswap V2, V3, V4, Pancake or Curve position is not empty, its reader reads the price of every non-synthetic basket token, each with its own freshness check, including tokens the Protector does not hold; for Uniswap V4 an empty bound NFT is enough. A gift of LP into an active empty Curve or Uniswap V2 slot is enough to switch this on. Second, while a GMX slot is active, the reader values GM through the prices of all tokens of the market (index, long and short), including tokens the Protector does not hold. If any of these feeds is stale, the valuation reverts, and with it the NAV, user exits, fee charging and every non-emergency action; a market token with no price at all values GM at zero instead, see "GMX positions are valued at zero while the GM price is not available". This is the same class of failure as described in "A broken valuation dependency halts NAV reads by design". The recovery is an emergency action of the two strategy roles that removes the slot. Moving the position itself is different for GMX: a GM withdrawal through `ProdReader2` needs fresh prices of all market tokens in an emergency batch too, so with a stale feed it goes through `maintenanceReader`.

For the same reason a dust threshold on slot removal is not introduced: the existing dust floor (`_deltaFloor`) is small: one unit of the main token, plus two units and the value of one base unit for every priced non-main basket token and for every active aux index, so an outsider would simply gift slightly more; a threshold large enough to make each gift costly would let a slot be removed together with a noticeable part of the NAV. The emergency path covers the case without widening the normal one.

A relative amount of 100% of the wrapped native token includes the Protector's native balance, so one wei of native coin sent by a third party makes an action that spends exactly that amount of the wrapper fail. The pilot uses an explicit amount or wraps first.

Accepting this carries the same operational condition as the halted-NAV case: the emergency recovery path, including removal of a GMX slot with a non-zero GM balance, must be exercised and documented; the owner confirmed on 2026-11-27 that it has been exercised and verified.

### A gift of Uniswap V2 LP into a slot bound to an empty pair halts NAV reads

Location: `src/protocolReaders/uniswapV2Pool.sol`, `addTokenBalances` (`UNI2: fair reserves`) and `_fairReserves`.

The Uniswap V2 reader values the Protector's LP through fair reserves: the pool's value at oracle prices, split in half and expressed in base units of each token. It reads the LP as `balanceOf(protector)`, so LP sent by anyone counts while the slot is active. When the pool is practically empty and its tokens have different decimals, half of its value is worth less than one base unit of a token, for USDC/WETH a pool with `k` below about 3.3e8, worth about 0.000002 USD. The fair reserve then rounds to zero and the reader reverts instead of reporting zero. A third party can reach this state by minting dust LP of such a pair and sending one unit to a Protector whose slot is still bound to it. Every NAV read then reverts, as described in "A broken valuation dependency halts NAV reads by design". A pair that holds real liquidity of other providers cannot be brought into this state.

This is accepted because the pilot never leaves a Uniswap V2 slot bound to a pair without a position of its own, and the pilot is trusted, see "Trust assumptions". No value leaves the Protector. The halt is lifted by an emergency batch that removes the slot, or by anyone adding a few cents of liquidity to the pair.

Operational conditions:

1. A Uniswap V2 slot is bound in the same batch as the first deposit into its pair.
2. A full exit from a Uniswap V2 pair removes the slot in the same batch, so that a gift cannot arrive between the exit and the removal.

### A Fluid T1 position opened with debt cannot be bound in a regular batch

Location: `src/protocolReaders/fluidVaultT1Library.sol`, `getActionTypeByCalldata` (`nftId == 0`) and `addTokenBalances`; `src/ProtectorV3.sol`, `_requireAllowedBalanceChange` (`E_55`).

A Fluid T1 slot stores the vault and the position NFT. An unbound slot (`nft_id = 0`) reports nothing and allows only opening a new position; the minted NFT is bound by writing the slot again. The reader allows `operate(0, collateral, debt, protector)` with a positive debt when the health factor stays at or above 1.05. Such a position cannot be bound in a regular batch: binding is an action that must not change `negative_balance_hash`, and the newly reported debt changes it, so the bind reverts with `E_55` for any non-zero debt. Until it is bound, the reader rejects every `operate` on that NFT with `E_41`, so the position can be neither repaid nor topped up through regular batches. While unbound it is not part of NAV; the value moved into it is covered by the donation that the opening action needs to pass the balance guard.

The intended order does not reach this state: open without debt, bind the NFT, then top up and borrow on the bound NFT. A third party cannot borrow against the Protector's NFT or withdraw its collateral. It can repay its debt, add collateral, or send the Protector an NFT with a debt.

This is accepted under "Trust assumptions": the pilot and the platform interface open Fluid T1 positions only in the intended order. If a position is opened with debt by mistake, one emergency batch signed by the other role binds the NFT, because the balance checks are skipped and the reader checks still pass; afterwards the position is managed by regular batches again.

Operational conditions:

1. The platform interface opens a Fluid T1 position without debt and borrows only after the NFT is bound.
2. An unbound Fluid T1 NFT on the Protector is a monitoring signal. An NFT received from a third party is not bound. An NFT opened by the Protector is bound at once, through an emergency batch if it has a debt, and its health factor is watched until then, because the condition of "Position health is managed by the pilot…" cannot be met by regular batches for it.

### Some positions can be entered but not left by a regular exit

Location: `src/protocolReaders/pendleLibrary.sol` (market and PT purchase checks); `src/protocolReaders/libraries/CurveLpValuation.sol` (`isPoolValuable`, `_coinsAndRates`); `src/protocolReaders/convexDepositLibrary.sol`, `src/protocolReaders/stakeDAOVaultLibrary.sol` (deposit into wrappers); `src/protocolReaders/gmxLibrary.sol` (`_isPricedToken` on deposit, withdrawal payout).

A reader admits a position when it can value it, not when its regular exit pays tokens the Protector accounts for. These are different checks, and in some cases the position is valued in one token while the regular exit pays another one that is not accounted. Known cases:

- Pendle. A PT purchase is allowed when the SY asset or the yield token is accounted, and market registration itself does not require it, but PT is sold before expiry and redeemed after it only into `SY.getTokensOut()`. Examples: PT sUSDai on Arbitrum is valued in USDai and pays out only sUSDai, which has no Chainlink feed; PT apyUSD on Ethereum is valued in apxUSD and pays out only apyUSD. The sale is rejected by the reader with `E_41`. A basket with USDe but without sUSDe makes the sUSDe markets behave the same way.
- Curve. Only the balanced `remove_liquidity` is allowed, and it pays every coin of the pool. Admission is limited to the compiled allowlist (`CurveLpValuation.allowedPoolsAndLpTokens`) and requires every coin to be accounted, so at admission a regular exit pays accounted coins. The allowlists hold no metapools and no lending pools (checked against the meta registry on 2026-12-14). A regular exit can still stop working later: the aux slot of a coin is deactivated, a coin can no longer be transferred, or the oracle prices and the pool diverge so much that its LP is valued below the payout by more than `ACTION_BALANCE_DELTA_LIMIT`, in which case `remove_liquidity` is rejected with `E_56` exactly as an entry would be.
- Uniswap V2. `removeLiquidity` is rejected with `E_41` while the aux index of a pair token is inactive. One emergency batch activates the index and withdraws.
- Convex and Stake DAO. A withdrawal pays the Curve LP token, which is counted only by an open Curve slot of the same pool. The empty Curve slot can be closed while all LP sits in the wrapper; the withdrawal is then rejected with `E_56` until the slot is opened again.
- GMX. A GM withdrawal pays the long and the short token of the market, but a deposit only requires them to have a price, and a synthetic basket entry or aux token has a price while its balance is not read. The withdrawal request passes the balance check, the keeper pays out in its own transaction, and the payout in the synthetic token drops out of the NAV without a revert.

This is accepted. In every case the funds stay in the Protector's own balance or position. An emergency batch of the two strategy roles skips the balance checks but not the reader checks, so it recovers only the cases in which the reader allows the exit call itself: a Curve `remove_liquidity`, a Convex or Stake DAO withdrawal, a payout that has already arrived on the Protector. Where the reader rejects the exit call, as for a Pendle sale or redemption into a token that is not accounted (`E_41`) or a GM withdrawal while the feed of a market token is stale, the exit needs the three-party path: the maintenance admin writes the entry in `maintenanceReader`, and the two strategy roles commit and execute it in an emergency batch, see "Production maintenance reader is an emergency escape hatch". Rejecting such positions at entry would need a per-protocol exit check, and it would still not cover the cases where the exit stops working after entry because of the external protocol (empty cash reserves, withdrawal limits such as the Midas daily limit, pauses, retired tokens), which are a matter of trust in that protocol in any case.

Two operational conditions come with it. The pilot does not open positions without a regular exit on purpose, and the off-chain monitor simulates the regular exit of every open position and alerts when it fails. For GMX there is no revert to notice: the monitor alerts when a token outside the accounted set with a noticeable value appears in the Protector's balance, in particular after a GMX request is executed. The token is returned to the NAV by depositing it back into the market in a regular batch, or through an emergency action. Until then the NAV is understated by its value, and a holder's own full exit can execute at the understated NAV, because the remaining value is in the main token; the pilot and the platform therefore return the token to the NAV as soon as it appears.

### Curve cryptoswap valuation requires monitoring against pool balances

Location: `src/protocolReaders/libraries/CurveLpValuation.sol`, `_addCryptoswapBalances`; `src/ProtectorV3.sol`, `_requireAllowedBalanceChange`.

The reader values a cryptoswap LP at the lower of its invariant value at oracle prices and its proportional share of the pool balances at the same prices. The value never exceeds what a regular exit pays at that moment. If the market moves sharply before the pool is arbitraged, the value can stay slightly above the value after arbitrage. For the pools of the allowlist this difference is small; it grows with the pool's `A` and `gamma`. This is accepted together with the allowlist and the conditions below.

For each cryptoswap pool considered for admission or currently held by a Protector, regularly compare the following at the same block:

- The reader's valuation of the LP position.
- The value of its proportional share of pool balances using the same oracle prices, token decimals and aux rates as the Protector.
- The pool's `A` and `gamma`. Review the pool if either of them changes or starts ramping.

Alert if the reader's valuation exceeds the proportional value of the balances. Distinguish rounding differences of a few base units from economically material differences.

Read the current allowlist through `CurveLibrary.getAllowedPools(chainId)`. Before admitting a new pool, simulate a regular entry batch at the intended size. The result depends on deposit composition, fees and pool imbalance. Check the pool's `A` and `gamma`: a pool with a high `A` and `gamma` can be overvalued. Repeat the checks after changes to the allowlist. The current allowlist includes six cryptoswap pools: on Ethereum `0xf5f5B97624542D72A9E06f04804Bf81baA15e2B4` (crvUSDTWBTCWETH), `0xD51a44d3FaE010294C616388b506AcdA1bfAAE46` (crv3crypto), `0x7F86Bf177Dd4F3494b841a37e810A34dD56c829B` (crvUSDCWBTCWETH), `0x2889302a794dA87fBF1D6Db415C1492194663D13` (crvCRVUSDTBTCWSTETH) and TricryptoGHO `0x8a4f252812dFF2A8636E4F7EB249d8FC2E3bd77f`, and on Arbitrum Tricrypto-crvUSD `0x82670f35306253222F8a165869B28c64739ac62e`. Entries into any of them still face `ACTION_BALANCE_DELTA_LIMIT` and can revert with `E_56` if fees and pool imbalance exceed the applicable limit. Changes to the compiled allowlist require a library update. Simulate the regular exit of a held position as well: the same limit applies to `remove_liquidity` when the pool is far from the market.

### Positions are valued at oracle prices, not at what the pool or the market pays

Location: `src/protocolReaders/uniswapV2Pool.sol`, `uniswapV3PoolLibrary.sol`, `uniswapV4PoolLibrary.sol`, `pancakeLibrary.sol`, `libraries/CurveLpValuation.sol`, `morphoMarketLibrary.sol`.

A DEX position is reported as the token amounts it would hold at the oracle price, and a Curve LP at its invariant value, for a cryptoswap pool capped by its share of the pool balances. When the pool price differs from the oracle price, in a pool nobody arbitrages, the reported value is below what a regular exit pays. An entry of a new holder at that moment dilutes the existing holders, an exit underpays the exiting holder, and whoever arbitrages the pool takes the difference without a transaction of the Protector. The readers accept any pool that passes their checks; for Uniswap V4 anyone can create a pool without hooks with any static fee. Valuing such a position higher was rejected, because it would risk overstating the NAV.

### A heavily imbalanced Curve stableswap pool can halt the NAV

Location: `src/protocolReaders/libraries/CurveLpValuation.sol`, the `get_virtual_price` read in `addLpBalances` and the pool allow-list `allowedPools`; Curve stableswap pools, `get_D`.

Curve computes the stableswap invariant D iteratively and stops when two consecutive values differ by at most 1 (`get_D`, for example `CurveStableSwapNG.vy:1079-1125`). With an extreme imbalance the iteration can oscillate between two integers, and after 255 steps it reverts. An exchange computes D on the state before the swap, so the exchange itself succeeds and leaves the pool in this state. After that `get_virtual_price`, exchanges and deposits of the pool revert; only the balanced `remove_liquidity` still works. This was reproduced for every tested stableswap-ng configuration (A from 1 to 1e9, coins with 18/18 and 18/6 decimals).

The reader reads `get_virtual_price` without `try`, so while the Protector holds LP of such a pool, the NAV reverts, and with it deposits, user exits, fee charging and every non-emergency action.

Deliberately causing this gives the attacker no profit: no value leaves the Protector. The cost is set by the liquidity the attacker does not own: an attacker who first provides most of the pool's liquidity recovers its share through `remove_liquidity` and loses only what the other LPs receive, so the lost funds stay in the pool and accrue to its LPs, the Protector included. On a fork, a pool with 1 million dollars of third-party liquidity cost about 10 million dollars to put into this state. Admission is limited to the pools in `CurveLpValuation.allowedPools`; the cost falls as liquidity leaves a pool, so a small pool can be halted cheaply. Whether an ordinary depeg can reach the same state was not tested.

This is accepted, in line with "A broken valuation dependency halts NAV reads by design". The position remains withdrawable through the balanced `remove_liquidity`, and the two strategy roles recover it through an emergency action, which skips the balance snapshots.

Accepting this carries an operational condition: the off-chain monitor alerts when `get_virtual_price` of a pool whose LP the Protector holds starts to revert.

### Curve pool data is read from the Curve meta registry, which is trusted

Location: `src/protocolReaders/libraries/CurveLpValuation.sol` (`_coins`, `_poolBalances`, `_coinsAndRates`).

During NAV reads the Curve, Convex and Stake DAO readers take pool coins and balances from the Curve meta registry. Direct Curve slots use the fixed allowlist for the LP token, and Convex and Stake DAO use it for the pool address. The meta registry forwards each query to registry handlers, and its admin can add or replace a handler in one transaction without a delay. The admin is a single externally owned account on Arbitrum. Ethereum uses either of two externally owned accounts behind a proxy admin. The allowlist is empty on all other networks, so the reader rejects new Curve positions there. A replaced handler can change the coins and balances reported for an open position. The NAV can rise, fall or revert.

This is accepted as trust in Curve, the same way the strategy trusts the contracts and the governance of every protocol it uses: a compromised or malicious operator of such a protocol can take the funds deposited into it regardless of how the Protector values them. The meta registries emit no events, so the off-chain monitor checks the LP token price every five minutes. If it moves by more than the strategy's per-action limit and token prices do not explain the move, the monitor alerts, and the Protector is paused until the valuation is checked. The same trust covers the rate sources that `stored_rates` of an allowlisted pool reads and the admin keys of the Curve pool factories.

### Protocol approvals are scoped and cleared in the same transaction

Location: `src/ProtectorV3.sol`, `_performAction`; `src/protocolReaders/permit2Library.sol`.

ERC20 approvals are granted to the receiver returned by the configured reader and reset to zero right after the external call of the same action. The pilot or platform supplies the action data and chooses the approved tokens, but the effective callee and approval receiver come from the reader decision, not directly from the operator.

Permit2's internal allowances are not scoped: `Permit2.approve` is allowed with any token, spender, amount and expiration, and the allowance persists across transactions and across a replacement of the pilot or the platform. For a standard token it can be spent only while the Protector's ERC20 allowance to Permit2 is set, that is inside an action whose receiver is Permit2. In a regular batch the loss is bounded by that action's balance check, in an emergency batch it is not. For a token with a built-in allowance to Permit2 the Permit2 allowance can be spent at any time, outside the Protector's transactions and past the balance guard, see "Only standard ERC-20 tokens are supported".

Because every action resets the approvals it set, a nested flash-loan action that approves the loan token to the lender resets the allowance that the outer flash-loan action granted for the repayment. The nested action is therefore sent without `approved_tokens` for that token, and the outer action approves the loan, the premium and what the nested actions spend.

On a network without PancakeSwap, its Permit2 slot resolves to the zero address. An approve action through that slot calls an address without code: it does nothing, and attached native value is lost.

This is accepted because normal approvals are constrained by audited reader logic and the remaining freedom is used by trusted operators, see "Trust assumptions".

### Some state changes intentionally do not emit events

Location: `src/ProtectorV3.sol`: whitelist changes, reader data changes, CCTP receive data, action batches including emergency batches and nonce consumption, flash-loan callback batches, `liftActionLock`, `setReplacementHash`, and the HWM registry written by `initForCCTPTransfer`; `src/protocolReaders/maintenanceReader.sol`, `changeDataBySelector` and `changeDataByCalldata`.

Not every internal configuration or bookkeeping mutation emits a dedicated event. Emergency batches, maintenance operations and replacement candidates are therefore detected from transaction traces, not from events.

This is accepted to reduce contract bytecode size. The most important user-facing and accounting events are still emitted. The production maintenance reader is only used for emergency operations, which the team coordinates through the emergency process.

### Production maintenance reader is an emergency escape hatch

Location: `src/protocolReaders/maintenanceReader.sol`, `src/ProtectorV3.sol`, `performMultipleActions`.

The production maintenance reader is intentionally able to map a contract index and selector, or exact calldata, to an arbitrary callee, approval receiver, and action type. Its purpose is to recover from unexpected production protocol changes, such as a supported protocol changing selectors, requiring a call to a new helper contract, or needing a one-off call to a new or old protocol address after the normal reader no longer recognizes the required action. A maintenance mapping can therefore authorize a broad or unusual action that would not be allowed by a normal protocol reader.

This is accepted as an operational three-party emergency mechanism. The maintainer first adds the required maintenance mapping. The pilot or platform then executes the action through `performMultipleActions` with an emergency signature from the other strategy role, causing Protector balance checks to be skipped for that emergency transaction. In this flow, the effective approval set is maintainer + pilot + platform. The Protector enforces emergency-only execution through the balance canary described below.

An entry of type `ALLOWED_WITH_CALLBACK_AND_BALANCE_DELTA_LIMIT` is different: its callee may call back into the Protector and run nested actions through every active and permitted slot, and those nested actions come from the callee, not from the signed batch. Such an entry is written only for the Aave V3 Pool and Morpho Blue, whose callbacks return exactly the data the Protector passed. The maintenance admin checks the callee and the selector of every entry, and the pilot and the platform check the entry before they commit its hash.

The maintainer cannot change what a signed batch executes. The batch first writes `keccak256(abi.encode(ActionType, callee, receiver))` of the checked entry into `reader_data` under the call's contract index with a `contract_index = 255` action. The reader returns an entry only if its hash matches that value. If the maintainer rewrites the entry after signing, the hash no longer matches and the whole batch reverts with `E_41`. The maintainer can still block an operation this way, as they already could by deleting the entry, but cannot redirect approvals or `native_value` to another address. This relies on three things:

- The `getTokenBalances` canary. It reverts balance snapshots taken while a maintenance flag is active, including snapshots inside regular flash-loan callbacks. Only an emergency batch signed by the other role can write the hash: in a regular batch the balance check right after the `contract_index = 255` action hits the canary, and inside a flash-loan callback that action is rejected with `E_69`.
- Direct registration of `maintenanceReader` in the Protector. The reader reads `reader_data` at its own address and keeps its tables in its own storage, so it must be registered in the Protector directly.
- A permission bit. `contract_permissions` of the maintenance reader must allow the contract index the entry is stored under. Without the bit the index can be activated, but every action through it reverts with `E_40`, and the bitmap is fixed at deployment.

### Production maintenance roles must be three distinct addresses

Location: `src/protocolReaders/maintenanceReader.sol`, constructor and `maintainerIsNotPilotOrPlatform`.

The production maintenance reader rejects action classification if the immutable maintainer address is also the current pilot or platform. This can make a bad role configuration unusable, but it is intentional: maintenance actions are meant to require three parties, not a two-address setup where one party can satisfy two roles.

This is accepted because role separation is part of the safety model for production maintenance. Deployments and later pilot/platform rotations must preserve the invariant that maintainer, pilot, and platform are distinct addresses.

### Exact calldata maintenance entries require a selector gate

Location: `src/protocolReaders/maintenanceReader.sol`, `changeDataByCalldata`, and `src/ProtectorV3.sol`, `_performAction`.

Protector first asks the reader for an action decision by selector. It only asks for full calldata verification when the selector entry returns `CALLDATA_VERIFICATION_NEEDED`. Therefore, adding an exact calldata entry to `data_by_calldata` is intentionally a documented two-step admin operation: first configure the selector as `CALLDATA_VERIFICATION_NEEDED`, then configure the exact calldata entry with the final action type, callee, and approval receiver. The exact calldata is compared after relative amounts are substituted; in an emergency batch they resolve to zero, so the entry is written with explicit amounts.

This is accepted because production maintenance operations are performed by admins following operational documentation. The contract does not automatically create or overwrite the selector gate when an exact calldata entry is added.

### Production maintenance mappings are shared per reader instance

Location: `src/protocolReaders/maintenanceReader.sol`, `data_by_selector` and `data_by_calldata`.

Production maintenance mappings are keyed by contract index and selector or calldata, not by Protector address. An entry written for one Protector can therefore be used by the pilot and the platform of any other Protector that includes the same reader instance, without a new action of the maintenance admin and, on the selector route, with any arguments: that Protector's own signed emergency batch commits the entry's hash in its `reader_data`. The commitment only prevents an entry from changing after it was signed. Rewriting a shared entry for one Protector invalidates the commitment of any other Protector that uses it, which then reverts with `E_41`.

This is accepted because maintenance readers are operational emergency tools. When different Protector instances need different emergency permissions, admins deploy and connect separate maintenance reader instances.

### Production maintenance reader does not account external protocol balances

Location: `src/protocolReaders/maintenanceReader.sol`, `getTokenBalances`.

The production maintenance reader always reverts from `getTokenBalances`. The Protector skips it when all its slots are inactive. While any slot is active, NAV reads and operations that depend on them revert, even after the action lock expires; only `requestUserLiquidityDecrease` during the action lock does not read NAV and queues the request.

This is accepted because production maintenance actions are intended to be executed through emergency flows for recovery, escape, or one-off remediation. They are not intended to create normal long-lived positions that rely on the maintenance reader for ongoing accounting.
