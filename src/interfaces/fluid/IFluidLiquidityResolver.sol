// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

/// @notice Read functions of the Fluid vault resolver.
interface IFluidLiquidityResolver {
    function positionsNftIdOfUser(address _user) external view returns (uint256[] memory);

    function positionByNftId(uint256 nftId_)
        external
        view
        returns (UserPosition memory userPosition_, VaultEntireData memory vaultData_);
}

// For a T1 position, the reader uses supply and borrow as the current token balances of the NFT.
struct UserPosition {
    uint256 nftId;
    address owner;
    bool isLiquidated;
    bool isSupplyPosition;
    int256 tick;
    uint256 tickId;
    uint256 beforeSupply;
    uint256 beforeBorrow;
    uint256 beforeDustBorrow;
    uint256 supply;
    uint256 borrow;
    uint256 dustBorrow;
}

// The second result of positionByNftId is also the complete return value of getVaultEntireData.
struct VaultEntireData {
    address vault;
    bool isSmartCol;
    bool isSmartDebt;
    ConstantViews constantVariables;
    Configs configs;
    ExchangePricesAndRates exchangePricesAndRates;
    TotalSupplyAndBorrow totalSupplyAndBorrow;
    LimitsAndAvailability limitsAndAvailability;
    VaultState vaultState;
    UserSupplyData liquidityUserSupplyData;
    UserBorrowData liquidityUserBorrowData;
}

// Vault endpoints, token pairs and storage keys for the collateral and debt sides.
struct ConstantViews {
    address liquidity;
    address factory;
    address operateImplementation;
    address adminImplementation;
    address secondaryImplementation;
    address deployer;
    address supply;
    address borrow;
    Tokens supplyToken;
    Tokens borrowToken;
    uint256 vaultId;
    uint256 vaultType;
    bytes32 supplyExchangePriceSlot;
    bytes32 borrowExchangePriceSlot;
    bytes32 userSupplySlot;
    bytes32 userBorrowSlot;
}

// A T1 vault uses token0 on each side. A DEX pair also uses token1.
struct Tokens {
    address token0;
    address token1;
}

// The T1 health check uses borrowFee, liquidationThreshold and the liquidation oracle price.
struct Configs {
    uint16 supplyRateMagnifier;
    uint16 borrowRateMagnifier;
    uint16 collateralFactor;
    uint16 liquidationThreshold;
    uint16 liquidationMaxLimit;
    uint16 withdrawalGap;
    uint16 liquidationPenalty;
    uint16 borrowFee;
    address oracle;
    uint256 oraclePriceOperate;
    uint256 oraclePriceLiquidate;
    address rebalancer;
    uint256 lastUpdateTimestamp;
}

// Vault exchange prices convert raw position limits to token units at a scale of 1e12.
struct ExchangePricesAndRates {
    uint256 lastStoredLiquiditySupplyExchangePrice;
    uint256 lastStoredLiquidityBorrowExchangePrice;
    uint256 lastStoredVaultSupplyExchangePrice;
    uint256 lastStoredVaultBorrowExchangePrice;
    uint256 liquiditySupplyExchangePrice;
    uint256 liquidityBorrowExchangePrice;
    uint256 vaultSupplyExchangePrice;
    uint256 vaultBorrowExchangePrice;
    uint256 supplyRateLiquidity;
    uint256 borrowRateLiquidity;
    int256 supplyRateVault;
    int256 borrowRateVault;
    int256 rewardsOrFeeRateSupply;
    int256 rewardsOrFeeRateBorrow;
}

// Vault totals, the corresponding balances at the funding source and amounts absorbed by the vault.
struct TotalSupplyAndBorrow {
    uint256 totalSupplyVault;
    uint256 totalBorrowVault;
    uint256 totalSupplyLiquidityOrDex;
    uint256 totalBorrowLiquidityOrDex;
    uint256 absorbedSupply;
    uint256 absorbedBorrow;
}

// The resolver reports both the room under each limit and the amount available now.
struct LimitsAndAvailability {
    uint256 withdrawLimit;
    uint256 withdrawableUntilLimit;
    uint256 withdrawable;
    uint256 borrowLimit;
    uint256 borrowableUntilLimit;
    uint256 borrowable;
    uint256 borrowLimitUtilization;
    uint256 minimumBorrowing;
}

// Aggregate position counts and balances followed by the active liquidation branch.
struct VaultState {
    uint256 totalPositions;
    int256 topTick;
    uint256 currentBranch;
    uint256 totalBranch;
    uint256 totalBorrow;
    uint256 totalSupply;
    CurrentBranchState currentBranchState;
}

// Liquidation state of one branch and its link to the base branch.
struct CurrentBranchState {
    uint256 status;
    int256 minimaTick;
    uint256 debtFactor;
    uint256 partials;
    uint256 debtLiquidity;
    uint256 baseBranchId;
    int256 baseBranchMinima;
}

// Collateral held for the vault and the schedule for adjusting its withdrawal limit.
struct UserSupplyData {
    bool modeWithInterest;
    uint256 supply;
    uint256 withdrawalLimit;
    uint256 lastUpdateTimestamp;
    uint256 expandPercent;
    uint256 expandDuration;
    uint256 baseWithdrawalLimit;
    uint256 withdrawableUntilLimit;
    uint256 withdrawable;
    uint256 decayEndTimestamp;
    uint256 decayAmount;
}

// Debt attributed to the vault and the remaining capacity under its borrowing limits.
struct UserBorrowData {
    bool modeWithInterest;
    uint256 borrow;
    uint256 borrowLimit;
    uint256 lastUpdateTimestamp;
    uint256 expandPercent;
    uint256 expandDuration;
    uint256 baseBorrowLimit;
    uint256 maxBorrowLimit;
    uint256 borrowableUntilLimit;
    uint256 borrowable;
    uint256 borrowLimitUtilization;
}
