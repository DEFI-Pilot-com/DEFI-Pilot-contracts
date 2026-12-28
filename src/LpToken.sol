// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

/// @notice Non-transferable LP share contract of a strategy, not an ERC-20. Amounts are in main token decimals.
/// @dev The Protector deploys the contract and adjusts supply on entry, exit, fee charging and CCTP migration.
///      There is no transfer, approve, decimals, name or symbol, and no Transfer event: holders are found from
///      Minted and Burned. Transfers are not possible because HWM fees are tracked per holder in the Protector:
///      a moved balance would leave its high water mark behind and let fees be skipped.
///      CCTP migration copies LP and HWM amounts as numbers. They keep their meaning only if the destination
///      Protector has the same main token with the same decimals.
contract LpToken {
    /// @notice Caller is not the Protector.
    error UnauthorizedCaller(address caller);
    /// @notice Account is the zero address.
    error InvalidAccount();
    /// @notice Burn amount exceeds the holder's balance.
    error InsufficientBalance(address account, uint256 balance, uint256 amount);

    /// @notice Emitted when LP is issued to an account.
    /// @param account Receiver of the LP.
    /// @param amount LP issued, in main token decimals.
    event Minted(address indexed account, uint256 amount);
    /// @notice Emitted when LP of an account is burned.
    /// @param account Holder whose LP is burned.
    /// @param amount LP burned, in main token decimals.
    event Burned(address indexed account, uint256 amount);

    /// @notice Protector that deployed this contract, the only caller of mint and burnFrom.
    address private immutable PROTECTOR;
    /// @notice LP balance of each holder, in main token decimals.
    mapping(address account => uint256 balance) public balanceOf;
    /// @notice Total LP supply, in main token decimals.
    uint256 public totalSupply;

    /// @notice Records the deployer, the Protector, as the only caller of mint and burnFrom.
    constructor() {
        PROTECTOR = msg.sender;
    }

    /// @notice Reverts with UnauthorizedCaller unless the caller is the Protector.
    modifier onlyProtector() {
        if (msg.sender != PROTECTOR) revert UnauthorizedCaller(msg.sender);
        _;
    }

    /// @notice Issues LP to a user on entry and on CCTP migration, or to pilot and platform as fees.
    /// @param to Receiver of the new LP.
    /// @param amount LP amount, in main token decimals.
    function mint(address to, uint256 amount) external onlyProtector {
        if (to == address(0)) revert InvalidAccount();
        totalSupply += amount;
        balanceOf[to] += amount;
        emit Minted(to, amount);
    }

    /// @notice Burns LP of a user on exit, on HWM fee charging and on CCTP migration.
    /// @dev The Protector burns shares according to its own accounting.
    /// @param account Holder whose LP is burned.
    /// @param amount LP amount, in main token decimals.
    function burnFrom(address account, uint256 amount) external onlyProtector {
        if (account == address(0)) revert InvalidAccount();
        uint256 balance = balanceOf[account];
        if (balance < amount) revert InsufficientBalance(account, balance, amount);
        balanceOf[account] = balance - amount;
        totalSupply -= amount;
        emit Burned(account, amount);
    }
}
