// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

/// @notice Personal deployer of one strategy: deploys its Protector with CREATE, so the Protector address depends
///         only on this deployer's address and nonce.
/// @dev The strategy's Protector is the first contract this deployer creates (nonce 1). The same deployer, at the same
///      address on every chain through Create2Deployer, therefore gives the strategy the same address on every
///      chain; CCTP migration relies on it. One deployer serves one strategy: a second strategy deployed by the same
///      deployer would get the address of the first strategy on another chain. OWNER is treated as the pilot's key.
///      It is fixed at construction and cannot be changed.
contract CreateDeployer {
    /// @notice Owner is the zero address.
    error InvalidOwner();
    /// @notice Caller is not the owner.
    error UnauthorizedCaller(address caller);

    /// @notice Emitted for every contract deployed.
    /// @param deployed Address of the new contract.
    event Deployed(address indexed deployed);

    /// @notice The only address allowed to deploy through this contract.
    address public immutable OWNER;

    /// @param initial_owner Owner, must not be zero.
    constructor(address initial_owner) {
        if (initial_owner == address(0)) revert InvalidOwner();
        OWNER = initial_owner;
    }

    /// @notice Reverts with UnauthorizedCaller unless the caller is OWNER.
    modifier onlyOwner() {
        if (msg.sender != OWNER) revert UnauthorizedCaller(msg.sender);
        _;
    }

    /// @notice Deploys initCode with CREATE at this deployer's next nonce.
    /// @dev Reverts with CREATE_DEPLOY_FAILED if the creation fails; the constructor's revert reason is not passed on.
    /// @param initCode Creation code with ABI-encoded constructor arguments.
    /// @return deployed Address of the new contract.
    function deploy(bytes memory initCode) external onlyOwner returns (address deployed) {
        assembly {
            deployed := create(0, add(initCode, 0x20), mload(initCode))
        }
        require(deployed != address(0), "CREATE_DEPLOY_FAILED");
        emit Deployed(deployed);
    }
}
