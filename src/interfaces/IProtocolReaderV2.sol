// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtectorV3, ActionType} from "../ProtectorV3.sol";
import {IERC20Extended} from "../interfaces/IERC20Extended.sol";

/// @title IProtocolReaderV2
/// @notice Interface for DeFi protocol readers
/// @dev Implemented by each protocol reader to standardize retrieval of balance data
interface IProtocolReaderV2 {
    /// @notice Returns the Protector's positions as token amounts. Do not include basket tokens the Protector holds
    ///         itself: it counts them.
    /// @dev Called by the Protector only while at least one slot of this reader is active.
    /// @param protector The protector contract.
    /// @param flags Activation flags of this reader's slots on the Protector: bit N set means contract_index N is active.
    /// @return tokens Token addresses the reader accounts for; each address appears once per sign.
    /// @return amounts Magnitudes aligned with `tokens`. Unsigned on purpose: a signed amount could net a debt against
    ///         an asset and hide it. Debt is a positive amount marked in `is_debt`.
    /// @return is_debt Aligned with `tokens`: true marks the entry as gross debt in that token. Asset and debt of
    ///         the same token are reported as separate entries, so the Protector sees the gross figure, not a net.
    function getTokenBalances(ProtectorV3 protector, bytes32 flags)
        external view returns (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory is_debt);

    /// @notice Validates reader_data the Protector is about to store for a contract index of this reader.
    /// @dev The third argument is the data without the leading contract index byte. Called for any non-empty data
    ///      except the single 0x00 byte; for the Protector's AUX_READER also for 0x00. False makes the write revert
    ///      with E_43.
    /// @param protector Protector storing the data.
    /// @param contract_index Contract index the data is stored under.
    /// @return True if the data may be stored.
    function checkReaderData(ProtectorV3 protector, uint8 contract_index, bytes calldata)
        external view returns (bool);

    /// @notice Checks whether an action is permitted for the protocol based on its selector
    /// @dev CALLDATA_VERIFICATION_NEEDED makes the Protector call getActionTypeByCalldata; NOT_ALLOWED makes the action
    ///      revert with E_41.
    /// @param protector Protector executing the action.
    /// @param contract_index Contract index of the action.
    /// @param selector Function selector
    /// @return The type of permitted action
    /// @return Address of protocol contract to call
    /// @return Address of protocol contract to approve erc20 transfers
    function getActionTypeBySelector(ProtectorV3 protector, uint8 contract_index, bytes4 selector)
        external view returns (ActionType, address, address);

    /// @notice Checks whether an action is permitted for the protocol based on calldata
    /// @dev Called only after getActionTypeBySelector returned CALLDATA_VERIFICATION_NEEDED. data is the calldata after
    ///      relative amount substitution. NOT_ALLOWED or CALLDATA_VERIFICATION_NEEDED makes the action revert with E_41.
    /// @param protector Protector executing the action.
    /// @param contract_index Contract index of the action.
    /// @param data Function calldata
    /// @return The type of permitted action
    /// @return Address of protocol contract to call
    /// @return Address of protocol contract to approve erc20 transfers
    function getActionTypeByCalldata(ProtectorV3 protector, uint8 contract_index, bytes calldata data)
        external view returns (ActionType, address, address);

    /// @notice Human-readable description of the reader for external interfaces, such as its contract index map.
    /// @return Description lines.
    function getLibraryInfo() external view returns (string[] memory);
}
