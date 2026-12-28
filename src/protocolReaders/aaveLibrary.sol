// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC20Extended} from "../interfaces/IERC20Extended.sol";
import {ProtectorV3, ActionType} from "../ProtectorV3.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IAavePool} from "../interfaces/aave/IAavePool.sol";
import {IAaveOracle} from "../interfaces/aave/IAaveOracle.sol";
import {IAavePoolAddressesProvider} from "../interfaces/aave/IAavePoolAddressesProvider.sol";
import {IAaveDataProvider} from "../interfaces/aave/IAaveDataProvider.sol";
import {Balances, findPriceSlot} from "./libraries/BalanceAccumulator.sol";

/// @notice Library that classifies Protector interactions with Aave V3 and surfaces balance information.
library AaveLibrary {
    /// @notice Minimum liquidation health factor after a borrow, a collateral withdrawal or an eMode switch,
    ///         1e18 = 1.0; below it the action is NOT_ALLOWED (E_41).
    uint256 internal constant MIN_HEALTH_FACTOR_WAD = 1.05e18;

    // Aave operation selectors
    bytes4 constant SUPPLY = bytes4(keccak256("supply(address,uint256,address,uint16)"));
    bytes4 constant BORROW = bytes4(keccak256("borrow(address,uint256,uint256,uint16,address)"));
    bytes4 constant WITHDRAW = bytes4(keccak256("withdraw(address,uint256,address)"));
    bytes4 constant REPAY = bytes4(keccak256("repay(address,uint256,uint256,address)"));
    bytes4 constant SET_USER_EMODE = bytes4(keccak256("setUserEMode(uint8)"));
    bytes4 constant FLASH_LOAN =
        bytes4(keccak256("flashLoan(address,address[],uint256[],uint256[],address,bytes,uint16)"));

    /// @notice Sends every supported Aave Pool selector to calldata verification; any other selector is NOT_ALLOWED.
    /// @dev Callee and approval receiver are always the Aave Pool.
    /// @param selector First 4 bytes of the action calldata.
    /// @param aave_endpoint Aave V3 Pool.
    /// @return action_type CALLDATA_VERIFICATION_NEEDED for a supported selector, NOT_ALLOWED otherwise.
    /// @return callee The Aave Pool; zero when not allowed.
    /// @return payee Approval receiver, the Aave Pool; zero when not allowed.
    function getActionTypeBySelector(bytes4 selector, address aave_endpoint)
        internal pure returns (ActionType action_type, address callee, address payee)
    {
        // without a pool the call would land on address(0) and report success without doing anything
        if (aave_endpoint == address(0)) return (ActionType.NOT_ALLOWED, address(0), address(0));
        if (
            selector == SUPPLY || selector == BORROW || selector == WITHDRAW || selector == REPAY
                || selector == FLASH_LOAN || selector == SET_USER_EMODE
        ) {
            return (ActionType.CALLDATA_VERIFICATION_NEEDED, aave_endpoint, aave_endpoint);
        }
    }

    /// @notice Validates Aave supply/borrow/withdraw/repay/flashLoan/setUserEMode calldata before execution.
    /// @dev Ensures the recipient/onBehalfOf is the Protector itself. Every asset must be a non-synthetic basket
    ///      token or an active non-synthetic aux registry token, because balance accounting sees nothing outside both.
    ///      Borrowing and collateral withdrawal are refused when the projected liquidation health factor falls below
    ///      1.05. setUserEMode is allowed only if _isEModeAllowed passes for the new category; it returns
    ///      ALLOWED_WITHOUT_BALANCE_CHANGE.
    /// @param protector Protector executing the action.
    /// @param data Full action calldata, selector included.
    /// @param aave_endpoint Aave V3 Pool.
    /// @return Action type, NOT_ALLOWED if any check fails.
    /// @return Callee, the Aave Pool; zero when not allowed.
    /// @return Approval receiver, the Aave Pool; zero when not allowed.
    function getActionTypeByCalldata(ProtectorV3 protector, bytes calldata data, address aave_endpoint)
        external
        view
        returns (ActionType, address, address)
    {
        if (data.length < 4) return (ActionType.NOT_ALLOWED, address(0), address(0));
        bytes4 _selector = bytes4(data[0:4]);

        if (_selector == SET_USER_EMODE) {
            if (data.length != 4 + 32 || aave_endpoint == address(0)) {
                return (ActionType.NOT_ALLOWED, address(0), address(0));
            }
            uint256 category = abi.decode(data[4:], (uint256));
            if (
                category > type(uint8).max
                    || !_isEModeAllowed(IAavePool(aave_endpoint), address(protector), uint8(category))
            ) return (ActionType.NOT_ALLOWED, address(0), address(0));
            return (ActionType.ALLOWED_WITHOUT_BALANCE_CHANGE, aave_endpoint, aave_endpoint);
        }

        // flash loan must come back to the Protector, be repaid in the same transaction (all rate modes 0, no debt
        // is opened) and run only performCallbackActions, which checks nested balances in regular batches
        if (_selector == FLASH_LOAN) {
            (
                address _receiver,
                address[] memory _assets,
                uint256[] memory _amounts,
                uint256[] memory _rate_modes,
                address _onBehalfOf,
                bytes memory _params,
            ) = abi.decode(data[4:], (address, address[], uint256[], uint256[], address, bytes, uint16));

            if (_receiver != address(protector)) return (ActionType.NOT_ALLOWED, address(0), address(0));
            if (_onBehalfOf != address(protector)) return (ActionType.NOT_ALLOWED, address(0), address(0));
            if (_assets.length == 0 || _assets.length != _amounts.length || _assets.length != _rate_modes.length) {
                return (ActionType.NOT_ALLOWED, address(0), address(0));
            }
            if (_params.length < 4 || bytes4(_params) != ProtectorV3.performCallbackActions.selector) {
                return (ActionType.NOT_ALLOWED, address(0), address(0));
            }

            for (uint256 i; i < _assets.length; i++) {
                if (_rate_modes[i] != 0 || _amounts[i] == 0) return (ActionType.NOT_ALLOWED, address(0), address(0));
                if (!_isAccountedToken(protector, _assets[i])) return (ActionType.NOT_ALLOWED, address(0), address(0));
            }

            return (ActionType.ALLOWED_WITH_CALLBACK_AND_BALANCE_DELTA_LIMIT, aave_endpoint, aave_endpoint);
        }

        // check that data.length matches the supply selector and the deposit is opened on the Protector's account;
        // the aToken becomes collateral only on a supply into a zero balance, if its LTV, eMode included, is not 0
        if (_selector == SUPPLY) {
            if (data.length != 4 + 4 * 32) return (ActionType.NOT_ALLOWED, address(0), address(0));
            (address _asset,, address _onBehalfOf,) = abi.decode(data[4:], (address, uint256, address, uint16));
            if (_onBehalfOf != address(protector)) return (ActionType.NOT_ALLOWED, address(0), address(0));
            if (!_isAccountedToken(protector, _asset)) return (ActionType.NOT_ALLOWED, address(0), address(0));
            return (ActionType.ALLOWED_WITH_BALANCE_ROUNDING, aave_endpoint, aave_endpoint);
        }

        // check that data.length matches the borrow selector, debt is opened against the Protector,
        // interestRateMode = 2 (variable; stable-rate is deprecated and not accounted for)
        if (_selector == BORROW) {
            if (data.length != 4 + 5 * 32) return (ActionType.NOT_ALLOWED, address(0), address(0));
            (address _asset, uint256 _amount, uint256 _interestRateMode,, address _onBehalfOf) =
                abi.decode(data[4:], (address, uint256, uint256, uint16, address));
            if (_onBehalfOf != address(protector)) return (ActionType.NOT_ALLOWED, address(0), address(0));
            if (_interestRateMode != 2) return (ActionType.NOT_ALLOWED, address(0), address(0));
            if (!_isAccountedToken(protector, _asset)) return (ActionType.NOT_ALLOWED, address(0), address(0));
            if (!_isHealthyAfter(IAavePool(aave_endpoint), address(protector), _asset, _amount, true)) {
                return (ActionType.NOT_ALLOWED, address(0), address(0));
            }
            return (ActionType.ALLOWED_WITH_BALANCE_ROUNDING, aave_endpoint, aave_endpoint);
        }

        // check that data.length matches the withdraw selector and funds are sent back to the Protector
        if (_selector == WITHDRAW) {
            if (data.length != 4 + 3 * 32) return (ActionType.NOT_ALLOWED, address(0), address(0));
            (address _asset, uint256 _amount, address _to) = abi.decode(data[4:], (address, uint256, address));
            if (_to != address(protector)) return (ActionType.NOT_ALLOWED, address(0), address(0));
            if (!_isAccountedToken(protector, _asset)) return (ActionType.NOT_ALLOWED, address(0), address(0));
            if (!_isHealthyAfter(IAavePool(aave_endpoint), address(protector), _asset, _amount, false)) {
                return (ActionType.NOT_ALLOWED, address(0), address(0));
            }
            return (ActionType.ALLOWED_WITH_BALANCE_ROUNDING, aave_endpoint, aave_endpoint);
        }

        // check that data.length matches the repay selector, the Protector's own debt is repaid,
        // interestRateMode = 2 (variable, mirrors borrow)
        if (_selector == REPAY) {
            if (data.length != 4 + 4 * 32) return (ActionType.NOT_ALLOWED, address(0), address(0));
            (address _asset,, uint256 _interestRateMode, address _onBehalfOf) =
                abi.decode(data[4:], (address, uint256, uint256, address));
            if (_onBehalfOf != address(protector)) return (ActionType.NOT_ALLOWED, address(0), address(0));
            if (_interestRateMode != 2) return (ActionType.NOT_ALLOWED, address(0), address(0));
            if (!_isAccountedToken(protector, _asset)) return (ActionType.NOT_ALLOWED, address(0), address(0));
            return (ActionType.ALLOWED_WITH_BALANCE_ROUNDING, aave_endpoint, aave_endpoint);
        }

        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }

    /// @notice Pool settings used to mirror Aave's health factor for one eMode category.
    /// @dev Aave revisions: 9 = v3.5 sums value * threshold over assets; 10 = v3.6 adds the ltvzero bitmap and the
    ///      borrowingEnabled check outside eMode; 11 = v3.7 adds isolated categories. Later revisions are treated
    ///      as 11.
    ///      Reserve configuration bits: 0-15 LTV, 16-31 liquidation threshold, 48-55 decimals, 58 borrowingEnabled,
    ///      168-175 eMode category before the collateral bitmap.
    struct HealthConfig {
        /// @notice Aave price oracle of the pool.
        IAaveOracle oracle;
        /// @notice eMode category, zero means none.
        uint8 category;
        /// @notice Category LTV, scale = 1e4; zero in pools without the collateral bitmap.
        uint16 category_ltv;
        /// @notice Category liquidation threshold, scale = 1e4; zero means the category does not exist.
        uint16 category_threshold;
        /// @notice Reserves allowed as collateral in the category, bit = reserve id.
        uint128 collateral_bitmap;
        /// @notice Category price from its legacy price source, zero if none.
        uint256 category_price;
        /// @notice POOL_REVISION of the pool, zero if it has no such getter.
        uint256 revision;
        /// @notice True if the category is not zero and the pool defines categories by bitmaps.
        bool bitmap_emode;
    }

    /// @notice Reads the oracle, revision and eMode category settings of the pool.
    /// @param pool Aave V3 Pool.
    /// @param category eMode category, zero means none.
    /// @return config Settings for the health computation.
    function _healthConfig(IAavePool pool, uint8 category) internal view returns (HealthConfig memory config) {
        config.oracle = IAaveOracle(IAavePoolAddressesProvider(pool.ADDRESSES_PROVIDER()).getPriceOracle());
        try pool.POOL_REVISION() returns (uint256 revision) {
            config.revision = revision;
        } catch {}
        config.category = category;
        if (category != 0) {
            try pool.getEModeCategoryCollateralConfig(category) returns (uint16 ltv, uint16 threshold, uint16) {
                config.bitmap_emode = true;
                config.category_ltv = ltv;
                config.category_threshold = threshold;
                config.collateral_bitmap = pool.getEModeCategoryCollateralBitmap(category);
            } catch {
                IAavePool.EModeCategory memory legacy_category = pool.getEModeCategoryData(category);
                config.category_threshold = legacy_category.liquidationThreshold;
                if (legacy_category.priceSource != address(0)) {
                    config.category_price = config.oracle.getAssetPrice(legacy_category.priceSource);
                }
            }
        }
    }

    /// @notice Price, liquidation threshold and unit of one reserve under the category of `config`.
    /// @dev A reserve in the category takes the category threshold, and the category price if it has one.
    /// @param config Settings from _healthConfig.
    /// @param asset Reserve asset.
    /// @param reserve_config Reserve configuration bitmap.
    /// @param id Reserve id.
    /// @return price Oracle price of the asset, in oracle base currency.
    /// @return threshold Liquidation threshold, scale = 1e4.
    /// @return unit 10 ** asset decimals.
    function _assetHealthConfig(HealthConfig memory config, address asset, uint256 reserve_config, uint16 id)
        internal
        view
        returns (uint256 price, uint256 threshold, uint256 unit)
    {
        threshold = (reserve_config >> 16) & 0xffff;
        bool in_category = config.category != 0
            && (
                config.bitmap_emode
                    ? (uint256(config.collateral_bitmap) & (uint256(1) << id)) != 0
                    : uint8(reserve_config >> 168) == config.category
            );
        if (in_category) threshold = config.category_threshold;
        price = in_category && config.category_price != 0 ? config.category_price : config.oracle.getAssetPrice(asset);
        unit = 10 ** ((reserve_config >> 48) & 0xff);
    }

    /// @notice True if switching `account` to eMode category `category` keeps every borrowed asset borrowable,
    ///         every collateral allowed and the health factor at or above MIN_HEALTH_FACTOR_WAD.
    /// @dev Mirrors the checks of Aave's setUserEMode. A category with a zero liquidation threshold does not exist
    ///      and is refused. An account without positions may switch to any existing category.
    /// @param pool Aave V3 Pool.
    /// @param account Account switching category, the Protector.
    /// @param category New eMode category, zero leaves eMode.
    /// @return True if the switch is allowed.
    function _isEModeAllowed(IAavePool pool, address account, uint8 category) internal view returns (bool) {
        HealthConfig memory config = _healthConfig(pool, category);
        if (category != 0 && config.category_threshold == 0) return false;
        uint8 current_category = uint8(pool.getUserEMode(account));
        if (category == current_category && (category == 0 || config.bitmap_emode)) return true;

        uint256 user_config = pool.getUserConfiguration(account);
        if (user_config == 0) return true;

        uint128 borrowable_bitmap = config.bitmap_emode ? pool.getEModeCategoryBorrowableBitmap(category) : 0;
        uint128 ltvzero_bitmap =
            category != 0 && config.revision >= 10 ? pool.getEModeCategoryLtvzeroBitmap(category) : 0;
        bool isolated = category != 0 && config.revision >= 11 && pool.getIsEModeCategoryIsolated(category);
        bool reprice_debt = config.category_price != 0
            || (
                !config.bitmap_emode && current_category != 0
                    && _healthConfig(pool, current_category).category_price != 0
            );
        uint256 debt;
        if (!reprice_debt) (, debt,,,,) = pool.getUserAccountData(account);

        uint256 total_collateral;
        uint256 weighted_collateral;
        for (uint16 id; user_config != 0; id++) {
            bool borrowing = (user_config & 1) != 0;
            bool using_as_collateral = (user_config & 2) != 0;
            user_config >>= 2;
            if (!borrowing && !using_as_collateral) continue;

            address asset = pool.getReserveAddressById(id);
            if (asset == address(0)) continue;
            IAavePool.ReserveData memory reserve = pool.getReserveData(asset);
            uint256 reserve_bit = uint256(1) << id;
            if (borrowing) {
                if (category != 0) {
                    bool borrowable = config.bitmap_emode
                        ? (borrowable_bitmap & reserve_bit) != 0
                        : uint8(reserve.configuration >> 168) == category;
                    if (!borrowable) return false;
                } else if (config.revision >= 10 && (reserve.configuration & (uint256(1) << 58)) == 0) {
                    return false;
                }
            }

            if (using_as_collateral && config.revision >= 10) {
                bool collateral_allowed = (config.collateral_bitmap & reserve_bit) != 0
                    ? config.category_ltv != 0 && (ltvzero_bitmap & reserve_bit) == 0
                    : !isolated && uint16(reserve.configuration) != 0;
                if (!collateral_allowed) return false;
            }

            bool count_collateral = using_as_collateral && (debt != 0 || reprice_debt)
                && (config.revision >= 10 || uint16(reserve.configuration >> 16) != 0);
            if (!count_collateral && !(borrowing && reprice_debt)) continue;
            (uint256 price, uint256 threshold, uint256 unit) =
                _assetHealthConfig(config, asset, reserve.configuration, id);
            if (borrowing && reprice_debt) {
                uint256 borrowed = IERC20Extended(reserve.variableDebtTokenAddress).balanceOf(account)
                    + IERC20Extended(reserve.stableDebtTokenAddress).balanceOf(account);
                debt += Math.mulDiv(borrowed, price, unit);
            }
            if (count_collateral) {
                uint256 supplied = IERC20Extended(reserve.aTokenAddress).balanceOf(account);
                uint256 value = Math.mulDiv(supplied, price, unit);
                total_collateral += value;
                weighted_collateral += value * threshold;
            }
        }
        if (debt == 0) return true;
        if (config.revision >= 9) {
            return debt <= Math.mulDiv(weighted_collateral, 1e18, 1e4 * MIN_HEALTH_FACTOR_WAD);
        }
        return _meetsHealthFactor(config, total_collateral, weighted_collateral, debt);
    }

    /// @notice True if the position stays at or above the minimum liquidation health factor (MIN_HEALTH_FACTOR_WAD,
    ///         1.05) after the action.
    /// @dev Mirrors Aave's own liquidation check: its oracle prices and liquidation thresholds, debt rounded up,
    ///      collateral rounded down. A withdrawal without debt or of an asset not used as collateral passes.
    ///      A failed read of the pool reverts the classification.
    /// @param pool Aave V3 Pool.
    /// @param account Account acting, the Protector.
    /// @param asset Asset borrowed or withdrawn.
    /// @param amount Amount borrowed or withdrawn, in asset units; type(uint256).max withdraws the whole balance.
    /// @param borrowing True for a borrow, false for a withdrawal.
    /// @return True if the health factor stays at or above the minimum.
    function _isHealthyAfter(IAavePool pool, address account, address asset, uint256 amount, bool borrowing)
        internal
        view
        returns (bool)
    {
        (uint256 collateral, uint256 debt,, uint256 threshold,,) = pool.getUserAccountData(account);
        if (!borrowing && debt == 0) return true;
        IAavePool.ReserveData memory reserve = pool.getReserveData(asset);
        uint256 user_config = pool.getUserConfiguration(account);
        if (!borrowing && (user_config & (uint256(1) << (uint256(reserve.id) * 2 + 1))) == 0) return true;
        HealthConfig memory config = _healthConfig(pool, uint8(pool.getUserEMode(account)));
        if (borrowing) {
            (uint256 price,, uint256 unit) = _assetHealthConfig(config, asset, reserve.configuration, reserve.id);
            uint256 rounding = Math.ceilDiv(pool.getReserveNormalizedVariableDebt(asset), 1e27);
            debt += Math.mulDiv(amount + rounding, price, unit, Math.Rounding.Ceil);
            if (config.revision < 9) {
                uint256 collateral_value_weighted = Math.mulDiv(collateral, threshold, 1e4);
                return debt <= Math.mulDiv(collateral_value_weighted, 1e18, MIN_HEALTH_FACTOR_WAD);
            }
        }
        uint256 balance;
        if (!borrowing) {
            balance = IERC20Extended(reserve.aTokenAddress).balanceOf(account);
            if (amount == type(uint256).max) amount = balance;
            if (amount > balance) return false;
        }
        address[] memory assets = pool.getReservesList();
        uint256 weighted_collateral;
        uint256 total_collateral;
        for (uint256 i; i < assets.length; i++) {
            IAavePool.ReserveData memory current = pool.getReserveData(assets[i]);
            if ((user_config & (uint256(1) << (uint256(current.id) * 2 + 1))) == 0) continue;
            (uint256 price, uint256 asset_threshold, uint256 unit) =
                _assetHealthConfig(config, assets[i], current.configuration, current.id);
            uint256 supplied = IERC20Extended(current.aTokenAddress).balanceOf(account);
            if (config.revision < 10 && ((current.configuration >> 16) & 0xffff) == 0) continue;
            if (!borrowing && assets[i] == asset) {
                supplied -= amount;
                if (amount != balance && amount != 0) {
                    uint256 rounding = Math.ceilDiv(pool.getReserveNormalizedIncome(asset), 1e27);
                    supplied = supplied > rounding ? supplied - rounding : 0;
                }
            }
            uint256 value = Math.mulDiv(supplied, price, unit);
            total_collateral += value;
            weighted_collateral += value * asset_threshold;
        }
        return _meetsHealthFactor(config, total_collateral, weighted_collateral, debt);
    }

    /// @notice True if debt is covered by the weighted collateral with the MIN_HEALTH_FACTOR_WAD buffer.
    /// @dev Revisions before 9 apply the average threshold to the total collateral, as Aave did then.
    /// @param config Settings from _healthConfig.
    /// @param total_collateral Collateral value, in oracle base currency.
    /// @param weighted_collateral Sum of value * threshold, threshold scale = 1e4.
    /// @param debt Debt value, in oracle base currency.
    /// @return True if the health factor is at or above the minimum; false without collateral.
    function _meetsHealthFactor(
        HealthConfig memory config,
        uint256 total_collateral,
        uint256 weighted_collateral,
        uint256 debt
    ) internal pure returns (bool) {
        if (total_collateral == 0) return false;
        weighted_collateral = config.revision >= 9
            ? weighted_collateral / 1e4
            : Math.mulDiv(total_collateral, weighted_collateral / total_collateral, 1e4);
        return debt <= Math.mulDiv(weighted_collateral, 1e18, MIN_HEALTH_FACTOR_WAD);
    }

    /// @notice Reports the Protector's Aave position for every non-synthetic basket token, then every
    ///         active non-synthetic aux registry token.
    /// @dev Supply and variable debt are booked as separate entries, never as one netted figure, so the
    ///      protector sees a gross debt. The aToken and debt-token addresses are an Aave implementation
    ///      detail and never leave this library.
    /// @param balances Accumulator the supply and debt amounts are added to, in underlying token units.
    /// @param protector Protector whose position is reported.
    /// @param aave_data_provider Aave V3 data provider that maps an asset to its aToken and debt tokens.
    function addTokenBalances(
        Balances memory balances,
        ProtectorV3 protector,
        IAaveDataProvider aave_data_provider
    ) internal view {
        (IERC20Extended[] memory _basket, , ) = protector.getTokensInfo(false, false, true);
        IERC20Extended[] memory _aux = protector.getAuxTokensInfo(false);

        for (uint256 i; i < _basket.length + _aux.length; i++) {
            IERC20Extended _token = i < _basket.length ? _basket[i] : _aux[i - _basket.length];
            if (address(_token) == address(0)) continue;
            (address _deposit, , address _debt) = aave_data_provider.getReserveTokensAddresses(address(_token));
            balances.addBalance(_token, _getBalance(protector, IERC20Extended(_deposit)), false);
            balances.addBalance(_token, _getBalance(protector, IERC20Extended(_debt)), true);
        }
    }

    /// @notice Reads the Protector's ERC20 balance.
    /// @dev Zero address means the asset has no Aave reserve and resolves to zero.
    /// @param protector Protector whose balance is read.
    /// @param token aToken or variable debt token of the asset.
    /// @return Balance in token units, including accrued interest.
    function _getBalance(ProtectorV3 protector, IERC20Extended token) internal view returns (uint256) {
        if(address(token) == address(0)) return 0;
        return token.balanceOf(address(protector));
    }

    /// @notice Checks that the token is visible to balance accounting.
    /// @param protector Protector whose basket and aux registry are checked.
    /// @param token Token to check.
    /// @return found True if the token is a non-synthetic basket token or an active non-synthetic aux registry token.
    function _isAccountedToken(ProtectorV3 protector, address token) internal view returns (bool found) {
        if (token == address(0)) return false;
        (IERC20Extended[] memory _basket, , ) = protector.getTokensInfo(false, false, true);
        (found, ) = findPriceSlot(protector, _basket, IERC20Extended(token));
    }
}
