// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.0;

import {Vm} from "forge-std/Vm.sol";

/// @notice Stand-in for the Arbitrum ArbSys precompile at 0x64: a Foundry fork has no code there.
/// @dev Fluid Liquidity reads arbBlockNumber on Arbitrum. The stub answers with the fork's block number.
contract ArbSysStub {
    function arbBlockNumber() external view returns (uint256) {
        return block.number;
    }
}

/// @notice Puts ArbSysStub at the ArbSys address of the selected fork.
library ArbSysFork {
    address internal constant ARB_SYS = address(100);

    function stub(Vm vm) internal {
        vm.etch(ARB_SYS, type(ArbSysStub).runtimeCode);
    }
}
