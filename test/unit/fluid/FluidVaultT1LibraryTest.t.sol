// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType, ProtectorV3, ProtocolAction} from "../../../src/ProtectorV3.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {
    IFluidLiquidityResolver,
    UserPosition,
    VaultEntireData
} from "../../../src/interfaces/fluid/IFluidLiquidityResolver.sol";
import {IFluidVaultResolver} from "../../../src/interfaces/fluid/IFluidVaultResolver.sol";
import {ProdReader2} from "../../../src/protocolReaders/ProdReader2.sol";
import {FluidVaultT1Library} from "../../../src/protocolReaders/fluidVaultT1Library.sol";
import {FluidFTokenLibrary} from "../../../src/protocolReaders/fluidFTokenLibrary.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {FluidForkTestBase} from "./FluidForkTestBase.sol";

interface IFluidVaultT1 {
    function operate(uint256 nftId, int256 newCol, int256 newDebt, address to)
        external
        payable
        returns (uint256, int256, int256);
}

interface IFluidVaultT1Liquidate {
    function liquidate(uint256 debtAmt, uint256 colPerUnitDebt, address to, bool absorb)
        external
        payable
        returns (uint256 actualDebtAmt, uint256 actualColAmt);
}

interface IFluidOracle {
    function getExchangeRate() external view returns (uint256);
    function getExchangeRateOperate() external view returns (uint256);
    function getExchangeRateLiquidate() external view returns (uint256);
    function getExchangeRateOperateWrite() external returns (uint256);
    function getExchangeRateLiquidateWrite() external returns (uint256);
}

/// @notice FluidVaultT1Library through ProdReader2 on Arbitrum. Vaults (collateral / debt): wstETH / USDC (slot 177),
///         ETH / USDC (slot 178), wstETH / ETH (slot 179) and ETH / USDT0 (slot 180); wstETH is aux 0, USDT0 aux 1,
///         native ETH is accounted as the basket WETH.
contract FluidVaultT1LibraryTest is FluidForkTestBase {
    address internal constant T1_WSTETH_USDC = 0xA0F83Fc5885cEBc0420ce7C7b139Adc80c4F4D91;
    address internal constant T1_ETH_USDC = 0xeAbBfca72F8a8bf14C4ac59e69ECB2eB69F0811C;
    address internal constant T1_WSTETH_ETH = 0x1c2bB46f36561bc4F05A94BD50916496aa501078;
    address internal constant T1_ETH_USDT0 = 0xbEC491FeF7B4f666b270F9D5E5C3f443cBf20991;
    address internal constant T1_WEETH_USDC = 0x4045720a33193b4Fe66c94DFbc8D37B0b4D9B469;
    address internal constant T2_SMART_COLLATERAL = 0x3996464c0fCCa8183e13ea5E5e74375e2c8744Dd;

    uint8 internal constant WSTETH_USDC_SLOT = 177;
    uint8 internal constant ETH_USDC_SLOT = 178;
    uint8 internal constant WSTETH_ETH_SLOT = 179;
    uint8 internal constant ETH_USDT0_SLOT = 180;
    uint8 internal constant FREE_SLOT = 181;

    bytes4 internal constant OPERATE = IFluidVaultT1.operate.selector;
    /// @dev action_balance_rounding_limit of the Arbitrum deployment config (0.1%): the rounding the owner accepts
    ///      inside actions; Fluid itself rounds against the position by a few units (vaultT1/coreModule/main.sol).
    uint256 internal constant ROUNDING_LIMIT = 1e15;

    IFluidVaultResolver internal resolver;

    function setUp() public override {
        super.setUp();
        resolver = IFluidVaultResolver(addresses.fluidVaultResolver);
    }

    function test_CheckReaderData_UnboundSlotOfAccountedVaultAccepted() external {
        _writeSlot(WSTETH_USDC_SLOT, abi.encode(T1_WSTETH_USDC, uint256(0)));
        _writeSlot(FREE_SLOT, abi.encode(T1_WSTETH_USDC, uint256(0)));

        assertEq(
            protector.reader_data(reader, FREE_SLOT), abi.encode(T1_WSTETH_USDC, uint256(0)), "several unbound slots"
        );
        assertTrue(
            reader.checkReaderData(protector, ETH_USDC_SLOT, abi.encode(T1_ETH_USDC, uint256(0))), "native collateral"
        );
        assertTrue(
            reader.checkReaderData(protector, WSTETH_ETH_SLOT, abi.encode(T1_WSTETH_ETH, uint256(0))), "native debt"
        );
    }

    function test_CheckReaderData_ProtectorPositionBound() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);

        assertEq(protector.reader_data(reader, WSTETH_USDC_SLOT), abi.encode(T1_WSTETH_USDC, nft));
        (UserPosition memory position,) = resolver.positionByNftId(nft);
        assertEq(position.owner, address(protector));
    }

    function test_CheckReaderData_ForeignOrMisplacedPositionRefused() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);
        uint256 strangerNft = _strangerPosition(T1_WSTETH_USDC);

        assertFalse(
            reader.checkReaderData(protector, FREE_SLOT, abi.encode(T1_WSTETH_USDC, strangerNft)), "not the Protector's"
        );
        assertFalse(reader.checkReaderData(protector, FREE_SLOT, abi.encode(T1_ETH_USDC, nft)), "another vault");
        assertFalse(
            reader.checkReaderData(protector, FREE_SLOT, abi.encode(T1_WSTETH_USDC, nft)), "bound in another slot"
        );
        assertTrue(
            reader.checkReaderData(protector, WSTETH_USDC_SLOT, abi.encode(T1_WSTETH_USDC, nft)),
            "rebinding its own slot"
        );
    }

    function test_CheckReaderData_UnlistedOrSmartVaultRefused() external view {
        assertFalse(
            reader.checkReaderData(protector, FREE_SLOT, abi.encode(T2_SMART_COLLATERAL, uint256(0))),
            "smart collateral"
        );
        assertFalse(reader.checkReaderData(protector, FREE_SLOT, abi.encode(STRANGER, uint256(0))), "not a vault");
        assertFalse(reader.checkReaderData(protector, FREE_SLOT, abi.encode(USDC, uint256(0))), "a token");
    }

    function test_CheckReaderData_VaultWithUnaccountedTokenRefused() external view {
        assertFalse(reader.checkReaderData(protector, FREE_SLOT, abi.encode(T1_WEETH_USDC, uint256(0))));
    }

    function test_CheckReaderData_VaultWithoutTokenRefused() external {
        VaultEntireData memory vaultData = resolver.getVaultEntireData(T1_WSTETH_USDC);
        vaultData.constantVariables.borrowToken.token0 = address(0);
        vm.mockCall(
            address(resolver),
            abi.encodeCall(IFluidVaultResolver.getVaultEntireData, (T1_WSTETH_USDC)),
            abi.encode(vaultData)
        );

        assertFalse(reader.checkReaderData(protector, FREE_SLOT, abi.encode(T1_WSTETH_USDC, uint256(0))));
    }

    function test_CheckReaderData_MalformedPayloadRefused() external view {
        assertFalse(reader.checkReaderData(protector, FREE_SLOT, abi.encode(T1_WSTETH_USDC)));
        assertFalse(reader.checkReaderData(protector, FREE_SLOT, abi.encode(T1_WSTETH_USDC, uint256(0), uint256(0))));
        assertFalse(reader.checkReaderData(protector, FREE_SLOT, abi.encode(address(0), uint256(0))));
    }

    function test_CheckReaderData_ResolverMissingOrFailingRefused() external {
        ProdReader2 readerWithoutFluid = _deployReader(address(0), address(0));
        assertFalse(
            readerWithoutFluid.checkReaderData(protector, FREE_SLOT, abi.encode(T1_WSTETH_USDC, uint256(0))),
            "no resolver"
        );

        vm.mockCall(
            address(resolver),
            abi.encodeCall(IFluidVaultResolver.getAllVaultsAddresses, ()),
            abi.encode(new address[](0))
        );
        assertFalse(reader.checkReaderData(protector, FREE_SLOT, abi.encode(T1_WSTETH_USDC, uint256(0))), "not listed");

        vm.mockCallRevert(address(resolver), abi.encodeCall(IFluidVaultResolver.getAllVaultsAddresses, ()), "");
        assertFalse(
            reader.checkReaderData(protector, FREE_SLOT, abi.encode(T1_WSTETH_USDC, uint256(0))), "list reverts"
        );

        vm.clearMockedCalls();
        vm.mockCallRevert(
            address(resolver), abi.encodeCall(IFluidVaultResolver.getVaultEntireData, (T1_WSTETH_USDC)), ""
        );
        assertFalse(
            reader.checkReaderData(protector, FREE_SLOT, abi.encode(T1_WSTETH_USDC, uint256(0))), "vault data reverts"
        );

        vm.mockCallRevert(
            address(resolver), abi.encodeWithSelector(IFluidLiquidityResolver.positionByNftId.selector), ""
        );
        assertFalse(
            reader.checkReaderData(protector, FREE_SLOT, abi.encode(T1_WSTETH_USDC, uint256(1))), "position reverts"
        );
    }

    function test_GetActionTypeBySelector_OperateGoesToCalldataCheck() external {
        _writeSlot(WSTETH_USDC_SLOT, abi.encode(T1_WSTETH_USDC, uint256(0)));

        (ActionType actionType, address callee, address receiver) =
            reader.getActionTypeBySelector(protector, WSTETH_USDC_SLOT, OPERATE);

        assertEq(uint8(actionType), uint8(ActionType.CALLDATA_VERIFICATION_NEEDED));
        assertEq(callee, T1_WSTETH_USDC);
        assertEq(receiver, T1_WSTETH_USDC);
    }

    function test_GetActionTypeBySelector_OtherVaultFunctionsAndEmptySlotRefused() external {
        _writeSlot(WSTETH_USDC_SLOT, abi.encode(T1_WSTETH_USDC, uint256(0)));
        bytes4[3] memory selectors = [
            bytes4(keccak256("liquidate(uint256,uint256,uint256,address,bool)")),
            bytes4(keccak256("absorb()")),
            bytes4(keccak256("rebalance()"))
        ];
        for (uint256 i; i < selectors.length; i++) {
            (ActionType actionType, address callee,) =
                reader.getActionTypeBySelector(protector, WSTETH_USDC_SLOT, selectors[i]);
            assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
            assertEq(callee, address(0));
        }

        _writeSlot(FREE_SLOT, hex"00");
        (ActionType emptySlot,,) = reader.getActionTypeBySelector(protector, FREE_SLOT, OPERATE);
        assertEq(uint8(emptySlot), uint8(ActionType.NOT_ALLOWED), "activated without data");

        _mockSlot(FREE_SLOT, abi.encode(address(0), uint256(0)));
        (ActionType zeroVault,,) = reader.getActionTypeBySelector(protector, FREE_SLOT, OPERATE);
        assertEq(uint8(zeroVault), uint8(ActionType.NOT_ALLOWED), "zero vault");
    }

    function test_GetActionTypeByCalldata_OpeningAndOwnPositionAllowed() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);

        _assertType(
            WSTETH_USDC_SLOT,
            _operateData(0, 1 ether, 0, address(protector)),
            ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT,
            T1_WSTETH_USDC,
            T1_WSTETH_USDC
        );
        _assertType(
            WSTETH_USDC_SLOT,
            _operateData(nft, -1 ether, 0, address(protector)),
            ActionType.ALLOWED_WITH_BALANCE_ROUNDING,
            T1_WSTETH_USDC,
            T1_WSTETH_USDC
        );
        _assertType(
            WSTETH_USDC_SLOT,
            _operateData(nft, 0, 100e6, address(protector)),
            ActionType.ALLOWED_WITH_BALANCE_ROUNDING,
            T1_WSTETH_USDC,
            T1_WSTETH_USDC
        );
    }

    function test_GetActionTypeByCalldata_FundsToAnotherAddressRefused() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);

        _assertType(
            WSTETH_USDC_SLOT, _operateData(nft, -1 ether, 0, STRANGER), ActionType.NOT_ALLOWED, address(0), address(0)
        );
        _assertType(
            WSTETH_USDC_SLOT, _operateData(nft, 0, 100e6, address(0)), ActionType.NOT_ALLOWED, address(0), address(0)
        );
        _assertType(
            WSTETH_USDC_SLOT, _operateData(0, 1 ether, 100e6, STRANGER), ActionType.NOT_ALLOWED, address(0), address(0)
        );
    }

    function test_GetActionTypeByCalldata_PositionOtherThanTheSlotsRefused() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);
        uint256 strangerNft = _strangerPosition(T1_WSTETH_USDC);
        _writeSlot(FREE_SLOT, abi.encode(T1_WSTETH_USDC, uint256(0)));

        _assertType(
            WSTETH_USDC_SLOT,
            _operateData(strangerNft, 0, 100e6, address(protector)),
            ActionType.NOT_ALLOWED,
            address(0),
            address(0)
        );
        _assertType(
            FREE_SLOT,
            _operateData(nft, -1 ether, 0, address(protector)),
            ActionType.NOT_ALLOWED,
            address(0),
            address(0)
        );
    }

    function test_GetActionTypeByCalldata_PositionThatLeftTheProtectorOrVaultRefused() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);
        (UserPosition memory position, VaultEntireData memory vaultData) = resolver.positionByNftId(nft);

        position.owner = STRANGER;
        vm.mockCall(
            address(resolver),
            abi.encodeCall(IFluidLiquidityResolver.positionByNftId, (nft)),
            abi.encode(position, vaultData)
        );
        _assertType(
            WSTETH_USDC_SLOT,
            _operateData(nft, -1 ether, 0, address(protector)),
            ActionType.NOT_ALLOWED,
            address(0),
            address(0)
        );

        position.owner = address(protector);
        vaultData.vault = T1_ETH_USDC;
        vm.mockCall(
            address(resolver),
            abi.encodeCall(IFluidLiquidityResolver.positionByNftId, (nft)),
            abi.encode(position, vaultData)
        );
        _assertType(
            WSTETH_USDC_SLOT,
            _operateData(nft, -1 ether, 0, address(protector)),
            ActionType.NOT_ALLOWED,
            address(0),
            address(0)
        );
    }

    function test_GetActionTypeByCalldata_UnreadablePositionRefused() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);
        _mockOracleRevert(T1_WSTETH_USDC);

        _assertType(
            WSTETH_USDC_SLOT,
            _operateData(nft, 0, 100e6, address(protector)),
            ActionType.NOT_ALLOWED,
            address(0),
            address(0)
        );
        _assertType(
            WSTETH_USDC_SLOT,
            _operateData(nft, -1e12, 0, address(protector)),
            ActionType.NOT_ALLOWED,
            address(0),
            address(0)
        );
    }

    function test_GetActionTypeByCalldata_OtherFunctionsAndEmptySlotRefused() external {
        _writeSlot(WSTETH_USDC_SLOT, abi.encode(T1_WSTETH_USDC, uint256(0)));
        _assertType(
            WSTETH_USDC_SLOT,
            abi.encodeWithSignature(
                "liquidate(uint256,uint256,uint256,address,bool)", 1, 0, 0, address(protector), false
            ),
            ActionType.NOT_ALLOWED,
            address(0),
            address(0)
        );

        _writeSlot(FREE_SLOT, hex"00");
        _assertType(
            FREE_SLOT, _operateData(0, 1 ether, 0, address(protector)), ActionType.NOT_ALLOWED, address(0), address(0)
        );

        _mockSlot(FREE_SLOT, abi.encode(address(0), uint256(0)));
        _assertType(
            FREE_SLOT, _operateData(0, 1 ether, 0, address(protector)), ActionType.NOT_ALLOWED, address(0), address(0)
        );
    }

    /// @dev NAV accepts the rounding of the resolver, so the report is the resolver's
    ///      supply and a full withdrawal pays it within Fluid's own rounding against the position.
    function test_GetTokenBalances_CollateralReportedAsTheResolverSupply() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);
        (UserPosition memory position,) = resolver.positionByNftId(nft);
        uint256 reported = _reported(WSTETH, false);
        assertEq(reported, position.supply, "the resolver's supply");
        assertApproxEqAbs(reported, 1 ether, 1e10, "collateral value");
        assertLe(reported, 1 ether, "rounding never favours the depositor");

        _perform(_operate(WSTETH_USDC_SLOT, nft, type(int256).min, 0, address(0), 0));

        uint256 withdrawn = IERC20Extended(WSTETH).balanceOf(address(protector));
        assertApproxEqRel(withdrawn, reported, ROUNDING_LIMIT, "the withdrawal pays the reported collateral");
        assertEq(_reportedCount(), 0, "an empty position reports nothing");
    }

    function test_PerformMultipleActions_AuxCollateralAddedToBoundPosition() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);
        uint256 reportedBefore = _reported(WSTETH, false);
        deal(WSTETH, address(protector), 1 ether);

        _perform(_operate(WSTETH_USDC_SLOT, nft, 1 ether, 0, WSTETH, 1 ether));

        assertApproxEqRel(_reported(WSTETH, false), reportedBefore + 1 ether, ROUNDING_LIMIT);
    }

    /// @dev NAV accepts the rounding of the resolver, so the report is the resolver's
    ///      borrow and a full payback takes it within Fluid's own rounding against the position.
    function test_GetTokenBalances_DebtReportedAsTheResolverBorrow() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);
        _perform(_operate(WSTETH_USDC_SLOT, nft, 0, 500e6, address(0), 0));
        assertApproxEqRel(_reported(USDC, true), 500e6, ROUNDING_LIMIT, "debt right after the borrow");

        vm.warp(block.timestamp + 30 days);
        (UserPosition memory position,) = resolver.positionByNftId(nft);
        uint256 reported = _reported(USDC, true);
        assertEq(reported, position.borrow, "the resolver's borrow");
        assertGt(reported, 500e6, "borrow interest accrues");

        deal(USDC, address(protector), 600e6);
        _perform(_operate(WSTETH_USDC_SLOT, nft, 0, type(int256).min, USDC, type(uint256).max));

        uint256 paid = 600e6 - IERC20Extended(USDC).balanceOf(address(protector));
        assertApproxEqRel(paid, reported, ROUNDING_LIMIT, "payback takes the reported debt");
        assertEq(_reported(USDC, true), 0);
    }

    function test_GetTokenBalances_NativeCollateralReportedAsWeth() external {
        uint256 nft = _openPosition(ETH_USDC_SLOT, T1_ETH_USDC, address(0), 1 ether);
        uint256 reported = _reported(WETH, false);
        assertApproxEqAbs(reported, 1 ether, 1e10, "native collateral accounted as WETH");

        uint256 ethBefore = address(protector).balance;
        _perform(_operate(ETH_USDC_SLOT, nft, type(int256).min, 0, address(0), 0));
        assertApproxEqRel(
            address(protector).balance - ethBefore, reported, ROUNDING_LIMIT, "the withdrawal pays the reported ETH"
        );
    }

    /// @dev Native ETH is the basket token at NATIVE_INDEX (the chain's native wrapper), not the ETH
    ///      bridge at WETH_INDEX. Pointing each index in turn at USDC shows which one the reader follows.
    function test_GetTokenBalances_NativeCollateralFollowsNativeIndex() external {
        _openPosition(ETH_USDC_SLOT, T1_ETH_USDC, address(0), 1 ether);
        (IERC20Extended[] memory tokens,,) = protector.getTokensInfo(false, false, false);
        uint8 usdcIndex;
        for (uint8 i; i < tokens.length; i++) {
            if (address(tokens[i]) == USDC) usdcIndex = i;
        }

        vm.mockCall(address(protector), abi.encodeWithSignature("WETH_INDEX()"), abi.encode(usdcIndex));
        assertApproxEqAbs(_reported(WETH, false), 1 ether, 1e10, "the ETH bridge index does not move native");

        vm.mockCall(address(protector), abi.encodeWithSignature("NATIVE_INDEX()"), abi.encode(usdcIndex));
        assertEq(_reported(WETH, false), 0, "native follows NATIVE_INDEX");
        assertApproxEqAbs(_reported(USDC, false), 1 ether, 1e10, "reported under the native index token");
    }

    function test_GetTokenBalances_NativeDebtReportedAsWeth() external {
        uint256 nft = _openPosition(WSTETH_ETH_SLOT, T1_WSTETH_ETH, WSTETH, 1 ether);
        int256 navBefore = protector.getMainTokenTotalBalance();

        _perform(_operate(WSTETH_ETH_SLOT, nft, 0, 0.3 ether, address(0), 0));

        assertApproxEqRel(_reported(WETH, true), 0.3 ether, ROUNDING_LIMIT, "native debt accounted as WETH");
        assertApproxEqRel(
            protector.getMainTokenTotalBalance(), navBefore, ROUNDING_LIMIT, "borrowed ETH offsets the debt"
        );
    }

    function test_GetTokenBalances_LiquidatedPositionReportedAsWhatRemains() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);
        VaultEntireData memory vaultData = resolver.getVaultEntireData(T1_WSTETH_USDC);
        uint256 debt =
            1 ether * vaultData.configs.oraclePriceOperate / 1e27 * (vaultData.configs.collateralFactor - 100) / 1e4;
        _perform(_operate(WSTETH_USDC_SLOT, nft, 0, int256(debt), address(0), 0));

        // the collateral price falls so the position sits between the liquidation threshold and the max limit
        uint256 targetRatio =
            (uint256(vaultData.configs.liquidationThreshold) + vaultData.configs.liquidationMaxLimit) / 2;
        _mockOracleRate(vaultData.configs.oracle, debt * 1e27 * 1e4 / (1 ether * targetRatio));
        deal(USDC, STRANGER, 100_000_000e6);
        vm.startPrank(STRANGER);
        IERC20Extended(USDC).approve(T1_WSTETH_USDC, type(uint256).max);
        IFluidVaultT1Liquidate(T1_WSTETH_USDC).liquidate(100_000_000e6, 0, STRANGER, true);
        vm.stopPrank();

        (UserPosition memory position,) = resolver.positionByNftId(nft);
        assertTrue(position.isLiquidated, "the position was liquidated");
        uint256 reportedCollateral = _reported(WSTETH, false);
        uint256 reportedDebt = _reported(USDC, true);
        assertEq(reportedDebt, position.borrow, "the resolver's borrow after the liquidation");
        assertEq(reportedCollateral, position.supply, "the resolver's supply after the liquidation");
        assertLt(reportedDebt, debt, "liquidation repaid part of the debt");
        assertLt(reportedCollateral, 1 ether, "and took part of the collateral");

        deal(USDC, address(protector), debt);
        _perform(_operate(WSTETH_USDC_SLOT, nft, 0, type(int256).min, USDC, type(uint256).max));
        _perform(_operate(WSTETH_USDC_SLOT, nft, type(int256).min, 0, address(0), 0));

        assertApproxEqRel(
            debt - IERC20Extended(USDC).balanceOf(address(protector)),
            reportedDebt,
            ROUNDING_LIMIT,
            "payback takes the reported debt"
        );
        assertApproxEqRel(
            IERC20Extended(WSTETH).balanceOf(address(protector)),
            reportedCollateral,
            ROUNDING_LIMIT,
            "withdrawal pays the reported collateral"
        );
    }

    function test_GetTokenBalances_UnboundSlotReportsNothing() external {
        _writeSlot(WSTETH_USDC_SLOT, abi.encode(T1_WSTETH_USDC, uint256(0)));

        assertEq(_reportedCount(), 0);
    }

    function test_GetTokenBalances_PositionThatLeftTheProtectorOrVaultReportsNothing() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);
        (UserPosition memory position, VaultEntireData memory vaultData) = resolver.positionByNftId(nft);

        position.owner = STRANGER;
        vm.mockCall(
            address(resolver),
            abi.encodeCall(IFluidLiquidityResolver.positionByNftId, (nft)),
            abi.encode(position, vaultData)
        );
        assertEq(_reportedCount(), 0, "owned by someone else");

        position.owner = address(protector);
        vaultData.vault = T1_ETH_USDC;
        vm.mockCall(
            address(resolver),
            abi.encodeCall(IFluidLiquidityResolver.positionByNftId, (nft)),
            abi.encode(position, vaultData)
        );
        assertEq(_reportedCount(), 0, "in another vault");
    }

    function test_GetTokenBalances_DebtWithoutCollateralReportsTheDebt() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);
        (UserPosition memory position, VaultEntireData memory vaultData) = resolver.positionByNftId(nft);
        position.supply = 0;
        position.borrow = 100e6;
        vm.mockCall(
            address(resolver),
            abi.encodeCall(IFluidLiquidityResolver.positionByNftId, (nft)),
            abi.encode(position, vaultData)
        );

        assertEq(_reported(USDC, true), 100e6);
        assertEq(_reported(WSTETH, false), 0);
    }

    function test_GetTokenBalances_SmartVaultPositionReverts() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);
        (UserPosition memory position, VaultEntireData memory vaultData) = resolver.positionByNftId(nft);
        vaultData.isSmartCol = true;
        vm.mockCall(
            address(resolver),
            abi.encodeCall(IFluidLiquidityResolver.positionByNftId, (nft)),
            abi.encode(position, vaultData)
        );

        vm.expectRevert(bytes("FLT1: vault type"));
        protector.getMainTokenTotalBalance();

        vaultData.isSmartCol = false;
        vaultData.isSmartDebt = true;
        vm.mockCall(
            address(resolver),
            abi.encodeCall(IFluidLiquidityResolver.positionByNftId, (nft)),
            abi.encode(position, vaultData)
        );

        vm.expectRevert(bytes("FLT1: vault type"));
        protector.getMainTokenTotalBalance();
    }

    function test_GetTokenBalances_MalformedSlotReverts() external {
        _writeSlot(FREE_SLOT, hex"00");
        bytes32 flags = bytes32(uint256(1) << FREE_SLOT);

        _mockSlot(FREE_SLOT, abi.encode(T1_WSTETH_USDC));
        vm.expectRevert(bytes("FLT1: data"));
        reader.getTokenBalances(protector, flags);

        _mockSlot(FREE_SLOT, abi.encode(address(0), uint256(1)));
        vm.expectRevert(bytes("FLT1: vault"));
        reader.getTokenBalances(protector, flags);
    }

    function test_GetTokenBalances_VaultOracleFailureRevertsNav() external {
        _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);
        _mockOracleRevert(T1_WSTETH_USDC);

        vm.expectRevert(bytes("oracle down"));
        protector.getMainTokenTotalBalance();
    }

    function test_GetMainTokenTotalBalance_OutsiderCollateralOnlyRaisesNav() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);
        int256 navBefore = protector.getMainTokenTotalBalance();
        uint256 reportedBefore = _reported(WSTETH, false);

        deal(WSTETH, STRANGER, 0.01 ether);
        vm.startPrank(STRANGER);
        IERC20Extended(WSTETH).approve(T1_WSTETH_USDC, 0.01 ether);
        IFluidVaultT1(T1_WSTETH_USDC).operate(nft, 0.01 ether, 0, STRANGER);
        vm.stopPrank();

        assertApproxEqAbs(_reported(WSTETH, false), reportedBefore + 0.01 ether, 1e10);
        assertGt(protector.getMainTokenTotalBalance(), navBefore);
    }

    function test_PerformMultipleActions_OpeningWithBorrowWithoutDonationRefused() external {
        _writeSlot(WSTETH_USDC_SLOT, abi.encode(T1_WSTETH_USDC, uint256(0)));
        deal(WSTETH, address(protector), 1 ether);

        vm.prank(PILOT);
        vm.expectRevert(bytes("E_56"));
        protector.performMultipleActions(
            _single(_operate(WSTETH_USDC_SLOT, 0, 1 ether, 1_000e6, WSTETH, 1 ether)), new bytes(0)
        );
    }

    function test_PerformMultipleActions_DroppingCollateralAuxUnderLivePositionRefused() external {
        _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);

        vm.prank(PILOT);
        vm.expectRevert(bytes("E_55"));
        protector.performMultipleActions(
            _single(_activate(auxReaderIndex, WSTETH_AUX_INDEX, new bytes(0))), new bytes(0)
        );
    }

    /// @dev Accepted risk: the borrowed USDC enters
    ///      NAV while the debt against the unaccounted collateral does not.
    function test_GetTokenBalances_BorrowAgainstUnaccountedCollateralLeavesTheDebtOut() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 0.01 ether);
        _perform(_operate(WSTETH_USDC_SLOT, nft, type(int256).min, 0, address(0), 0));
        // the pilot has sold the withdrawn wstETH, so the aux slot is dropped while the position is empty
        deal(WSTETH, address(protector), 0);
        _perform(_activate(auxReaderIndex, WSTETH_AUX_INDEX, new bytes(0)));

        deal(WSTETH, address(protector), 10 ether);
        _perform(_operate(WSTETH_USDC_SLOT, nft, 10 ether, 0, WSTETH, 10 ether));
        _perform(_operate(WSTETH_USDC_SLOT, nft, 0, 10_000e6, address(0), 0));

        (UserPosition memory position,) = resolver.positionByNftId(nft);
        assertApproxEqRel(position.borrow, 10_000e6, ROUNDING_LIMIT, "the debt is owed");
        assertEq(_reported(USDC, true), 0, "the USDC debt is not reported");
    }

    /// @dev Accepted, see accepted-findings.md, "An emergency action may leave the NAV incomplete":
    ///      dropping the collateral leg in an emergency drops the accounted debt leg with it.
    function test_GetTokenBalances_DebtDroppedWithCollateralAuxInEmergency() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);
        _perform(_operate(WSTETH_USDC_SLOT, nft, 0, 500e6, address(0), 0));

        _performEmergency(_activate(auxReaderIndex, WSTETH_AUX_INDEX, new bytes(0)));

        (UserPosition memory position,) = resolver.positionByNftId(nft);
        assertGt(position.borrow, 0, "the debt is still owed");
        assertEq(_reported(USDC, true), 0, "the USDC debt is dropped with the position");
    }

    /// @dev Accepted, see accepted-findings.md, "An emergency action may leave the NAV incomplete":
    ///      once the USDT0 aux slot is dropped in an emergency the whole position, ETH collateral and USDT0 debt,
    ///      leaves NAV.
    function test_GetMainTokenTotalBalance_PositionLeavesNavAfterEmergencyDebtAuxRemoval() external {
        uint256 nft = _openPosition(ETH_USDT0_SLOT, T1_ETH_USDT0, address(0), 1 ether);
        _perform(_operate(ETH_USDT0_SLOT, nft, 0, 500e6, address(0), 0));
        assertApproxEqRel(
            _reported(USDT0, true), 500e6, ROUNDING_LIMIT, "the USDT0 debt is reported while USDT0 is accounted"
        );

        _performEmergency(_activate(auxReaderIndex, USDT0_AUX_INDEX, new bytes(0)));

        assertEq(_reported(USDT0, true), 0, "the USDT0 debt is not reported");
        assertEq(_reported(WETH, false), 0, "nor is the ETH collateral");
        protector.getMainTokenTotalBalance();
    }

    /// @dev HF of a T1 position after an operate, by Fluid's definition: collateral x liquidation price (debt per
    ///      collateral, 1e27) x liquidation threshold (1e4) / debt, all in token units; exchange prices cancel out. The
    ///      projected debt includes a one-tick buffer (0.15 %) and two debt token units.
    function test_HF_BorrowOnCollateralOnlyPositionIncludesOneTickBuffer() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);
        uint256 lt = _hfPrice(4000e15);

        _assertType(
            WSTETH_USDC_SLOT,
            _operateData(nft, 0, int256(_debtAtHf(1 ether, 4000e15, lt, 1.052e18)), address(protector)),
            ActionType.ALLOWED_WITH_BALANCE_ROUNDING,
            T1_WSTETH_USDC,
            T1_WSTETH_USDC
        );
        _assertRefused(
            WSTETH_USDC_SLOT,
            _operateData(nft, 0, int256(_debtAtHf(1 ether, 4000e15, lt, 1.051e18)), address(protector))
        );
    }

    function test_HF_OpeningWithBorrowCheckedOnTheNewCollateral() external {
        _writeSlot(WSTETH_USDC_SLOT, abi.encode(T1_WSTETH_USDC, uint256(0)));
        uint256 lt = _hfPrice(4000e15);

        _assertType(
            WSTETH_USDC_SLOT,
            _operateData(0, 1 ether, int256(_debtAtHf(1 ether, 4000e15, lt, 1.052e18)), address(protector)),
            ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT,
            T1_WSTETH_USDC,
            T1_WSTETH_USDC
        );
        _assertRefused(
            WSTETH_USDC_SLOT,
            _operateData(0, 1 ether, int256(_debtAtHf(1 ether, 4000e15, lt, 1.051e18)), address(protector))
        );
    }

    function test_HF_WithdrawalUnderDebtIncludesOneTickBuffer() external {
        (uint256 nft, UserPosition memory position) = _borrowedPosition(1000e6);
        uint256 lt = _hfPrice(4000e15);

        uint256 keep1052 = _collateralAtHf(position.borrow, 4000e15, lt, 1.052e18);
        uint256 keep1051 = _collateralAtHf(position.borrow, 4000e15, lt, 1.051e18);
        _assertType(
            WSTETH_USDC_SLOT,
            _operateData(nft, -int256(position.supply - keep1052), 0, address(protector)),
            ActionType.ALLOWED_WITH_BALANCE_ROUNDING,
            T1_WSTETH_USDC,
            T1_WSTETH_USDC
        );
        _assertRefused(WSTETH_USDC_SLOT, _operateData(nft, -int256(position.supply - keep1051), 0, address(protector)));
        _assertRefused(WSTETH_USDC_SLOT, _operateData(nft, type(int256).min, 0, address(protector)));
        _assertRefused(WSTETH_USDC_SLOT, _operateData(nft, -int256(position.supply) - 1e12, 0, address(protector)));
    }

    /// @dev At HF 1.03 a repayment of 1 % with a withdrawal of 0.5 % lowers the debt-to-collateral ratio, so the
    ///      step is allowed although HF stays below 1.05. The reverse mix and a withdrawal alone raise the ratio.
    function test_HF_RepayAndWithdrawBelow105RequiresNonIncreasingDebtRatio() external {
        (uint256 nft, UserPosition memory position) = _borrowedPosition(1000e6);
        _hfPrice(_priceAtHf(position.supply, position.borrow, 1.03e18));

        _assertType(
            WSTETH_USDC_SLOT,
            _operateData(nft, -int256(position.supply / 200), -int256(position.borrow / 100), address(protector)),
            ActionType.ALLOWED_WITH_BALANCE_ROUNDING,
            T1_WSTETH_USDC,
            T1_WSTETH_USDC
        );
        _assertRefused(
            WSTETH_USDC_SLOT,
            _operateData(nft, -int256(position.supply / 100), -int256(position.borrow / 200), address(protector))
        );
        _assertRefused(WSTETH_USDC_SLOT, _operateData(nft, -int256(position.supply / 200), 0, address(protector)));
        _assertRefused(WSTETH_USDC_SLOT, _operateData(nft, -int256(position.supply / 200), -1, address(protector)));
    }

    function test_HF_FullRepaymentWithFullWithdrawalAllowedAndOverRepaymentRefused() external {
        (uint256 nft, UserPosition memory position) = _borrowedPosition(1000e6);
        _hfPrice(_priceAtHf(position.supply, position.borrow, 1.01e18));

        _assertType(
            WSTETH_USDC_SLOT,
            _operateData(nft, type(int256).min, type(int256).min, address(protector)),
            ActionType.ALLOWED_WITH_BALANCE_ROUNDING,
            T1_WSTETH_USDC,
            T1_WSTETH_USDC
        );
        _assertRefused(WSTETH_USDC_SLOT, _operateData(nft, -1, -int256(position.borrow * 2), address(protector)));
    }

    /// @dev Pure repayment or deposit needs no price: it passes with the oracle down, once the NFT is the
    ///      Protector's in this vault by the factory and the resolver.
    function test_HF_RecoveryWithoutOracleChecksOwnerAndVault() external {
        (uint256 nft,) = _borrowedPosition(1000e6);
        _mockOracleRevert(T1_WSTETH_USDC);

        _assertType(
            WSTETH_USDC_SLOT,
            _operateData(nft, 0, -1e6, address(protector)),
            ActionType.ALLOWED_WITH_BALANCE_ROUNDING,
            T1_WSTETH_USDC,
            T1_WSTETH_USDC
        );
        _assertType(
            WSTETH_USDC_SLOT,
            _operateData(nft, 1e12, 0, address(protector)),
            ActionType.ALLOWED_WITH_BALANCE_ROUNDING,
            T1_WSTETH_USDC,
            T1_WSTETH_USDC
        );

        address factory = resolver.FACTORY();
        vm.mockCall(factory, abi.encodeWithSignature("ownerOf(uint256)", nft), abi.encode(STRANGER));
        _assertRefused(WSTETH_USDC_SLOT, _operateData(nft, 0, -1e6, address(protector)));
        vm.clearMockedCalls();

        vm.mockCall(
            address(resolver), abi.encodeCall(IFluidVaultResolver.vaultByNftId, (nft)), abi.encode(T1_WSTETH_ETH)
        );
        _assertRefused(WSTETH_USDC_SLOT, _operateData(nft, 0, -1e6, address(protector)));
    }

    /// @dev A 2 % borrow fee is added to the debt: the borrow at HF 1.06 before the fee lands at 1.039.
    function test_HF_BorrowFeeAddedToTheDebt() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);
        uint256 lt = _hfPrice(4000e15);
        (UserPosition memory position, VaultEntireData memory vaultData) = resolver.positionByNftId(nft);
        vaultData.configs.borrowFee = 200;
        vm.mockCall(
            address(resolver),
            abi.encodeCall(IFluidLiquidityResolver.positionByNftId, (nft)),
            abi.encode(position, vaultData)
        );

        _assertRefused(
            WSTETH_USDC_SLOT, _operateData(nft, 0, int256(_debtAtHf(1 ether, 4000e15, lt, 1.06e18)), address(protector))
        );
        _assertType(
            WSTETH_USDC_SLOT,
            _operateData(nft, 0, int256(_debtAtHf(1 ether, 4000e15, lt, 1.08e18)), address(protector)),
            ActionType.ALLOWED_WITH_BALANCE_ROUNDING,
            T1_WSTETH_USDC,
            T1_WSTETH_USDC
        );
    }

    function test_HF_LiquidatedPositionUsesRemainingSupplyAndBorrow() external {
        (uint256 nft, UserPosition memory position) = _borrowedPosition(1000e6);
        VaultEntireData memory vaultData = resolver.getVaultEntireData(T1_WSTETH_USDC);
        position.isLiquidated = true;
        position.beforeSupply = position.supply;
        position.beforeBorrow = position.borrow;
        position.supply = 0.5 ether;
        position.borrow = 500e6;
        vaultData.configs.oraclePriceLiquidate = 2000e15;
        vaultData.configs.liquidationThreshold = 8000;
        vm.mockCall(
            address(resolver),
            abi.encodeCall(IFluidLiquidityResolver.positionByNftId, (nft)),
            abi.encode(position, vaultData)
        );

        _assertType(
            WSTETH_USDC_SLOT,
            _operateData(nft, -0.15 ether, 0, address(protector)),
            ActionType.ALLOWED_WITH_BALANCE_ROUNDING,
            T1_WSTETH_USDC,
            T1_WSTETH_USDC
        );
        _assertRefused(WSTETH_USDC_SLOT, _operateData(nft, -0.2 ether, 0, address(protector)));

        position.supply = 0;
        position.borrow = 0;
        vm.mockCall(
            address(resolver),
            abi.encodeCall(IFluidLiquidityResolver.positionByNftId, (nft)),
            abi.encode(position, vaultData)
        );
        _assertRefused(WSTETH_USDC_SLOT, _operateData(nft, 0, 1e6, address(protector)));
    }

    function test_HF_SmallCollateralBorrowIncludesOneTickBuffer() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 0.01 ether);
        uint256 lt = _hfPrice(4000e15);

        _assertType(
            WSTETH_USDC_SLOT,
            _operateData(nft, 0, int256(_debtAtHf(0.01 ether, 4000e15, lt, 1.052e18)), address(protector)),
            ActionType.ALLOWED_WITH_BALANCE_ROUNDING,
            T1_WSTETH_USDC,
            T1_WSTETH_USDC
        );
        _assertRefused(
            WSTETH_USDC_SLOT,
            _operateData(nft, 0, int256(_debtAtHf(0.01 ether, 4000e15, lt, 1.051e18)), address(protector))
        );
    }

    /// @dev Fluid keeps collateral and debt of a position under 2^128 raw units (Vault__UserCollateralDebtExceed).
    function test_HF_RawPositionLimitsAreConvertedToTokens() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);
        (UserPosition memory position, VaultEntireData memory vaultData) = resolver.positionByNftId(nft);
        vaultData.exchangePricesAndRates.vaultSupplyExchangePrice = 2e12;
        vaultData.exchangePricesAndRates.vaultBorrowExchangePrice = 1.5e12;
        vaultData.configs.liquidationThreshold = 10_000;
        vaultData.configs.oraclePriceLiquidate = 1e27;
        vaultData.configs.borrowFee = 1;
        vm.mockCall(
            address(resolver),
            abi.encodeCall(IFluidLiquidityResolver.positionByNftId, (nft)),
            abi.encode(position, vaultData)
        );

        int256 deposit = int256(uint256(type(uint128).max) * 2 - position.supply);
        int256 borrow = int256(uint256(type(uint128).max) * 3 / 2 * 10_000 / 10_001);
        _assertType(
            WSTETH_USDC_SLOT,
            _operateData(nft, deposit, borrow, address(protector)),
            ActionType.ALLOWED_WITH_BALANCE_ROUNDING,
            T1_WSTETH_USDC,
            T1_WSTETH_USDC
        );
        _assertRefused(WSTETH_USDC_SLOT, _operateData(nft, deposit + 1, borrow, address(protector)));
        _assertRefused(WSTETH_USDC_SLOT, _operateData(nft, deposit, borrow + 1, address(protector)));
    }

    function test_HF_WithdrawalRoundsUpAndDebtBufferRoundsUp() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);
        (UserPosition memory position, VaultEntireData memory vaultData) = resolver.positionByNftId(nft);
        position.supply = 2_000_000;
        position.borrow = 1_000_001;
        position.isSupplyPosition = false;
        vaultData.configs.liquidationThreshold = 10_000;
        vaultData.configs.oraclePriceLiquidate = 1e27;
        vm.mockCall(
            address(resolver),
            abi.encodeCall(IFluidLiquidityResolver.positionByNftId, (nft)),
            abi.encode(position, vaultData)
        );

        _assertType(
            WSTETH_USDC_SLOT,
            _operateData(nft, -948_419, 0, address(protector)),
            ActionType.ALLOWED_WITH_BALANCE_ROUNDING,
            T1_WSTETH_USDC,
            T1_WSTETH_USDC
        );
        _assertRefused(WSTETH_USDC_SLOT, _operateData(nft, -948_420, 0, address(protector)));
    }

    function test_HF_RepayAndWithdrawAtEqualRatioBelow105() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);
        (UserPosition memory position, VaultEntireData memory vaultData) = resolver.positionByNftId(nft);
        position.supply = 2_000_000;
        position.borrow = 1_000_000;
        position.isSupplyPosition = false;
        vaultData.configs.oraclePriceLiquidate = 0.5e27;
        vaultData.configs.liquidationThreshold = 10_000;
        vm.mockCall(
            address(resolver),
            abi.encodeCall(IFluidLiquidityResolver.positionByNftId, (nft)),
            abi.encode(position, vaultData)
        );

        _assertType(
            WSTETH_USDC_SLOT,
            _operateData(nft, -199_999, -100_001, address(protector)),
            ActionType.ALLOWED_WITH_BALANCE_ROUNDING,
            T1_WSTETH_USDC,
            T1_WSTETH_USDC
        );
        _assertRefused(WSTETH_USDC_SLOT, _operateData(nft, -199_999, -100_000, address(protector)));
        _assertRefused(WSTETH_USDC_SLOT, _operateData(nft, -200_000, -100_001, address(protector)));
    }

    function test_HF_WithdrawalWithZeroProjectedDebtSkipsHealthCheck() external {
        (uint256 nft, UserPosition memory position) = _borrowedPosition(1000e6);
        _hfPrice(_priceAtHf(position.supply, position.borrow, 0.5e18));

        _assertType(
            WSTETH_USDC_SLOT,
            _operateData(nft, type(int256).min, -int256(position.borrow + 1), address(protector)),
            ActionType.ALLOWED_WITH_BALANCE_ROUNDING,
            T1_WSTETH_USDC,
            T1_WSTETH_USDC
        );
        _assertRefused(
            WSTETH_USDC_SLOT,
            _operateData(nft, -int256(position.supply / 2), -int256(position.borrow / 4), address(protector))
        );
    }

    function test_HF_DebtFreePositionMayWithdrawAllCollateral() external {
        uint256 nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);
        _assertType(
            WSTETH_USDC_SLOT,
            _operateData(nft, type(int256).min, 0, address(protector)),
            ActionType.ALLOWED_WITH_BALANCE_ROUNDING,
            T1_WSTETH_USDC,
            T1_WSTETH_USDC
        );
    }

    /// @dev The reader cuts calldata shorter than a selector before routing; the T1 and fToken libraries refuse it on
    ///      their own too.
    function test_GetActionTypeByCalldata_CalldataShorterThanASelectorRefusedByTheLibraries() external view {
        (ActionType vaultType,,) =
            FluidVaultT1Library.getActionTypeByCalldata(protector, resolver, hex"690d83", WSTETH_USDC_SLOT);
        assertEq(uint8(vaultType), uint8(ActionType.NOT_ALLOWED));
        (ActionType fTokenType,,) = FluidFTokenLibrary.getActionTypeByCalldata(protector, hex"6e553f", 161);
        assertEq(uint8(fTokenType), uint8(ActionType.NOT_ALLOWED));
    }

    /// @dev Mocks the vault oracle at `price` (debt per collateral, 1e27) and returns the liquidation threshold.
    function _hfPrice(uint256 price) internal returns (uint256 lt) {
        VaultEntireData memory vaultData = resolver.getVaultEntireData(T1_WSTETH_USDC);
        _mockOracleRate(vaultData.configs.oracle, price);
        lt = vaultData.configs.liquidationThreshold;
    }

    function _debtAtHf(uint256 collateral, uint256 price, uint256 lt, uint256 hf) internal pure returns (uint256) {
        return Math.mulDiv(collateral * price, lt * 1e18, hf * 1e31);
    }

    function _collateralAtHf(uint256 debt, uint256 price, uint256 lt, uint256 hf) internal pure returns (uint256) {
        return Math.mulDiv(debt * hf, 1e13, price * lt);
    }

    function _priceAtHf(uint256 collateral, uint256 debt, uint256 hf) internal view returns (uint256) {
        uint256 lt = resolver.getVaultEntireData(T1_WSTETH_USDC).configs.liquidationThreshold;
        return Math.mulDiv(debt * hf, 1e13, collateral * lt);
    }

    /// @dev 1 wstETH of collateral with `debt` USDC borrowed at the live oracle.
    function _borrowedPosition(uint256 debt) internal returns (uint256 nft, UserPosition memory position) {
        nft = _openPosition(WSTETH_USDC_SLOT, T1_WSTETH_USDC, WSTETH, 1 ether);
        _perform(_operate(WSTETH_USDC_SLOT, nft, 0, int256(debt), address(0), 0));
        (position,) = resolver.positionByNftId(nft);
    }

    /// @dev Opens a position through an unbound slot with a donation that covers the collateral leaving the
    ///      accounting, then binds the minted NFT to the slot. collateral zero means native ETH.
    function _openPosition(uint8 slot, address vault, address collateral, uint256 amount)
        internal
        returns (uint256 nft)
    {
        _writeSlot(slot, abi.encode(vault, uint256(0)));

        int256 navWithout = protector.getMainTokenTotalBalance();
        if (collateral == address(0)) deal(address(protector), address(protector).balance + amount);
        else deal(collateral, address(protector), IERC20Extended(collateral).balanceOf(address(protector)) + amount);
        uint256 donation = uint256(protector.getMainTokenTotalBalance() - navWithout);

        ProtocolAction memory open = _operate(slot, 0, int256(amount), 0, collateral, amount);
        open.donation_mt_amount = donation;
        deal(WETH, PILOT, donation);
        vm.prank(PILOT);
        IERC20Extended(WETH).approve(address(protector), donation);
        _perform(open);

        uint256[] memory nfts = resolver.positionsNftIdOfUser(address(protector));
        for (uint256 i; i < nfts.length; i++) {
            (, VaultEntireData memory vaultData) = resolver.positionByNftId(nfts[i]);
            if (vaultData.vault == vault && nfts[i] > nft) nft = nfts[i];
        }
        _writeSlot(slot, abi.encode(vault, nft));
    }

    function _strangerPosition(address vault) internal returns (uint256 nft) {
        deal(WSTETH, STRANGER, 0.01 ether);
        vm.startPrank(STRANGER);
        IERC20Extended(WSTETH).approve(vault, 0.01 ether);
        (nft,,) = IFluidVaultT1(vault).operate(0, 0.01 ether, 0, STRANGER);
        vm.stopPrank();
    }

    /// @dev approvedToken zero with a positive newCol sends native ETH.
    function _operate(
        uint8 slot,
        uint256 nft,
        int256 newCol,
        int256 newDebt,
        address approvedToken,
        uint256 approvedAmount
    ) internal view returns (ProtocolAction memory action) {
        action = _action(slot, _operateData(nft, newCol, newDebt, address(protector)), approvedToken, approvedAmount);
        if (approvedToken == address(0) && newCol > 0) action.native_value = uint256(newCol);
    }

    function _operateData(uint256 nft, int256 newCol, int256 newDebt, address to) internal pure returns (bytes memory) {
        return abi.encodeCall(IFluidVaultT1.operate, (nft, newCol, newDebt, to));
    }

    function _mockOracleRevert(address vault) internal {
        address oracle = resolver.getVaultEntireData(vault).configs.oracle;
        vm.mockCallRevert(oracle, abi.encodeCall(IFluidOracle.getExchangeRate, ()), "oracle down");
        vm.mockCallRevert(oracle, abi.encodeCall(IFluidOracle.getExchangeRateOperate, ()), "oracle down");
        vm.mockCallRevert(oracle, abi.encodeCall(IFluidOracle.getExchangeRateLiquidate, ()), "oracle down");
    }

    function _mockOracleRate(address oracle, uint256 rate) internal {
        vm.mockCall(oracle, abi.encodeCall(IFluidOracle.getExchangeRate, ()), abi.encode(rate));
        vm.mockCall(oracle, abi.encodeCall(IFluidOracle.getExchangeRateOperate, ()), abi.encode(rate));
        vm.mockCall(oracle, abi.encodeCall(IFluidOracle.getExchangeRateLiquidate, ()), abi.encode(rate));
        vm.mockCall(oracle, abi.encodeCall(IFluidOracle.getExchangeRateOperateWrite, ()), abi.encode(rate));
        vm.mockCall(oracle, abi.encodeCall(IFluidOracle.getExchangeRateLiquidateWrite, ()), abi.encode(rate));
    }
}
