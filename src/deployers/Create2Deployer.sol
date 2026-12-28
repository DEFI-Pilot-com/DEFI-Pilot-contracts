// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.0;

/// @notice Shared CREATE2 factory that deploys personal CreateDeployer contracts at the same address on every chain.
/// @dev Anyone may call it. The address of a CreateDeployer depends on the salt and the initCode, and the initCode
///      includes the owner, so a caller cannot take an address that belongs to another owner's deployer. The addresses
///      match only if this factory has the same address on every chain.
contract Create2Deployer {
    /// @notice Deploys initCode with CREATE2.
    /// @dev Reverts with CREATE2_DEPLOY_FAILED if the creation fails or the address is already taken.
    /// @param salt CREATE2 salt.
    /// @param initCode Creation code with ABI-encoded constructor arguments.
    /// @return deployed Address of the new contract.
    function deploy(bytes32 salt, bytes memory initCode) external returns (address deployed) {
        assembly {
            deployed := create2(0, add(initCode, 0x20), mload(initCode), salt)
        }
        require(deployed != address(0), "CREATE2_DEPLOY_FAILED");
    }
}