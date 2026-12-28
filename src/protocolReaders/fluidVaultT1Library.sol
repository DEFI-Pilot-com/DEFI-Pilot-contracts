// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {ActionType, ProtectorV3} from "../ProtectorV3.sol";
import {IERC20Extended} from "../interfaces/IERC20Extended.sol";
import {IERC721OwnerOf} from "../interfaces/IERC721OwnerOf.sol";
import {IProtocolReaderV2} from "../interfaces/IProtocolReaderV2.sol";
import {BalanceReport, newReport, findPriceSlot} from "./libraries/BalanceAccumulator.sol";
import {UserPosition, VaultEntireData} from "../interfaces/fluid/IFluidLiquidityResolver.sol";
import {IFluidVaultResolver} from "../interfaces/fluid/IFluidVaultResolver.sol";

/// @notice Library that classifies Protector actions on Fluid T1 vaults (one collateral token, one debt token) and
///         reports the collateral and net debt returned by the resolver for the Protector's position NFT.
/// @dev reader_data of a slot is abi.encode(address vault, uint256 nft_id). nft_id = 0 is an unbound slot that
///      reports nothing and allows only opening a new position; the minted NFT id is bound by writing the slot
///      again. The new position stays invisible to accounting until then, so the value moved into it has to be
///      covered by a donation, and a position opened with debt cannot be bound in a regular batch: binding it adds a
///      debt, which a reader_data write rejects (E_55). Smart collateral and smart debt vaults
///      (T2-T4) are rejected.
library FluidVaultT1Library {
    /// @notice Minimum liquidation health factor after a borrow or a collateral withdrawal, 1e18 = 1.0; below it the
    ///         action is NOT_ALLOWED (E_41).
    uint256 internal constant MIN_HEALTH_FACTOR_WAD = 1.05e18;

    /// @notice operate(nftId, newCol, newDebt, to): positive newCol deposits, negative withdraws; positive newDebt
    ///         borrows, negative repays; nftId = 0 opens a new position.
    bytes4 internal constant FLUID_T1_OPERATE = bytes4(keccak256("operate(uint256,int256,int256,address)"));
    /// @notice Fluid's placeholder for the native coin; it is accounted as the Protector's wrapped native token
    ///         (NATIVE_INDEX).
    address internal constant NATIVE_TOKEN_ADDRESS = 0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE;

    /// @notice Sends operate to calldata verification when the slot holds a vault; anything else is NOT_ALLOWED.
    /// @param protector Protector executing the action.
    /// @param selector First 4 bytes of the action calldata.
    /// @param contract_index Reader slot of the position, in the Fluid T1 range.
    /// @return Action type.
    /// @return Callee, the slot's vault; zero when not allowed.
    /// @return Approval receiver, the slot's vault; zero when not allowed.
    function getActionTypeBySelector(ProtectorV3 protector, bytes4 selector, uint8 contract_index)
        external
        view
        returns (ActionType, address, address)
    {
        bytes memory protocol_data = protector.reader_data(IProtocolReaderV2(address(this)), contract_index);
        if (protocol_data.length != 64) return (ActionType.NOT_ALLOWED, address(0), address(0));
        (address vault,) = abi.decode(protocol_data, (address, uint256));
        if (selector == FLUID_T1_OPERATE && vault != address(0)) {
            return (ActionType.CALLDATA_VERIFICATION_NEEDED, vault, vault);
        }
        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }

    /// @notice Validates operate on the slot's vault: withdrawn and borrowed funds go to the Protector; nftId = 0
    ///         opens a new position, any other nftId must be the slot's NFT, owned by the Protector, in this vault.
    /// @dev Borrowing and collateral withdrawal require a liquidation health factor of at least 1.05, except
    ///      combined repayment and withdrawal that does not increase the debt-to-collateral ratio. Opening a
    ///      position is allowed from any slot of the vault. While the vault oracle does not answer, only deposits and
    ///      repayments pass.
    /// @param protector Protector executing the action.
    /// @param fluid_vault_resolver Fluid vault resolver used to read the position.
    /// @param data Full action calldata, selector included.
    /// @param contract_index Reader slot of the position, in the Fluid T1 range.
    /// @return ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT for a new position, ALLOWED_WITH_BALANCE_ROUNDING for an
    ///         existing one, NOT_ALLOWED otherwise.
    /// @return Callee, the slot's vault; zero when not allowed.
    /// @return Approval receiver, the slot's vault; zero when not allowed.
    function getActionTypeByCalldata(
        ProtectorV3 protector,
        IFluidVaultResolver fluid_vault_resolver,
        bytes calldata data,
        uint8 contract_index
    ) external view returns (ActionType, address, address) {
        if (data.length < 4) return (ActionType.NOT_ALLOWED, address(0), address(0));

        bytes memory protocol_data = protector.reader_data(IProtocolReaderV2(address(this)), contract_index);
        if (protocol_data.length != 64) return (ActionType.NOT_ALLOWED, address(0), address(0));
        (address vault, uint256 slot_nft_id) = abi.decode(protocol_data, (address, uint256));
        if (vault == address(0)) return (ActionType.NOT_ALLOWED, address(0), address(0));

        bytes4 selector = bytes4(data[0:4]);
        if (selector != FLUID_T1_OPERATE) return (ActionType.NOT_ALLOWED, address(0), address(0));

        (uint256 nftId, int256 new_col, int256 new_debt, address to) =
            abi.decode(data[4:], (uint256, int256, int256, address));
        if (to != address(protector)) return (ActionType.NOT_ALLOWED, address(0), address(0));

        if (nftId != 0) {
            if (slot_nft_id != nftId) return (ActionType.NOT_ALLOWED, address(0), address(0));
            if (new_col >= 0 && new_debt <= 0) {
                if (fluid_vault_resolver.vaultByNftId(nftId) != vault) {
                    return (ActionType.NOT_ALLOWED, address(0), address(0));
                }
                if (IERC721OwnerOf(fluid_vault_resolver.FACTORY()).ownerOf(nftId) != address(protector)) {
                    return (ActionType.NOT_ALLOWED, address(0), address(0));
                }
                return (ActionType.ALLOWED_WITH_BALANCE_ROUNDING, vault, vault);
            }
            try fluid_vault_resolver.positionByNftId(nftId) returns (
                UserPosition memory position, VaultEntireData memory vault_data
            ) {
                if (position.owner != address(protector)) return (ActionType.NOT_ALLOWED, address(0), address(0));
                if (vault_data.vault != vault) return (ActionType.NOT_ALLOWED, address(0), address(0));
                if (!_isHealthyAfter(position, vault_data, new_col, new_debt)) {
                    return (ActionType.NOT_ALLOWED, address(0), address(0));
                }
            } catch {
                return (ActionType.NOT_ALLOWED, address(0), address(0));
            }
        }

        if (nftId == 0 && (new_col < 0 || new_debt > 0)) {
            VaultEntireData memory vault_data = fluid_vault_resolver.getVaultEntireData(vault);
            UserPosition memory position;
            if (!_isHealthyAfter(position, vault_data, new_col, new_debt)) {
                return (ActionType.NOT_ALLOWED, address(0), address(0));
            }
        }
        return nftId == 0
            ? (ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT, vault, vault)
            : (ActionType.ALLOWED_WITH_BALANCE_ROUNDING, vault, vault);
    }

    /// @notice Checks the projected liquidation health factor in token units, allowing for one tick of debt rounding.
    /// @dev Full repayment passes. Combined repayment and withdrawal may stay below 1.05 if the projected
    ///      debt-to-collateral ratio does not increase.
    /// @param position Current position; nftId = 0 for a new one.
    /// @param vault_data Vault state and configuration.
    /// @param new_col Collateral change of operate, in collateral token units.
    /// @param new_debt Debt change of operate, in debt token units.
    /// @return True if the operation meets the health check or qualifies for recovery.
    function _isHealthyAfter(
        UserPosition memory position,
        VaultEntireData memory vault_data,
        int256 new_col,
        int256 new_debt
    ) internal pure returns (bool) {
        if (new_debt == type(int256).min || (position.borrow == 0 && new_debt <= 0)) return true;

        uint256 collateral = position.supply;
        if (new_col == type(int256).min) {
            collateral = 0;
        } else if (new_col < 0) {
            uint256 withdrawn = uint256(-new_col) + 1;
            if (withdrawn > collateral) return false;
            collateral -= withdrawn;
        } else if (new_col > 0) {
            collateral += uint256(new_col);
            uint256 collateral_limit =
                Math.mulDiv(type(uint128).max, vault_data.exchangePricesAndRates.vaultSupplyExchangePrice, 1e12);
            if (collateral > collateral_limit) return false;
        }

        uint256 debt = position.borrow;
        if (new_debt < 0) {
            uint256 repaid = uint256(-new_debt) - 1;
            if (repaid > debt) return false;
            debt -= repaid;
            if (debt == 0) return true;
            if (collateral == 0) return false;
            if (new_col < 0 && debt <= Math.mulDiv(position.borrow, collateral, position.supply)) return true;
        } else if (new_debt > 0) {
            debt += Math.mulDiv(uint256(new_debt), 1e4 + uint256(vault_data.configs.borrowFee), 1e4, Math.Rounding.Ceil);
            uint256 debt_limit =
                Math.mulDiv(type(uint128).max, vault_data.exchangePricesAndRates.vaultBorrowExchangePrice, 1e12);
            if (debt > debt_limit) return false;
        }

        // one vault tick (0.15%) plus 2 units for rounding
        uint256 buffered_debt = Math.mulDiv(debt, 10_015, 10_000, Math.Rounding.Ceil) + 2;
        // 1e31 = 1e27 (oracle price scale) * 1e4 (threshold scale)
        uint256 max_debt = Math.mulDiv(
            collateral * vault_data.configs.liquidationThreshold, vault_data.configs.oraclePriceLiquidate, 1e31
        );
        return buffered_debt <= Math.mulDiv(max_debt, 1e18, MIN_HEALTH_FACTOR_WAD);
    }

    /// @notice Reports the slot's position: collateral as an asset and debt as a separate debt entry.
    /// @dev Reports nothing, neither collateral nor debt, for an unbound slot, an NFT that is no longer the
    ///      Protector's (Fluid can take one with dust debt, or any in a vault it allowlisted) or no longer in the
    ///      slot's vault, an
    ///      empty position, or a position whose collateral or debt token is not accounted. Reverts for a non-empty
    ///      position in a smart collateral or smart debt vault, and when the resolver call reverts, which includes a
    ///      vault oracle that does not answer.
    /// @param protector Protector whose position is reported.
    /// @param fluid_vault_resolver Fluid vault resolver used to read the position.
    /// @param contract_index Reader slot of the position, in the Fluid T1 range.
    /// @return report Up to two entries in token units: collateral and debt.
    function addTokenBalances(ProtectorV3 protector, IFluidVaultResolver fluid_vault_resolver, uint8 contract_index)
        external
        view
        returns (BalanceReport memory report)
    {
        report = newReport(2);

        bytes memory protocol_data = protector.reader_data(IProtocolReaderV2(address(this)), contract_index);
        if (protocol_data.length == 0) return report;
        require(protocol_data.length == 64, "FLT1: data");
        (address vault, uint256 nftId) = abi.decode(protocol_data, (address, uint256));
        require(vault != address(0), "FLT1: vault");
        if (nftId == 0) return report;

        (UserPosition memory position, VaultEntireData memory vault_data) = fluid_vault_resolver.positionByNftId(nftId);

        if (position.owner != address(protector) || vault_data.vault != vault) return report;
        if (position.supply == 0 && position.borrow == 0) return report;

        require(!vault_data.isSmartCol && !vault_data.isSmartDebt, "FLT1: vault type");

        (IERC20Extended[] memory tokens,,) = protector.getTokensInfo(false, false, true);

        bool supply_found = true;
        IERC20Extended supply_token;
        if (position.supply > 0) {
            supply_token = IERC20Extended(_resolveNative(protector, vault_data.constantVariables.supplyToken.token0));
            (supply_found,) = findPriceSlot(protector, tokens, supply_token);
        }

        bool borrow_found = true;
        IERC20Extended borrow_token;
        if (position.borrow > 0) {
            borrow_token = IERC20Extended(_resolveNative(protector, vault_data.constantVariables.borrowToken.token0));
            (borrow_found,) = findPriceSlot(protector, tokens, borrow_token);
        }

        if (!supply_found || !borrow_found) return report;

        report.reportBalance(supply_token, position.supply, false);
        report.reportBalance(borrow_token, position.borrow, true);
    }

    /// @notice Accepts a slot payload naming a vault listed by the Fluid vault resolver, not a smart collateral or
    ///         smart debt vault, with accounted collateral and debt tokens; a non-zero NFT id must be the
    ///         Protector's position in this vault and not bound in another slot of the range.
    /// @param protector Protector storing the payload.
    /// @param fluid_vault_resolver Fluid vault resolver that lists genuine vaults.
    /// @param contract_index Reader slot being written.
    /// @param range_start First slot of the Fluid T1 range.
    /// @param range_length Number of slots in the Fluid T1 range.
    /// @param data Payload to store, abi.encode(address vault, uint256 nft_id).
    /// @return True if the payload may be stored.
    function isVaultAllowed(
        ProtectorV3 protector,
        IFluidVaultResolver fluid_vault_resolver,
        uint8 contract_index,
        uint8 range_start,
        uint8 range_length,
        bytes calldata data
    ) external view returns (bool) {
        if (address(fluid_vault_resolver) == address(0)) return false;
        if (data.length != 64) return false;

        (address vault, uint256 nftId) = abi.decode(data, (address, uint256));
        if (vault == address(0)) return false;
        if (nftId != 0) {
            try fluid_vault_resolver.positionByNftId(nftId) returns (
                UserPosition memory position, VaultEntireData memory vault_data
            ) {
                if (position.owner != address(protector)) return false;
                if (vault_data.vault != vault) return false;
            } catch {
                return false;
            }
            if (!_noDuplicateNftId(protector, contract_index, range_start, range_length, nftId)) return false;
        }

        bool vault_found;
        try fluid_vault_resolver.getAllVaultsAddresses() returns (address[] memory vault_addresses) {
            for (uint256 i; i < vault_addresses.length; i++) {
                if (vault_addresses[i] == vault) {
                    vault_found = true;
                    break;
                }
            }
        } catch {
            return false;
        }

        try fluid_vault_resolver.getVaultEntireData(vault) returns (VaultEntireData memory vault_data) {
            if (vault_data.isSmartCol || vault_data.isSmartDebt) return false;
            address supply_token = _resolveNative(protector, vault_data.constantVariables.supplyToken.token0);
            address borrow_token = _resolveNative(protector, vault_data.constantVariables.borrowToken.token0);
            if (!_isAccountedToken(protector, supply_token) || !_isAccountedToken(protector, borrow_token)) {
                return false;
            }
        } catch {
            return false;
        }

        return vault_found;
    }

    /// @notice True if no other slot of the range is bound to the same NFT id.
    /// @dev Two slots with the same NFT would report the same position twice. Several unbound slots of one vault are
    ///      allowed: the check runs only for a non-zero NFT id.
    /// @param protector Protector storing the payload.
    /// @param currentIndex Reader slot being written, skipped in the comparison.
    /// @param rangeStart First slot of the Fluid T1 range.
    /// @param rangeLength Number of slots in the Fluid T1 range.
    /// @param nftId NFT id to bind.
    /// @return True if the NFT id is not bound elsewhere in the range.
    function _noDuplicateNftId(
        ProtectorV3 protector,
        uint8 currentIndex,
        uint8 rangeStart,
        uint8 rangeLength,
        uint256 nftId
    ) internal view returns (bool) {
        for (uint8 slot = rangeStart; slot < rangeStart + rangeLength; slot++) {
            if (slot == currentIndex) continue;
            bytes memory existing = protector.reader_data(IProtocolReaderV2(address(this)), slot);
            if (existing.length != 64) continue;
            (, uint256 otherSlotNftId) = abi.decode(existing, (address, uint256));
            if (otherSlotNftId == nftId) return false;
        }
        return true;
    }

    /// @notice Maps Fluid's native placeholder to the Protector's wrapped native token (NATIVE_INDEX); other tokens
    ///         pass through.
    /// @param protector Protector whose wrapped native token is used.
    /// @param token_address Token address from the vault config.
    /// @return Token address used for accounting.
    function _resolveNative(ProtectorV3 protector, address token_address) internal view returns (address) {
        if (token_address == NATIVE_TOKEN_ADDRESS) {
            return address(protector.getToken(protector.NATIVE_INDEX()).token);
        }
        return token_address;
    }

    /// @notice Checks that the token is visible to balance accounting.
    /// @param protector Protector whose basket and aux registry are checked.
    /// @param token Token to check.
    /// @return found True if the token is a non-synthetic basket token or an active non-synthetic aux registry token.
    function _isAccountedToken(ProtectorV3 protector, address token) internal view returns (bool found) {
        if (token == address(0)) return false;
        (IERC20Extended[] memory _basket,,) = protector.getTokensInfo(false, false, true);
        (found,) = findPriceSlot(protector, _basket, IERC20Extended(token));
    }
}
