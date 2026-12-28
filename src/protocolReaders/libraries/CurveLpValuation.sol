// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtectorV3, TokenConfig, AUX_BALANCE_OFFSET} from "../../ProtectorV3.sol";
import {IERC20Extended} from "../../interfaces/IERC20Extended.sol";
import {ICurveMetaRegistry} from "../../interfaces/curve/ICurveMetaRegistry.sol";
import {ICurvePool} from "../../interfaces/curve/ICurvePool.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {OraclePriceMath} from "./OraclePriceMath.sol";
import {BalanceReport, findPriceSlot} from "./BalanceAccumulator.sol";

/// @notice Values a Curve LP position by the pool invariant, shared by the Curve, Convex and Stake DAO readers.
/// @dev Cryptoswap value is capped at the LP's share of pool balances at oracle prices. Both pool types
///      split the value between coins in proportion to the pool's current composition. Native coins are
///      accounted as the Protector's wrapped native token (NATIVE_INDEX).
library CurveLpValuation {
    /// @notice Curve's placeholder for native ETH.
    address internal constant NATIVE_TOKEN_ADDRESS = 0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE;

    /// @notice Curve fixed-point unit: virtual price and coin prices are scaled by 1e18.
    uint256 internal constant PRECISION = 1e18;

    /// @notice LP position being valued.
    struct Position {
        /// @notice LP amount held, directly or through a Convex or Stake DAO wrapper.
        uint256 lp_amount;
        /// @notice Total supply of the LP token.
        uint256 lp_total_supply;
        /// @notice Pool virtual price: invariant value per LP token, scale = 1e18.
        uint256 virtual_price;
    }

    /// @notice Coins of the pool as read from the meta registry.
    struct PoolCoins {
        /// @notice Pool coins, or underlying coins for a pool without stored rates if the registry returns any; zero for
        ///         unused positions.
        address[8] coins;
        /// @notice Pool balance of each coin, in coin units.
        uint256[8] balances;
        /// @notice stored_rates of the pool, aligned with coins.
        uint256[8] rates;
        /// @notice Whether the pool exposes stored_rates.
        bool has_stored_rates;
    }

    /// @notice Working data of one valuation.
    struct CoinAccounting {
        /// @notice Cryptoswap only: USD price of one whole coin, scale = 1e18.
        uint256[3] coin_prices;
        /// @notice Accounted token of each coin.
        IERC20Extended[8] coin_tokens;
        /// @notice Coin balances used as composition weights, in coin units.
        uint256[8] spot_amounts;
        /// @notice USD value of each spot amount, scale = 1e18.
        uint256[8] spot_values;
        /// @notice Number of coins found.
        uint256 coin_count;
        /// @notice Total USD value assigned to the position, scale = 1e18.
        uint256 target_value;
    }

    /// @notice Reports an LP position as amounts of the pool coins at oracle prices.
    /// @dev `lp_amount` is in LP token units: plain LP, a Convex stake (1:1) or a Stake DAO vault share converted to
    ///      its LP amount.
    ///      Reverts on zero LP supply or virtual price.
    /// @param report Report the coin amounts are added to.
    /// @param protector Protector whose prices are used.
    /// @param curve_meta_registry Curve meta registry.
    /// @param pool Curve pool.
    /// @param lp_token LP token of the pool.
    /// @param lp_amount LP amount held.
    function addLpBalances(
        BalanceReport memory report,
        ProtectorV3 protector,
        ICurveMetaRegistry curve_meta_registry,
        address pool,
        address lp_token,
        uint256 lp_amount
    ) internal view {
        if (lp_amount == 0) return;

        uint256 lp_total_supply = IERC20Extended(lp_token).totalSupply();
        require(lp_total_supply != 0, "CRV: lp supply");

        uint256 virtual_price = ICurvePool(pool).get_virtual_price();
        require(virtual_price != 0, "CRV: virtual price");

        Position memory position = Position(lp_amount, lp_total_supply, virtual_price);

        if (_isCryptoswap(pool)) {
            PoolCoins memory crypto_data;
            crypto_data.coins = _coins(curve_meta_registry, pool);
            crypto_data.balances = _poolBalances(curve_meta_registry, pool);
            _addCryptoswapBalances(report, protector, crypto_data, position);
            return;
        }
        _addStableswapBalances(report, protector, _coinsAndRates(curve_meta_registry, pool), position);
    }

    /// @notice True if the pool is in this chain's allowlist and passes the admission checks: LP supply and a virtual
    ///         price, every coin accounted and priced, and 2 or 3 coins for a cryptoswap pool. Pool balances
    ///         and stored rates are not checked here; valuation reverts if one is zero.
    /// @param protector Protector whose basket and aux registry are checked.
    /// @param curve_meta_registry Curve meta registry.
    /// @param pool Curve pool.
    /// @return True if the pool can be valued.
    function isPoolValuable(ProtectorV3 protector, ICurveMetaRegistry curve_meta_registry, address pool)
        internal
        view
        returns (bool)
    {
        if (pool == address(0) || address(curve_meta_registry) == address(0)) return false;
        address lp_token = lpTokenForPool(block.chainid, pool);
        if (lp_token == address(0)) return false;

        bool is_cryptoswap = _isCryptoswap(pool);
        if (_tryVirtualPrice(pool) == 0) return false;

        uint256 lp_total_supply;
        try IERC20Extended(lp_token).totalSupply() returns (uint256 _lp_total_supply) {
            lp_total_supply = _lp_total_supply;
        } catch {}
        if (lp_total_supply == 0) return false;

        address[8] memory pool_coins;
        if (is_cryptoswap) {
            pool_coins = _coins(curve_meta_registry, pool);
        } else {
            pool_coins = _coinsAndRates(curve_meta_registry, pool).coins;
        }
        if (!_hasAnyCurveToken(pool_coins)) return false;

        (IERC20Extended[] memory tokens,,) = protector.getTokensInfo(false, false, true);
        uint256 coin_count;
        for (uint8 i; i < 8; i++) {
            address coin = pool_coins[i];
            if (coin == address(0)) continue;
            if (coin == NATIVE_TOKEN_ADDRESS) {
                coin = address(protector.getToken(protector.NATIVE_INDEX()).token);
            }

            (bool found, uint16 slot) = findPriceSlot(protector, tokens, IERC20Extended(coin));
            if (!found) return false;
            if (slot < AUX_BALANCE_OFFSET && address(protector.getToken(uint8(slot)).price_feed) == address(0)) {
                return false;
            }
            coin_count++;
        }
        // Curve only deploys two and three coin cryptoswap pools; the valuation covers exactly those
        return !is_cryptoswap || (coin_count >= 2 && coin_count <= 3);
    }

    /// @notice Pool of an allowlisted LP token; zero if not listed.
    /// @param chainId Chain of the allowlist.
    /// @param lp_token LP token to look up.
    /// @return Pool address, or zero.
    function poolForLpToken(uint256 chainId, address lp_token) internal pure returns (address) {
        (address[] memory pools, address[] memory lp_tokens) = allowedPoolsAndLpTokens(chainId);
        for (uint256 i; i < lp_tokens.length; i++) {
            if (lp_tokens[i] == lp_token) return pools[i];
        }
        return address(0);
    }

    /// @notice LP token of an allowlisted pool; zero if not listed.
    /// @param chainId Chain of the allowlist.
    /// @param pool Pool to look up.
    /// @return LP token address, or zero.
    function lpTokenForPool(uint256 chainId, address pool) internal pure returns (address) {
        (address[] memory pools, address[] memory lp_tokens) = allowedPoolsAndLpTokens(chainId);
        for (uint256 i; i < pools.length; i++) {
            if (pools[i] == pool) return lp_tokens[i];
        }
        return address(0);
    }

    /// @notice Allowlisted pools of a chain.
    /// @param chainId Chain of the allowlist.
    /// @return pools Allowed pool addresses.
    function allowedPools(uint256 chainId) internal pure returns (address[] memory pools) {
        (pools,) = allowedPoolsAndLpTokens(chainId);
    }

    /// @notice Compiled allowlist of Curve pools and their LP tokens for Ethereum (1) and Arbitrum (42161).
    ///         Other chains have empty lists. Changing the list requires a library update and a new reader.
    /// @dev Each pool entry is labelled with its LP token symbol.
    /// @param chainId Chain of the allowlist.
    /// @return pools Allowed pool addresses.
    /// @return lp_tokens LP token of each pool, same index.
    function allowedPoolsAndLpTokens(uint256 chainId)
        internal
        pure
        returns (address[] memory pools, address[] memory lp_tokens)
    {
        if (chainId == 1) {
            pools = new address[](28);
            pools[0] = 0xbEbc44782C7dB0a1A60Cb6fe97d0b483032FF1C7; // 3Crv
            pools[1] = 0x21E27a5E5513D6e65C4f830167390997aA84843a; // stETH-ng-f
            pools[2] = 0xC2921134073151490193AC7369313c8e0b08e1E7; // USDtb-USDC
            pools[3] = 0xc061caa073f3d95F80f8e5428d32D2d76F5e1622; // USDGUSDC
            pools[4] = 0xf5f5B97624542D72A9E06f04804Bf81baA15e2B4; // crvUSDTWBTCWETH
            pools[5] = 0x4DEcE678ceceb27446b35C672dC7d61F30bAD69E; // crvUSDUSDC-f
            pools[6] = 0x383E6b4437b59fff47B619CBA855CA29342A8559; // PYUSDUSDC
            pools[7] = 0xB7ECB2AA52AA64a717180E030241bC75Cd946726; // 2BTC-f
            pools[8] = 0xD51a44d3FaE010294C616388b506AcdA1bfAAE46; // crv3crypto
            pools[9] = 0xDB74dfDD3BB46bE8Ce6C33dC9D82777BCFc3dEd5; // weeth-ng
            pools[10] = 0x0Bdb2c3AF83EE1d3196FA64d3162e54624B5f6b0; // USATUSDT
            pools[11] = 0x390f3595bCa2Df7d23783dFd126427CCeb997BF4; // crvUSDUSDT-f
            pools[12] = 0xEFc6516323FbD28e80B85A497B65A86243a54B3E; // BOLDUSDC
            pools[13] = 0x971add32Ea87f10bD192671630be3BE8A11b8623; // cvxcrv-crv-f
            pools[14] = 0xD001aE433f254283FeCE51d4ACcE8c53263aa186; // RLUSD/USDC
            pools[15] = 0x7F86Bf177Dd4F3494b841a37e810A34dD56c829B; // crvUSDCWBTCWETH
            pools[16] = 0x4f493B7dE8aAC7d55F71853688b1F7C8F0243C85; // crv2pool
            pools[17] = 0x2889302a794dA87fBF1D6Db415C1492194663D13; // crvCRVUSDTBTCWSTETH
            pools[18] = 0x2C7C98A3b1582D83c43987202aEFf638312478aE; // USDSstUSDS
            pools[19] = 0xd29f8980852c2c76fC3f6E96a7Aa06E0BedCC1B1; // llamathena
            pools[20] = 0x839d6bDeDFF886404A6d7a788ef241e4e28F4802; // cbBTC-WBTC
            pools[21] = 0x635EF0056A597D13863B73825CcA297236578595; // GHOcrvUSD
            pools[22] = 0x625E92624Bc2D88619ACCc1788365A69767f6200; // PYcrvUSD
            pools[23] = 0x5B03CcCAb7BA3010fA5CAd23746cbf0794938e96; // crvUSDe
            pools[24] = 0x57064F49Ad7123C92560882a45518374ad982e85; // crvU-sUSDe
            pools[25] = 0x8a4f252812dFF2A8636E4F7EB249d8FC2E3bd77f; // BTCGHOETH
            pools[26] = 0xAE6Ee608b297305AbF3EB609B81FEBbb8F6A0bb3; // tBTC/cbBTC
            pools[27] = 0xC48A38499A90E3b883c509ca08eC1b540CDF15EE; // GOLD++

            lp_tokens = new address[](pools.length);
            lp_tokens[0] = 0x6c3F90f043a72FA612cbac8115EE7e52BDe6E490;
            lp_tokens[1] = 0x21E27a5E5513D6e65C4f830167390997aA84843a;
            lp_tokens[2] = 0xC2921134073151490193AC7369313c8e0b08e1E7;
            lp_tokens[3] = 0xc061caa073f3d95F80f8e5428d32D2d76F5e1622;
            lp_tokens[4] = 0xf5f5B97624542D72A9E06f04804Bf81baA15e2B4;
            lp_tokens[5] = 0x4DEcE678ceceb27446b35C672dC7d61F30bAD69E;
            lp_tokens[6] = 0x383E6b4437b59fff47B619CBA855CA29342A8559;
            lp_tokens[7] = 0xB7ECB2AA52AA64a717180E030241bC75Cd946726;
            lp_tokens[8] = 0xc4AD29ba4B3c580e6D59105FFf484999997675Ff;
            lp_tokens[9] = 0xDB74dfDD3BB46bE8Ce6C33dC9D82777BCFc3dEd5;
            lp_tokens[10] = 0x0Bdb2c3AF83EE1d3196FA64d3162e54624B5f6b0;
            lp_tokens[11] = 0x390f3595bCa2Df7d23783dFd126427CCeb997BF4;
            lp_tokens[12] = 0xEFc6516323FbD28e80B85A497B65A86243a54B3E;
            lp_tokens[13] = 0x971add32Ea87f10bD192671630be3BE8A11b8623;
            lp_tokens[14] = 0xD001aE433f254283FeCE51d4ACcE8c53263aa186;
            lp_tokens[15] = 0x7F86Bf177Dd4F3494b841a37e810A34dD56c829B;
            lp_tokens[16] = 0x4f493B7dE8aAC7d55F71853688b1F7C8F0243C85;
            lp_tokens[17] = 0x2889302a794dA87fBF1D6Db415C1492194663D13;
            lp_tokens[18] = 0x2C7C98A3b1582D83c43987202aEFf638312478aE;
            lp_tokens[19] = 0xd29f8980852c2c76fC3f6E96a7Aa06E0BedCC1B1;
            lp_tokens[20] = 0x839d6bDeDFF886404A6d7a788ef241e4e28F4802;
            lp_tokens[21] = 0x635EF0056A597D13863B73825CcA297236578595;
            lp_tokens[22] = 0x625E92624Bc2D88619ACCc1788365A69767f6200;
            lp_tokens[23] = 0x5B03CcCAb7BA3010fA5CAd23746cbf0794938e96;
            lp_tokens[24] = 0x57064F49Ad7123C92560882a45518374ad982e85;
            lp_tokens[25] = 0x8a4f252812dFF2A8636E4F7EB249d8FC2E3bd77f;
            lp_tokens[26] = 0xAE6Ee608b297305AbF3EB609B81FEBbb8F6A0bb3;
            lp_tokens[27] = 0xC48A38499A90E3b883c509ca08eC1b540CDF15EE;
        } else if (chainId == 42161) {
            pools = new address[](7);
            pools[0] = 0x7f90122BF0700F9E7e1F688fe926940E8839F353; // 2CRV
            pools[1] = 0x186cF879186986A20aADFb7eAD50e3C20cb26CeC; // 2BTC-ng
            pools[2] = 0x82670f35306253222F8a165869B28c64739ac62e; // 3c-crvUSD
            pools[3] = 0x49b720F1Aab26260BEAec93A7BeB5BF2925b2A8F; // USDCUSDT0
            pools[4] = 0x73aF1150F265419Ef8a5DB41908B700C32D49135; // crvUSDT
            pools[5] = 0xec090cf6DD891D2d014beA6edAda6e05E025D93d; // crvUSDC
            pools[6] = 0x3aDf984c937FA6846E5a24E0A68521Bdaf767cE1; // crvUSDC.e

            lp_tokens = new address[](pools.length);
            lp_tokens[0] = 0x7f90122BF0700F9E7e1F688fe926940E8839F353;
            lp_tokens[1] = 0x186cF879186986A20aADFb7eAD50e3C20cb26CeC;
            lp_tokens[2] = 0x82670f35306253222F8a165869B28c64739ac62e;
            lp_tokens[3] = 0x49b720F1Aab26260BEAec93A7BeB5BF2925b2A8F;
            lp_tokens[4] = 0x73aF1150F265419Ef8a5DB41908B700C32D49135;
            lp_tokens[5] = 0xec090cf6DD891D2d014beA6edAda6e05E025D93d;
            lp_tokens[6] = 0x3aDf984c937FA6846E5a24E0A68521Bdaf767cE1;
        } else {
            pools = new address[](0);
            lp_tokens = new address[](0);
        }
    }

    /// @notice Values a stableswap LP position: the invariant share (lp_amount * virtual price) is valued as if it were
    ///         redeemed at par (the stored rate) in each coin, the lowest value is kept, and it is split by the spot
    ///         composition.
    /// @dev Taking the cheapest coin is the conservative choice. Reports nothing if a coin is not accounted.
    /// @param report Report the coin amounts are added to.
    /// @param protector Protector whose prices are used.
    /// @param pool_data Pool coins, balances and rates.
    /// @param position LP position.
    function _addStableswapBalances(
        BalanceReport memory report,
        ProtectorV3 protector,
        PoolCoins memory pool_data,
        Position memory position
    ) internal view {
        uint256 d_share = Math.mulDiv(position.lp_amount, position.virtual_price, PRECISION);

        (IERC20Extended[] memory tokens, uint256[] memory prices, TokenConfig[] memory configs) =
            protector.getTokensInfo(true, true, true);

        CoinAccounting memory acc;

        for (uint8 i; i < 8; i++) {
            address coin = pool_data.coins[i];
            if (coin == address(0)) continue;
            if (coin == NATIVE_TOKEN_ADDRESS) {
                coin = address(protector.getToken(protector.NATIVE_INDEX()).token);
            }

            (bool found, uint16 slot) = findPriceSlot(protector, tokens, IERC20Extended(coin));
            if (!found) return;

            uint256 token_decimals = _coinDecimals(configs, slot, coin);
            require(token_decimals <= 36, "CRV: decimals");
            uint256 rate = pool_data.has_stored_rates ? pool_data.rates[i] : 10 ** (36 - token_decimals);
            require(rate != 0, "CRV: rate");

            (uint256 price_numerator, uint256 price_scale) =
                OraclePriceMath.normalizedPriceBySlot(prices, configs, slot, protector);

            uint256 value =
                Math.mulDiv(Math.mulDiv(d_share, PRECISION, rate) * PRECISION, price_numerator, 10 ** price_scale);
            if (acc.coin_count == 0 || value < acc.target_value) acc.target_value = value;

            require(pool_data.balances[i] != 0, "CRV: pool balance");
            acc.coin_tokens[acc.coin_count] = IERC20Extended(coin);
            acc.spot_amounts[acc.coin_count] =
                Math.mulDiv(pool_data.balances[i], position.lp_amount, position.lp_total_supply);
            acc.spot_values[acc.coin_count] =
                Math.mulDiv(acc.spot_amounts[acc.coin_count] * PRECISION, price_numerator, 10 ** price_scale);
            acc.coin_count++;
        }
        require(acc.coin_count != 0, "CRV: no coins");

        _distribute(report, acc);
    }

    /// @notice Values a cryptoswap LP position at the lower of its invariant value at oracle prices and its share of the
    ///         pool balances at the same prices, and splits it by the spot composition.
    /// @dev Reports nothing if a coin is not accounted; reverts for more than 3 coins or a zero price.
    /// @param report Report the coin amounts are added to.
    /// @param protector Protector whose prices are used.
    /// @param pool_data Pool coins and balances.
    /// @param position LP position.
    function _addCryptoswapBalances(
        BalanceReport memory report,
        ProtectorV3 protector,
        PoolCoins memory pool_data,
        Position memory position
    ) internal view {
        (IERC20Extended[] memory tokens, uint256[] memory prices, TokenConfig[] memory configs) =
            protector.getTokensInfo(true, true, true);

        CoinAccounting memory acc;

        for (uint8 i; i < 8; i++) {
            address coin = pool_data.coins[i];
            if (coin == address(0)) continue;
            if (coin == NATIVE_TOKEN_ADDRESS) {
                coin = address(protector.getToken(protector.NATIVE_INDEX()).token);
            }

            (bool found, uint16 slot) = findPriceSlot(protector, tokens, IERC20Extended(coin));
            if (!found) return;
            require(acc.coin_count < 3, "CRV: coin count");

            (uint256 price_numerator, uint256 usd_value_scale) =
                OraclePriceMath.normalizedPriceBySlot(prices, configs, slot, protector);

            uint256 feed_scale = usd_value_scale - _coinDecimals(configs, slot, coin);
            require(feed_scale <= 77, "CRV: feed scale");
            uint256 coin_price = Math.mulDiv(price_numerator, PRECISION, 10 ** feed_scale);
            require(coin_price != 0, "CRV: coin price");

            require(pool_data.balances[i] != 0, "CRV: pool balance");
            acc.coin_prices[acc.coin_count] = coin_price;
            acc.coin_tokens[acc.coin_count] = IERC20Extended(coin);
            acc.spot_amounts[acc.coin_count] = pool_data.balances[i];
            acc.spot_values[acc.coin_count] =
                Math.mulDiv(acc.spot_amounts[acc.coin_count] * PRECISION, price_numerator, 10 ** usd_value_scale);
            acc.coin_count++;
        }
        require(acc.coin_count >= 2, "CRV: coin count");

        uint256 scale_product = PRECISION;
        for (uint256 i = 1; i < acc.coin_count; i++) {
            uint256 relative_price = Math.mulDiv(acc.coin_prices[i], PRECISION, acc.coin_prices[0]);
            require(relative_price != 0, "CRV: relative price");
            scale_product *= relative_price;
        }

        // square or cube root of scale_product, rounded down
        uint256 geometric_scale;
        if (acc.coin_count == 2) {
            geometric_scale = Math.sqrt(scale_product);
        } else {
            uint256 root = 1 << (Math.log2(scale_product) / 3 + 1);
            for (uint256 i; i < 8; i++) {
                root = (2 * root + scale_product / (root * root)) / 3;
            }
            if (root > scale_product / root / root) root--;
            geometric_scale = root;
        }

        uint256 d_share = Math.mulDiv(position.lp_amount, position.virtual_price, PRECISION) * acc.coin_count;
        d_share = Math.mulDiv(d_share, geometric_scale, PRECISION);

        uint256 spot_total;
        for (uint256 i; i < acc.coin_count; i++) {
            spot_total += acc.spot_values[i];
        }
        acc.target_value = Math.min(
            Math.mulDiv(d_share, acc.coin_prices[0], PRECISION),
            Math.mulDiv(spot_total, position.lp_amount, position.lp_total_supply)
        );

        _distribute(report, acc);
    }

    /// @notice Splits the target value between coins in proportion to their spot values and reports the amounts.
    /// @param report Report the coin amounts are added to.
    /// @param acc Valuation data with the target value and spot amounts.
    function _distribute(BalanceReport memory report, CoinAccounting memory acc) internal pure {
        uint256 spot_total;
        for (uint256 i; i < acc.coin_count; i++) {
            spot_total += acc.spot_values[i];
        }
        if (spot_total == 0) return;

        for (uint256 i; i < acc.coin_count; i++) {
            uint256 amount = Math.mulDiv(acc.spot_amounts[i], acc.target_value, spot_total);
            report.reportBalance(acc.coin_tokens[i], amount, false);
        }
    }

    /// @notice Reads the coins, balances and rates used for stableswap valuation.
    /// @dev `stored_rates` aligns with `get_coins`, so the underlying expansion is only used without it.
    /// @param curve_meta_registry Curve meta registry.
    /// @param pool Curve pool.
    /// @return pool_data Coins, balances and rates of the pool.
    function _coinsAndRates(ICurveMetaRegistry curve_meta_registry, address pool)
        internal
        view
        returns (PoolCoins memory pool_data)
    {
        (pool_data.has_stored_rates, pool_data.rates) = _tryStoredRates(pool);
        if (!pool_data.has_stored_rates) {
            try curve_meta_registry.get_underlying_coins(pool) returns (address[8] memory underlying_coins) {
                pool_data.coins = underlying_coins;
            } catch {}
            if (_hasAnyCurveToken(pool_data.coins)) {
                try curve_meta_registry.get_underlying_balances(pool) returns (uint256[8] memory underlying_balances) {
                    pool_data.balances = underlying_balances;
                } catch {}
                return pool_data;
            }
        }
        pool_data.coins = _coins(curve_meta_registry, pool);
        pool_data.balances = _poolBalances(curve_meta_registry, pool);
    }

    /// @notice Reads the pool coins from the meta registry; zeros if the call reverts.
    /// @param curve_meta_registry Curve meta registry.
    /// @param pool Curve pool.
    /// @return coins Pool coins.
    function _coins(ICurveMetaRegistry curve_meta_registry, address pool)
        internal
        view
        returns (address[8] memory coins)
    {
        try curve_meta_registry.get_coins(pool) returns (address[8] memory pool_coins) {
            coins = pool_coins;
        } catch {}
    }

    /// @notice Reads the pool balances from the meta registry; zeros if the call reverts.
    /// @param curve_meta_registry Curve meta registry.
    /// @param pool Curve pool.
    /// @return pool_balances Pool balance of each coin.
    function _poolBalances(ICurveMetaRegistry curve_meta_registry, address pool)
        internal
        view
        returns (uint256[8] memory pool_balances)
    {
        try curve_meta_registry.get_balances(pool) returns (uint256[8] memory registry_balances) {
            pool_balances = registry_balances;
        } catch {}
    }

    /// @notice Reads stored_rates of the pool, accepting both a fixed-size array and a dynamic array return.
    /// @param pool Curve pool.
    /// @return ok False if the pool has no stored_rates or the answer is malformed.
    /// @return rates Rates, aligned with get_coins.
    function _tryStoredRates(address pool) internal view returns (bool ok, uint256[8] memory rates) {
        (bool success, bytes memory result) = pool.staticcall(abi.encodeWithSignature("stored_rates()"));
        if (!success || result.length == 0 || result.length % 32 != 0 || result.length > 320) return (false, rates);

        uint256 head_words;
        uint256 count = result.length / 32;
        if (count >= 2) {
            uint256 array_offset;
            uint256 array_length;
            assembly {
                array_offset := mload(add(result, 32))
                array_length := mload(add(result, 64))
            }
            // no rate is ever as small as the 32-byte offset of a dynamic array, so the first word tells the shapes apart
            if (array_offset == 32) {
                if (array_length != count - 2) return (false, rates);
                head_words = 2;
                count = array_length;
            }
        }
        if (count == 0 || count > 8) return (false, rates);

        assembly {
            let source := add(result, mul(add(head_words, 1), 32))
            for { let i := 0 } lt(i, count) { i := add(i, 1) } {
                mstore(add(rates, mul(i, 32)), mload(add(source, mul(i, 32))))
            }
        }
        ok = true;
    }

    /// @notice True if at least one coin address is non-zero.
    /// @param pool_tokens Coin addresses.
    /// @return has_any True if any coin is set.
    function _hasAnyCurveToken(address[8] memory pool_tokens) internal pure returns (bool has_any) {
        for (uint8 i; i < 8; i++) {
            if (pool_tokens[i] != address(0)) return true;
        }
    }

    /// @notice True if the pool exposes gamma(), which only cryptoswap pools have.
    /// @param pool Curve pool.
    /// @return is_cryptoswap True for a cryptoswap pool.
    function _isCryptoswap(address pool) internal view returns (bool is_cryptoswap) {
        try ICurvePool(pool).gamma() returns (uint256) {
            is_cryptoswap = true;
        } catch {}
    }

    /// @notice Reads the pool virtual price; zero if the call reverts.
    /// @param pool Curve pool.
    /// @return virtual_price Virtual price, scale = 1e18.
    function _tryVirtualPrice(address pool) internal view returns (uint256 virtual_price) {
        try ICurvePool(pool).get_virtual_price() returns (uint256 _virtual_price) {
            virtual_price = _virtual_price;
        } catch {}
    }

    /// @notice Decimals of a coin: from the basket config for a basket slot, from the token for an aux slot.
    /// @param configs Basket token configs.
    /// @param slot Price slot of the coin.
    /// @param coin Coin address.
    /// @return Coin decimals.
    function _coinDecimals(TokenConfig[] memory configs, uint16 slot, address coin) internal view returns (uint256) {
        if (slot < AUX_BALANCE_OFFSET) return uint256(configs[slot].token_decimals);
        return uint256(IERC20Extended(coin).decimals());
    }
}
