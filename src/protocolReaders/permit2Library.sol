// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType} from "../ProtectorV3.sol";

/// @notice Reader for Permit2.approve. Calldata verification is intentionally not performed: the Permit2 allowance
///         persists, also across a replacement of the pilot or the platform, but for a standard token spending it
///         needs an ERC20 allowance from the Protector to Permit2, which ProtectorV3 grants only inside an action and
///         resets to zero right after it. Inside such an action a spender approved earlier can pull the approved
///         tokens if its code runs in that call; the loss is bounded by the balance check only for accounted tokens
///         in a regular batch. A token with a built-in allowance to Permit2 can be pulled at any time.
library Permit2Library {
    /// @notice Permit2 approve(token, spender, amount, expiration).
    bytes4 internal constant APPROVE = bytes4(keccak256("approve(address,address,uint160,uint48)"));

    /// @notice Allows Permit2 approve; anything else is NOT_ALLOWED.
    /// @param selector First 4 bytes of the action calldata.
    /// @param permit2 Permit2 instance.
    /// @return ALLOWED_WITHOUT_BALANCE_DECREASE for approve, NOT_ALLOWED otherwise.
    /// @return Callee, Permit2; zero when not allowed.
    /// @return Approval receiver, Permit2; zero when not allowed.
    function getActionTypeBySelector(bytes4 selector, address permit2)
        internal
        pure
        returns (ActionType, address, address)
    {
        if (selector == APPROVE) {
            // No calldata verification: see library-level NatSpec. For a standard token the ERC20 allowance to Permit2
            // does not outlive the action; tokens with a built-in Permit2 allowance are the exception.
            return (ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE, permit2, permit2);
        }
        return (ActionType.NOT_ALLOWED, address(0), address(0));
    }
}
