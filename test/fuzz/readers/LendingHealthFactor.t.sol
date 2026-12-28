// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {Config, ProtectorV3, ActionType, ProtocolAction} from "../../../src/ProtectorV3.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {maintenanceReader} from "../../../src/protocolReaders/maintenanceReader.sol";
import {ConfirmationSignatures} from "../../helpers/ConfirmationSignatures.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IAavePool} from "../../../src/interfaces/aave/IAavePool.sol";
import {IAavePoolAddressesProvider} from "../../../src/interfaces/aave/IAavePoolAddressesProvider.sol";
import {IAaveOracle} from "../../../src/interfaces/aave/IAaveOracle.sol";
import {IAaveDataProvider} from "../../../src/interfaces/aave/IAaveDataProvider.sol";
import {IComet} from "../../../src/interfaces/compound/IComet.sol";
import {AssetInfo} from "../../../src/interfaces/compound/IAssetList.sol";
import {IMorphoStaticTyping, IMorphoBase, MarketParams, Id} from "../../../src/interfaces/morpho/IMorphoMarket.sol";
import {IMorphoOracle} from "../../../src/interfaces/morpho/IMorphoOracle.sol";
import {UserPosition, VaultEntireData} from "../../../src/interfaces/fluid/IFluidLiquidityResolver.sol";
import {AaveFlashLoanTest} from "../../integration/scenarios/AaveFlashLoanTest.t.sol";
import {MorphoFlashLoanTest} from "../../integration/scenarios/MorphoFlashLoanTest.t.sol";
import {AaveTest} from "../../integration/AaveTest.t.sol";
import {CompoundTest} from "../../integration/CompoundTest.t.sol";
import {MorphoMarketTest} from "../../integration/MorphoMarketTest.t.sol";
import {FluidVaultT1Test} from "../../integration/FluidVaultT1Test.t.sol";

contract AaveHealthFactorForkTest is AaveTest {
    function test_HF_BorrowBoundary() external {
        this.test_PerformMultipleActions_AaveSupply();
        IAavePool pool = IAavePool(AAVE_POOL);
        (uint256 collateral,,, uint256 threshold,,) = pool.getUserAccountData(address(protector));
        IAaveOracle oracle = IAaveOracle(IAavePoolAddressesProvider(pool.ADDRESSES_PROVIDER()).getPriceOracle());
        uint256 max_debt = Math.mulDiv(collateral, threshold, 1e4) * 1e18 / 1.05e18;
        uint256 amount = max_debt * 1e6 / oracle.getAssetPrice(USDC);
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _aaveBorrow(USDC, amount + 10);
        vm.expectRevert(bytes("E_41"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        actions[0] = _aaveBorrow(USDC, amount - 10);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        (,,,,, uint256 hf) = pool.getUserAccountData(address(protector));
        assertGe(hf, 1.05e18);
        assertLt(hf, 1.05001e18);
    }

    function test_HF_WithdrawBoundaryAndRecovery() external {
        this.test_PerformMultipleActions_AaveBorrow();
        IAavePool pool = IAavePool(AAVE_POOL);
        IAaveOracle oracle = IAaveOracle(IAavePoolAddressesProvider(pool.ADDRESSES_PROVIDER()).getPriceOracle());
        (uint256 collateral, uint256 debt,, uint256 threshold,,) = pool.getUserAccountData(address(protector));
        uint256 keep = Math.mulDiv(debt, 1.050001e18, 1e18, Math.Rounding.Ceil) * 1e4 / threshold;
        uint256 withdraw_amount = (collateral - keep) * 1e18 / oracle.getAssetPrice(WETH);
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _aaveWithdraw(WETH, withdraw_amount + 1e13);
        vm.expectRevert(bytes("E_41"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        actions[0] = _aaveWithdraw(WETH, withdraw_amount);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        (,,,,, uint256 hf) = pool.getUserAccountData(address(protector));
        assertGe(hf, 1.05e18);
        uint256 price = oracle.getAssetPrice(WETH);
        vm.mockCall(address(oracle), abi.encodeCall(IAaveOracle.getAssetPrice, (WETH)), abi.encode(price * 99 / 100));
        actions[0] = _aaveBorrow(USDC, 1e6);
        vm.expectRevert(bytes("E_41"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        actions[0] = _aaveWithdraw(WETH, 1e10);
        vm.expectRevert(bytes("E_41"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        actions[0] = _aaveSupply(WETH, 1e12);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        actions[0] = _aaveRepay(USDC, 1e6);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        assertEq(IERC20Extended(USDC).allowance(address(protector), AAVE_POOL), 0);
    }

    function test_HF_EModeBorrowBoundary() external {
        this.test_PerformMultipleActions_AaveSupply();
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _aaveSetUserEMode(2);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        IAavePool pool = IAavePool(AAVE_POOL);
        assertEq(pool.getUserEMode(address(protector)), 2);
        (uint256 collateral,,, uint256 threshold,,) = pool.getUserAccountData(address(protector));
        IAaveOracle oracle = IAaveOracle(IAavePoolAddressesProvider(pool.ADDRESSES_PROVIDER()).getPriceOracle());
        uint256 amount = Math.mulDiv(collateral, threshold, 1e4) * 1e18 / 1.05e18 * 1e18 / oracle.getAssetPrice(WETH);
        actions[0] = _aaveBorrow(WETH, amount + 1e10);
        vm.expectRevert(bytes("E_41"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        actions[0] = _aaveBorrow(WETH, amount - 1e10);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        (,,,,, uint256 hf) = pool.getUserAccountData(address(protector));
        assertGe(hf, 1.05e18);
        actions[0] = _aaveWithdraw(WETH, 1e13);
        vm.expectRevert(bytes("E_41"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
    }

    function test_HF_LegacyEModeZeroPriceFallback() external {
        this.test_PerformMultipleActions_AaveSupply();
        IAavePool pool = IAavePool(AAVE_POOL);
        address source = makeAddr("legacy price source");
        IAaveOracle oracle = IAaveOracle(IAavePoolAddressesProvider(pool.ADDRESSES_PROVIDER()).getPriceOracle());
        vm.mockCall(AAVE_POOL, abi.encodeCall(IAavePool.getUserEMode, (address(protector))), abi.encode(uint256(1)));
        vm.mockCallRevert(AAVE_POOL, abi.encodeCall(IAavePool.getEModeCategoryCollateralConfig, (uint8(1))), bytes(""));
        IAavePool.EModeCategory memory category = IAavePool.EModeCategory(9700, 9800, 10100, source, "legacy");
        vm.mockCall(AAVE_POOL, abi.encodeCall(IAavePool.getEModeCategoryData, (uint8(1))), abi.encode(category));
        vm.mockCall(address(oracle), abi.encodeCall(IAaveOracle.getAssetPrice, (source)), abi.encode(uint256(0)));
        IAavePool.ReserveData memory reserve = pool.getReserveData(USDC);
        reserve.configuration = (reserve.configuration & ~(uint256(0xff) << 168)) | (uint256(1) << 168);
        vm.mockCall(AAVE_POOL, abi.encodeCall(IAavePool.getReserveData, (USDC)), abi.encode(reserve));
        (ActionType action_type,,) =
            reader.getActionTypeByCalldata(protector, AAVE_POOL_INDEX, _aaveBorrow(USDC, 1_000_000e6).data);
        assertEq(uint256(action_type), uint256(ActionType.NOT_ALLOWED));
    }

    function test_HF_NonCollateralWithdrawalBelowLimit() external {
        this.test_PerformMultipleActions_AaveBorrow();
        deal(USDC, address(protector), 200e6);
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _aaveSupply(USDC, 100e6);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        vm.prank(address(protector));
        (bool success,) =
            AAVE_POOL.call(abi.encodeWithSignature("setUserUseReserveAsCollateral(address,bool)", USDC, false));
        assertTrue(success);
        IAavePool pool = IAavePool(AAVE_POOL);
        IAaveOracle oracle = IAaveOracle(IAavePoolAddressesProvider(pool.ADDRESSES_PROVIDER()).getPriceOracle());
        vm.mockCall(address(oracle), abi.encodeCall(IAaveOracle.getAssetPrice, (WETH)), abi.encode(uint256(1)));
        (ActionType action_type,,) =
            reader.getActionTypeByCalldata(protector, AAVE_POOL_INDEX, _aaveWithdraw(USDC, type(uint256).max).data);
        assertEq(uint256(action_type), uint256(ActionType.ALLOWED_WITH_BALANCE_ROUNDING));
    }
}

contract CompoundHealthFactorForkTest is CompoundTest {
    function test_HF_UnusedCollateralFeedCannotBlockBorrowOrWithdrawal() external {
        this.test_PerformMultipleActions_CompoundBorrow();
        IComet comet = IComet(COMPOUND_COMET);
        uint256 mocked_feeds;
        for (uint8 i; i < comet.numAssets(); i++) {
            AssetInfo memory info = comet.getAssetInfo(i);
            if (comet.collateralBalanceOf(address(protector), info.asset) != 0) continue;
            vm.mockCallRevert(info.priceFeed, abi.encodeWithSignature("latestRoundData()"), bytes("unused feed"));
            mocked_feeds++;
        }
        assertGt(mocked_feeds, 0);
        uint256 initial_debt = comet.borrowBalanceOf(address(protector));
        uint256 initial_collateral = comet.collateralBalanceOf(address(protector), WETH);
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _cometWithdraw(COMPOUND_COMET_INDEX, USDC, 1e6);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        assertApproxEqAbs(comet.borrowBalanceOf(address(protector)), initial_debt + 1e6, 2);
        actions[0] = _cometWithdraw(COMPOUND_COMET_INDEX, WETH, 1e12);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        assertEq(comet.collateralBalanceOf(address(protector), WETH), initial_collateral - 1e12);
    }

    function test_HF_PrincipalRoundingCannotCrossBoundary() external {
        this.test_PerformMultipleActions_CompoundBorrow();
        address feed = makeAddr("rounding feed");
        IComet.TotalsBasic memory totals;
        totals.baseBorrowIndex = 1.5e15;
        totals.lastAccrualTime = uint40(block.timestamp);
        AssetInfo memory info = AssetInfo(0, WETH, feed, 1, 1e18, 1e18, 1e18, type(uint128).max);
        vm.mockCall(COMPOUND_COMET, abi.encodeCall(IComet.totalsBasic, ()), abi.encode(totals));
        vm.mockCall(
            COMPOUND_COMET, abi.encodeCall(IComet.borrowBalanceOf, (address(protector))), abi.encode(uint256(0))
        );
        vm.mockCall(COMPOUND_COMET, abi.encodeCall(IComet.balanceOf, (address(protector))), abi.encode(uint256(0)));
        vm.mockCall(COMPOUND_COMET, abi.encodeCall(IComet.numAssets, ()), abi.encode(uint8(1)));
        vm.mockCall(COMPOUND_COMET, abi.encodeCall(IComet.getAssetInfo, (uint8(0))), abi.encode(info));
        vm.mockCall(COMPOUND_COMET, abi.encodeCall(IComet.baseScale, ()), abi.encode(uint64(1)));
        vm.mockCall(COMPOUND_COMET, abi.encodeWithSelector(IComet.getPrice.selector), abi.encode(uint256(1)));
        vm.mockCall(
            COMPOUND_COMET,
            abi.encodeCall(IComet.collateralBalanceOf, (address(protector), WETH)),
            abi.encode(uint256(1_050_002))
        );
        (ActionType action_type,,) = reader.getActionTypeByCalldata(
            protector, COMPOUND_COMET_INDEX, _cometWithdraw(COMPOUND_COMET_INDEX, USDC, 1_000_001).data
        );
        assertEq(uint256(action_type), uint256(ActionType.NOT_ALLOWED));
    }

    function test_HF_BorrowAndWithdrawalBoundary() external {
        this.test_PerformMultipleActions_CompoundBorrow();
        IComet comet = IComet(COMPOUND_COMET);
        AssetInfo memory info;
        for (uint8 i; i < comet.numAssets(); i++) {
            AssetInfo memory current = comet.getAssetInfo(i);
            if (current.asset == WETH) info = current;
        }
        uint256 debt = comet.borrowBalanceOf(address(protector));
        uint256 debt_value =
            Math.mulDiv(debt, comet.getPrice(comet.baseTokenPriceFeed()), comet.baseScale(), Math.Rounding.Ceil);
        uint256 collateral = comet.collateralBalanceOf(address(protector), WETH);
        uint256 target_price = Math.mulDiv(debt_value, 1.050001e18, 1e18, Math.Rounding.Ceil) * info.scale * 1e18
            / collateral / info.liquidateCollateralFactor;
        vm.mockCall(COMPOUND_COMET, abi.encodeCall(IComet.getPrice, (info.priceFeed)), abi.encode(target_price));
        (ActionType action_type,,) = reader.getActionTypeByCalldata(
            protector, COMPOUND_COMET_INDEX, _cometWithdraw(COMPOUND_COMET_INDEX, USDC, 1).data
        );
        assertEq(uint256(action_type), uint256(ActionType.ALLOWED_WITH_BALANCE_ROUNDING));
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _cometWithdraw(COMPOUND_COMET_INDEX, USDC, 1000);
        vm.expectRevert(bytes("E_41"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        actions[0] = _cometWithdraw(COMPOUND_COMET_INDEX, WETH, 1e13);
        vm.expectRevert(bytes("E_41"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        vm.mockCall(
            COMPOUND_COMET, abi.encodeCall(IComet.getPrice, (info.priceFeed)), abi.encode(target_price * 99 / 100)
        );
        actions[0] = _cometWithdraw(COMPOUND_COMET_INDEX, USDC, 1);
        vm.expectRevert(bytes("E_41"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        actions[0] = _cometWithdraw(COMPOUND_COMET_INDEX, WETH, 1);
        vm.expectRevert(bytes("E_41"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        actions[0] = _cometSupply(COMPOUND_COMET_INDEX, USDC, 1e6);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        deal(WETH, address(protector), 1e12);
        actions[0] = _cometSupply(COMPOUND_COMET_INDEX, WETH, 1e12);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        assertLt(comet.borrowBalanceOf(address(protector)), debt);
        assertEq(IERC20Extended(USDC).allowance(address(protector), COMPOUND_COMET), 0);
    }
}

contract MorphoHealthFactorForkTest is MorphoMarketTest {
    function test_HF_ShareBorrowMatchesProtocolAssetRounding() external {
        this.test_PerformMultipleActions_MorphoMarketSupplyCollateral();
        MarketParams memory mp =
            MarketParams(USDC, WSTETH, MORPHO_MARKET_ORACLE_WSTETH_USDC, MORPHO_MARKET_IRM, MORPHO_MARKET_LLTV);
        Id id = Id.wrap(keccak256(abi.encode(mp)));
        IMorphoBase(MORPHO_BLUE).accrueInterest(mp);
        (,, uint128 borrowed_assets, uint128 borrowed_shares,,) = IMorphoStaticTyping(MORPHO_BLUE).market(id);
        uint256 shares = 1e12;
        assertGt(mulmod(shares, uint256(borrowed_assets) + 1, uint256(borrowed_shares) + 1e6), 0);
        uint256 expected_assets = Math.mulDiv(shares, uint256(borrowed_assets) + 1, uint256(borrowed_shares) + 1e6);
        assertGt(expected_assets, 0);
        uint256 wallet_before = IERC20Extended(USDC).balanceOf(address(protector));
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _morphoBorrow(MORPHO_MARKET_INDEX, USDC, WSTETH, mp.oracle, mp.irm, mp.lltv, 0);
        actions[0].data = abi.encodeWithSelector(IMorphoBase.borrow.selector,
            mp, uint256(0), shares, address(protector), address(protector));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        assertEq(IERC20Extended(USDC).balanceOf(address(protector)) - wallet_before, expected_assets);
        (, uint128 actual_shares,) = IMorphoStaticTyping(MORPHO_BLUE).position(id, address(protector));
        assertEq(actual_shares, shares);
    }

    function test_HF_BorrowBoundarySharesAndInterest() external {
        this.test_PerformMultipleActions_MorphoMarketSupplyCollateral();
        MarketParams memory mp =
            MarketParams(USDC, WSTETH, MORPHO_MARKET_ORACLE_WSTETH_USDC, MORPHO_MARKET_IRM, MORPHO_MARKET_LLTV);
        Id id = Id.wrap(keccak256(abi.encode(mp)));
        (,, uint128 collateral) = IMorphoStaticTyping(MORPHO_BLUE).position(id, address(protector));
        uint256 maximum =
            Math.mulDiv(Math.mulDiv(collateral, IMorphoOracle(mp.oracle).price(), 1e36), mp.lltv, 1e18) * 1e18 / 1.05e18;
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _morphoBorrow(MORPHO_MARKET_INDEX, USDC, WSTETH, mp.oracle, mp.irm, mp.lltv, maximum + 10);
        vm.expectRevert(bytes("E_41"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        actions[0] = _morphoBorrow(MORPHO_MARKET_INDEX, USDC, WSTETH, mp.oracle, mp.irm, mp.lltv, maximum - 10);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        (, uint128 shares_before,) = IMorphoStaticTyping(MORPHO_BLUE).position(id, address(protector));
        assertGt(shares_before, 0);
        actions[0].data = abi.encodeWithSelector(
            IMorphoBase.borrow.selector, mp, uint256(0), uint256(100e6), address(protector), address(protector)
        );
        vm.expectRevert(bytes("E_41"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        actions[0].data = abi.encodeWithSelector(
            IMorphoBase.borrow.selector, mp, uint256(1), uint256(0), address(protector), address(protector)
        );
        (ActionType action_type,,) = reader.getActionTypeByCalldata(protector, MORPHO_MARKET_INDEX, actions[0].data);
        assertEq(uint256(action_type), uint256(ActionType.ALLOWED_WITH_BALANCE_ROUNDING));
        vm.warp(block.timestamp + 1 days);
        (action_type,,) = reader.getActionTypeByCalldata(protector, MORPHO_MARKET_INDEX, actions[0].data);
        assertEq(uint256(action_type), uint256(ActionType.NOT_ALLOWED));
    }

    function test_HF_DeepBorrowRequiresMaintenanceAndSecondRole() external {
        uint256 platform_key = 0xA11CE;
        PLATFORM = vm.addr(platform_key);
        address maintainer = makeAddr("maintainer");
        maintenanceReader maintenance = new maintenanceReader(maintainer);
        Config memory config = _buildConfigWithReader();
        config.protocol_readers = new IProtocolReaderV2[](2);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.protocol_readers[1] = IProtocolReaderV2(address(maintenance));
        config.contract_permissions = new bytes32[](2);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        config.contract_permissions[1] = bytes32(type(uint256).max);
        protector = new ProtectorV3(config);
        this.test_PerformMultipleActions_MorphoMarketSupplyCollateral();
        MarketParams memory mp =
            MarketParams(USDC, WSTETH, MORPHO_MARKET_ORACLE_WSTETH_USDC, MORPHO_MARKET_IRM, MORPHO_MARKET_LLTV);
        Id id = Id.wrap(keccak256(abi.encode(mp)));
        (,, uint128 collateral) = IMorphoStaticTyping(MORPHO_BLUE).position(id, address(protector));
        uint256 amount = Math.mulDiv(Math.mulDiv(collateral, IMorphoOracle(mp.oracle).price(), 1e36), mp.lltv, 1e18)
            * 1e18 / 1.001e18;
        ProtocolAction[] memory ordinary = new ProtocolAction[](1);
        ordinary[0] = _morphoBorrow(MORPHO_MARKET_INDEX, USDC, WSTETH, mp.oracle, mp.irm, mp.lltv, amount);
        bytes memory signature = ConfirmationSignatures.signConfirmationWithNonce(
            platform_key, protector, keccak256(abi.encode(ProtectorV3.performMultipleActions.selector, ordinary))
        );
        vm.expectRevert(bytes("E_41"));
        vm.prank(PILOT);
        protector.performMultipleActions(ordinary, signature);
        uint8[] memory indexes = new uint8[](1);
        bytes4[] memory selectors = new bytes4[](1);
        ActionType[] memory types = new ActionType[](1);
        address[] memory callees = new address[](1);
        address[] memory receivers = new address[](1);
        indexes[0] = 1;
        selectors[0] = IMorphoBase.borrow.selector;
        types[0] = ActionType.CALLDATA_VERIFICATION_NEEDED;
        callees[0] = MORPHO_BLUE;
        receivers[0] = MORPHO_BLUE;
        vm.prank(maintainer);
        maintenance.changeDataBySelector(indexes, selectors, types, callees, receivers);
        vm.prank(maintainer);
        maintenance.changeDataByCalldata(
            1, ordinary[0].data, ActionType.ALLOWED_WITH_BALANCE_ROUNDING, MORPHO_BLUE, MORPHO_BLUE
        );
        bytes32 commitment = keccak256(abi.encode(ActionType.ALLOWED_WITH_BALANCE_ROUNDING, MORPHO_BLUE, MORPHO_BLUE));
        ProtocolAction[] memory actions = new ProtocolAction[](3);
        actions[0] = _activateContract(1, abi.encodePacked(commitment));
        actions[0].reader_index = 1;
        actions[1] = ordinary[0];
        actions[1].reader_index = 1;
        actions[1].contract_index = 1;
        actions[2] = _activateContract(1, "");
        actions[2].reader_index = 1;
        vm.expectRevert(bytes(""));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        signature = ConfirmationSignatures.signConfirmationWithNonce(
            platform_key, protector, keccak256(abi.encode(ProtectorV3.performMultipleActions.selector, actions))
        );
        vm.prank(PILOT);
        protector.performMultipleActions(actions, signature);
        (, uint128 debt_shares,) = IMorphoStaticTyping(MORPHO_BLUE).position(id, address(protector));
        assertGt(debt_shares, 0);
        assertEq(IERC20Extended(USDC).balanceOf(address(protector)), amount);
        assertEq(protector.reader_data(IProtocolReaderV2(address(maintenance)), 1).length, 0);
        assertGt(protector.getMainTokenTotalBalance(), 0);
    }

    function test_HF_WithdrawalBoundaryAndRecovery() external {
        this.test_PerformMultipleActions_MorphoMarketBorrow();
        MarketParams memory mp =
            MarketParams(USDC, WSTETH, MORPHO_MARKET_ORACLE_WSTETH_USDC, MORPHO_MARKET_IRM, MORPHO_MARKET_LLTV);
        Id id = Id.wrap(keccak256(abi.encode(mp)));
        IMorphoStaticTyping morpho = IMorphoStaticTyping(MORPHO_BLUE);
        (bool accrued,) =
            MORPHO_BLUE.call(abi.encodeWithSignature("accrueInterest((address,address,address,address,uint256))", mp));
        assertTrue(accrued);
        (, uint128 shares, uint128 collateral) = morpho.position(id, address(protector));
        (,, uint128 total_assets, uint128 total_shares,,) = morpho.market(id);
        uint256 debt = Math.mulDiv(shares, uint256(total_assets) + 1, uint256(total_shares) + 1e6, Math.Rounding.Ceil);
        uint256 keep =
            Math.mulDiv(debt, 1.050001e18, mp.lltv, Math.Rounding.Ceil) * 1e36 / IMorphoOracle(mp.oracle).price();
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _morphoWithdrawCollateral(
            MORPHO_MARKET_INDEX, USDC, WSTETH, mp.oracle, mp.irm, mp.lltv, collateral - keep + 1e13
        );
        vm.expectRevert(bytes("E_41"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        actions[0] =
            _morphoWithdrawCollateral(MORPHO_MARKET_INDEX, USDC, WSTETH, mp.oracle, mp.irm, mp.lltv, collateral - keep);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        uint256 price = IMorphoOracle(mp.oracle).price();
        vm.mockCall(mp.oracle, abi.encodeCall(IMorphoOracle.price, ()), abi.encode(price * 99 / 100));
        actions[0] = _morphoBorrow(MORPHO_MARKET_INDEX, USDC, WSTETH, mp.oracle, mp.irm, mp.lltv, 1);
        vm.expectRevert(bytes("E_41"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        actions[0] = _morphoWithdrawCollateral(MORPHO_MARKET_INDEX, USDC, WSTETH, mp.oracle, mp.irm, mp.lltv, 1);
        vm.expectRevert(bytes("E_41"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        actions[0] = _morphoSupplyCollateral(MORPHO_MARKET_INDEX, USDC, WSTETH, mp.oracle, mp.irm, mp.lltv, 1e12);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        actions[0] = _morphoRepay(MORPHO_MARKET_INDEX, USDC, WSTETH, mp.oracle, mp.irm, mp.lltv, 1e6, 0);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        (, uint128 shares_after,) = morpho.position(id, address(protector));
        assertLt(shares_after, shares);
        assertEq(IERC20Extended(USDC).allowance(address(protector), MORPHO_BLUE), 0);
    }
}

contract FluidHealthFactorForkTest is FluidVaultT1Test {
    function test_HF_PureRecoveryDoesNotReadOracle() external {
        this.test_PerformMultipleActions_FluidT1Borrow();
        uint256 nft = _findFluidNftId(FLUID_T1_WSTETH_USDC_VAULT);
        (UserPosition memory before_position, VaultEntireData memory vault_data) = FLUID_RESOLVER.positionByNftId(nft);
        vm.mockCallRevert(address(FLUID_RESOLVER), abi.encodeCall(FLUID_RESOLVER.positionByNftId, (nft)), bytes("oracle"));
        vm.mockCallRevert(vault_data.configs.oracle, abi.encodeWithSignature("getExchangeRateOperate()"), bytes("oracle"));
        vm.mockCallRevert(vault_data.configs.oracle, abi.encodeWithSignature("getExchangeRateLiquidate()"), bytes("oracle"));
        ProtocolAction memory repay = _fluidRepay(T1_WSTETH_USDC_INDEX, nft, USDC, 1e6);
        ProtocolAction memory supply = _fluidSupply(T1_WSTETH_USDC_INDEX, nft, WST_ETH, 1e12);
        (ActionType action_type,,) = reader.getActionTypeByCalldata(protector, T1_WSTETH_USDC_INDEX, repay.data);
        assertEq(uint256(action_type), uint256(ActionType.ALLOWED_WITH_BALANCE_ROUNDING));
        (action_type,,) = reader.getActionTypeByCalldata(protector, T1_WSTETH_USDC_INDEX, supply.data);
        assertEq(uint256(action_type), uint256(ActionType.ALLOWED_WITH_BALANCE_ROUNDING));
        deal(WST_ETH, address(protector), 1e12);
        vm.startPrank(address(protector));
        IERC20Extended(USDC).approve(FLUID_T1_WSTETH_USDC_VAULT, 1e6);
        (bool repaid,) = FLUID_T1_WSTETH_USDC_VAULT.call(repay.data);
        IERC20Extended(WST_ETH).approve(FLUID_T1_WSTETH_USDC_VAULT, 1e12);
        (bool supplied,) = FLUID_T1_WSTETH_USDC_VAULT.call(supply.data);
        vm.stopPrank();
        assertTrue(repaid);
        assertTrue(supplied);
        vm.clearMockedCalls();
        (UserPosition memory after_position,) = FLUID_RESOLVER.positionByNftId(nft);
        assertLt(after_position.borrow, before_position.borrow);
        assertGt(after_position.supply, before_position.supply);
    }

    function test_HF_AdditionalBorrowAtBufferedLiquidationPrice() external {
        this.test_PerformMultipleActions_FluidT1Borrow();
        uint256 nft = _findFluidNftId(FLUID_T1_WSTETH_USDC_VAULT);
        (UserPosition memory position, VaultEntireData memory vault_data) = FLUID_RESOLVER.positionByNftId(nft);
        uint256 borrowed = 1e6;
        uint256 debt = position.borrow + borrowed + Math.ceilDiv(borrowed * vault_data.configs.borrowFee, 1e4);
        uint256 buffered_debt = Math.ceilDiv(debt * 10_015, 10_000) + 2;
        uint256 minimum_price = Math.ceilDiv(
            Math.ceilDiv(buffered_debt * 105, 100) * 1e31, position.supply * vault_data.configs.liquidationThreshold
        );
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _fluidBorrow(T1_WSTETH_USDC_INDEX, nft, borrowed);
        vm.mockCall(
            vault_data.configs.oracle,
            abi.encodeWithSignature("getExchangeRateLiquidate()"),
            abi.encode(minimum_price - 1)
        );
        vm.expectRevert(bytes("E_41"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        uint256 balance = IERC20Extended(USDC).balanceOf(address(protector));
        vm.mockCall(
            vault_data.configs.oracle, abi.encodeWithSignature("getExchangeRateLiquidate()"), abi.encode(minimum_price)
        );
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        (UserPosition memory after_position,) = FLUID_RESOLVER.positionByNftId(nft);
        assertEq(IERC20Extended(USDC).balanceOf(address(protector)), balance + borrowed);
        assertGt(after_position.borrow, position.borrow);
        assertLe(after_position.borrow + after_position.dustBorrow, buffered_debt);
    }

    function test_HF_MixedRecoveryBelowBufferImprovesProtocolTick() external {
        this.test_PerformMultipleActions_FluidT1Borrow();
        uint256 nft = _findFluidNftId(FLUID_T1_WSTETH_USDC_VAULT);
        (UserPosition memory before_position, VaultEntireData memory vault_data) = FLUID_RESOLVER.positionByNftId(nft);
        uint256 price = Math.mulDiv(
            before_position.borrow, 1.0185e31, before_position.supply * vault_data.configs.liquidationThreshold
        );
        vm.mockCall(vault_data.configs.oracle, abi.encodeWithSignature("getExchangeRateLiquidate()"), abi.encode(price));
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _fluidRepay(T1_WSTETH_USDC_INDEX, nft, USDC, 1e6);
        actions[0].data = abi.encodeWithSignature("operate(uint256,int256,int256,address)",
            nft, -int256(before_position.supply / 1000), -int256(1e6), address(protector));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        (UserPosition memory after_position,) = FLUID_RESOLVER.positionByNftId(nft);
        uint256 hf_after = Math.mulDiv(
            after_position.supply, price * vault_data.configs.liquidationThreshold, after_position.borrow * 1e13
        );
        assertLt(after_position.tick, before_position.tick);
        assertGt(hf_after, 1.0185e18);
        assertLt(hf_after, 1.05e18);
        assertLt(after_position.borrow, before_position.borrow);
        assertLt(after_position.supply, before_position.supply);
        assertEq(IERC20Extended(USDC).allowance(address(protector), FLUID_T1_WSTETH_USDC_VAULT), 0);
    }

    function test_HF_LargeRepayAndWithdrawalNearTheBuffer() external {
        this.test_PerformMultipleActions_FluidT1Borrow();
        uint256 nft = _findFluidNftId(FLUID_T1_WSTETH_USDC_VAULT);
        (UserPosition memory position, VaultEntireData memory vault_data) = FLUID_RESOLVER.positionByNftId(nft);
        position.supply = 38685626227668133590597632;
        position.borrow = 38685626227668133591486824;
        vault_data.configs.liquidationThreshold = 10_000;
        vault_data.configs.oraclePriceLiquidate = 1.050001e27;
        vm.mockCall(
            address(FLUID_RESOLVER),
            abi.encodeCall(FLUID_RESOLVER.positionByNftId, (nft)),
            abi.encode(position, vault_data)
        );
        bytes memory data = abi.encodeWithSignature(
            "operate(uint256,int256,int256,address)",
            nft,
            -int256(38685626227668033590597631),
            -int256(38685626227668033591486824),
            address(protector)
        );
        uint256 reference_debt = 101_075_352_541;
        uint256 reference_hf =
            uint256(100_000_000_000) * vault_data.configs.oraclePriceLiquidate / 1e27 * 1e18 / reference_debt;
        assertLt(reference_hf, 1.05e18);
        (ActionType action_type,,) = reader.getActionTypeByCalldata(protector, T1_WSTETH_USDC_INDEX, data);
        assertEq(uint256(action_type), uint256(ActionType.NOT_ALLOWED));
        vault_data.configs.oraclePriceLiquidate = 1.065e27;
        vm.mockCall(
            address(FLUID_RESOLVER),
            abi.encodeCall(FLUID_RESOLVER.positionByNftId, (nft)),
            abi.encode(position, vault_data)
        );
        reference_hf = uint256(100_000_000_000) * vault_data.configs.oraclePriceLiquidate / 1e27 * 1e18 / reference_debt;
        assertGe(reference_hf, 1.05e18);
        (action_type,,) = reader.getActionTypeByCalldata(protector, T1_WSTETH_USDC_INDEX, data);
        assertEq(uint256(action_type), uint256(ActionType.ALLOWED_WITH_BALANCE_ROUNDING));
    }

    function test_HF_LiquidatedPositionDoesNotReusePreLiquidationCollateral() external {
        this.test_PerformMultipleActions_FluidT1Borrow();
        uint256 nft = _findFluidNftId(FLUID_T1_WSTETH_USDC_VAULT);
        (UserPosition memory position, VaultEntireData memory vault_data) = FLUID_RESOLVER.positionByNftId(nft);
        position.isLiquidated = true;
        position.beforeSupply = position.supply;
        position.beforeBorrow = position.borrow;
        position.supply = 0;
        position.borrow = 0;
        vault_data.configs.liquidationThreshold = 10_000;
        vault_data.configs.oraclePriceLiquidate = 1.049e27;
        vm.mockCall(
            address(FLUID_RESOLVER),
            abi.encodeCall(FLUID_RESOLVER.positionByNftId, (nft)),
            abi.encode(position, vault_data)
        );
        bytes memory data = abi.encodeWithSignature(
            "operate(uint256,int256,int256,address)", nft, int256(1_000_000), int256(1_000_000), address(protector)
        );
        (ActionType action_type,,) = reader.getActionTypeByCalldata(protector, T1_WSTETH_USDC_INDEX, data);
        assertEq(uint256(action_type), uint256(ActionType.NOT_ALLOWED));
    }

    function test_HF_BorrowUsesConservativeFeeProjection() external {
        this.test_PerformMultipleActions_FluidT1Borrow();
        uint256 nft = _findFluidNftId(FLUID_T1_WSTETH_USDC_VAULT);
        (UserPosition memory position, VaultEntireData memory vault_data) = FLUID_RESOLVER.positionByNftId(nft);
        position.supply = 1e12;
        position.borrow = 1_000_000;
        vault_data.configs.liquidationThreshold = 10_000;
        vault_data.configs.borrowFee = 123;
        vault_data.configs.oraclePriceLiquidate = 2_116_089e15;
        vm.mockCall(
            address(FLUID_RESOLVER),
            abi.encodeCall(FLUID_RESOLVER.positionByNftId, (nft)),
            abi.encode(position, vault_data)
        );
        bytes memory data = _fluidBorrow(T1_WSTETH_USDC_INDEX, nft, 1_000_001).data;
        (ActionType action_type,,) = reader.getActionTypeByCalldata(protector, T1_WSTETH_USDC_INDEX, data);
        assertEq(uint256(action_type), uint256(ActionType.NOT_ALLOWED));
        vault_data.configs.oraclePriceLiquidate = 2_116_090e15;
        vm.mockCall(
            address(FLUID_RESOLVER),
            abi.encodeCall(FLUID_RESOLVER.positionByNftId, (nft)),
            abi.encode(position, vault_data)
        );
        (action_type,,) = reader.getActionTypeByCalldata(protector, T1_WSTETH_USDC_INDEX, data);
        assertEq(uint256(action_type), uint256(ActionType.ALLOWED_WITH_BALANCE_ROUNDING));
    }

    function test_HF_NewPositionBorrowBoundary() external {
        this.test_PerformMultipleActions_FluidT1Borrow();
        uint256 nft = _findFluidNftId(FLUID_T1_WSTETH_USDC_VAULT);
        (, VaultEntireData memory vault_data) = FLUID_RESOLVER.positionByNftId(nft);
        vault_data.configs.liquidationThreshold = 10000;
        vault_data.configs.borrowFee = 0;
        vault_data.configs.oraclePriceLiquidate = 1.051577e27;
        vm.mockCall(
            address(FLUID_RESOLVER),
            abi.encodeWithSignature("getVaultEntireData(address)", FLUID_T1_WSTETH_USDC_VAULT),
            abi.encode(vault_data)
        );
        bytes memory data = abi.encodeWithSignature(
            "operate(uint256,int256,int256,address)", uint256(0), int256(1000000), int256(1000000), address(protector)
        );
        (ActionType action_type,,) = reader.getActionTypeByCalldata(protector, T1_WSTETH_USDC_INDEX, data);
        assertEq(uint256(action_type), uint256(ActionType.NOT_ALLOWED));
        vault_data.configs.oraclePriceLiquidate = 1.051578e27;
        vm.mockCall(
            address(FLUID_RESOLVER),
            abi.encodeWithSignature("getVaultEntireData(address)", FLUID_T1_WSTETH_USDC_VAULT),
            abi.encode(vault_data)
        );
        (action_type,,) = reader.getActionTypeByCalldata(protector, T1_WSTETH_USDC_INDEX, data);
        assertEq(uint256(action_type), uint256(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
    }

    function testFuzz_HF_FluidMixedProjectionRespectsBufferOrRecovery(uint96 withdrawal, uint64 repayment, bool healthy)
        external
    {
        this.test_PerformMultipleActions_FluidT1Borrow();
        uint256 nft = _findFluidNftId(FLUID_T1_WSTETH_USDC_VAULT);
        (UserPosition memory position, VaultEntireData memory vault_data) = FLUID_RESOLVER.positionByNftId(nft);
        uint256 withdrawn = bound(withdrawal, 1, position.supply - 2);
        uint256 repaid = bound(repayment, 1, position.borrow);
        uint256 collateral = position.supply - withdrawn - 1;
        uint256 debt = position.borrow - repaid + 1;
        bool recovery = debt * position.supply <= position.borrow * collateral;
        uint256 buffered_debt = Math.ceilDiv(debt * 10_015, 10_000) + 2;
        uint256 minimum_price = Math.ceilDiv(
            Math.ceilDiv(buffered_debt * 105, 100) * 1e31, collateral * vault_data.configs.liquidationThreshold
        );
        vault_data.configs.oraclePriceLiquidate = healthy ? minimum_price : minimum_price - 1;
        vm.mockCall(
            address(FLUID_RESOLVER),
            abi.encodeCall(FLUID_RESOLVER.positionByNftId, (nft)),
            abi.encode(position, vault_data)
        );
        bytes memory data = abi.encodeWithSignature(
            "operate(uint256,int256,int256,address)", nft, -int256(withdrawn), -int256(repaid), address(protector)
        );
        (ActionType action_type,,) = reader.getActionTypeByCalldata(protector, T1_WSTETH_USDC_INDEX, data);
        assertEq(
            uint256(action_type),
            uint256(healthy || recovery ? ActionType.ALLOWED_WITH_BALANCE_ROUNDING : ActionType.NOT_ALLOWED)
        );
    }

    function test_HF_BorrowWithdrawalAndRecovery() external {
        this.test_PerformMultipleActions_FluidT1Borrow();
        uint256 nft = _findFluidNftId(FLUID_T1_WSTETH_USDC_VAULT);
        (UserPosition memory position, VaultEntireData memory vault_data) = FLUID_RESOLVER.positionByNftId(nft);
        uint256 borrowed = 1e6;
        uint256 debt_after =
            position.borrow + borrowed + Math.mulDiv(borrowed, vault_data.configs.borrowFee, 1e4, Math.Rounding.Ceil);
        uint256 price = Math.mulDiv(debt_after, 1.05001e18, 1e18, Math.Rounding.Ceil) * 1e27 * 1e4 / position.supply
            / vault_data.configs.liquidationThreshold;
        vault_data.configs.oraclePriceLiquidate = price * 99998 / 100000;
        vm.mockCall(
            vault_data.configs.oracle,
            abi.encodeWithSignature("getExchangeRateLiquidate()"),
            abi.encode(vault_data.configs.oraclePriceLiquidate)
        );
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _fluidBorrow(T1_WSTETH_USDC_INDEX, nft, borrowed);
        vm.expectRevert(bytes("E_41"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        vault_data.configs.oraclePriceLiquidate = price * 1003 / 1000;
        vm.mockCall(
            vault_data.configs.oracle,
            abi.encodeWithSignature("getExchangeRateLiquidate()"),
            abi.encode(vault_data.configs.oraclePriceLiquidate)
        );
        (ActionType action_type,,) = reader.getActionTypeByCalldata(protector, T1_WSTETH_USDC_INDEX, actions[0].data);
        assertEq(uint256(action_type), uint256(ActionType.ALLOWED_WITH_BALANCE_ROUNDING));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        vm.clearMockedCalls();
        (position, vault_data) = FLUID_RESOLVER.positionByNftId(nft);
        assertGt(position.borrow, debt_after - 100);
        uint256 withdraw_amount = 1e12;
        price = Math.mulDiv(position.borrow, 1.05001e18, 1e18, Math.Rounding.Ceil) * 1e27 * 1e4
            / (position.supply - withdraw_amount) / vault_data.configs.liquidationThreshold;
        vault_data.configs.oraclePriceLiquidate = price * 99998 / 100000;
        vm.mockCall(
            vault_data.configs.oracle,
            abi.encodeWithSignature("getExchangeRateLiquidate()"),
            abi.encode(vault_data.configs.oraclePriceLiquidate)
        );
        actions[0] = _fluidWithdraw(T1_WSTETH_USDC_INDEX, nft, withdraw_amount);
        vm.expectRevert(bytes("E_41"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        vault_data.configs.oraclePriceLiquidate = price * 1003 / 1000;
        vm.mockCall(
            vault_data.configs.oracle,
            abi.encodeWithSignature("getExchangeRateLiquidate()"),
            abi.encode(vault_data.configs.oraclePriceLiquidate)
        );
        (action_type,,) = reader.getActionTypeByCalldata(protector, T1_WSTETH_USDC_INDEX, actions[0].data);
        assertEq(uint256(action_type), uint256(ActionType.ALLOWED_WITH_BALANCE_ROUNDING));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        vault_data.configs.oraclePriceLiquidate = price * 99 / 100;
        vm.mockCall(
            vault_data.configs.oracle,
            abi.encodeWithSignature("getExchangeRateLiquidate()"),
            abi.encode(vault_data.configs.oraclePriceLiquidate)
        );
        (action_type,,) = reader.getActionTypeByCalldata(
            protector, T1_WSTETH_USDC_INDEX, _fluidRepay(T1_WSTETH_USDC_INDEX, nft, USDC, 1e6).data
        );
        assertEq(uint256(action_type), uint256(ActionType.ALLOWED_WITH_BALANCE_ROUNDING));
        (action_type,,) = reader.getActionTypeByCalldata(
            protector, T1_WSTETH_USDC_INDEX, _fluidSupply(T1_WSTETH_USDC_INDEX, nft, WST_ETH, 1e12).data
        );
        assertEq(uint256(action_type), uint256(ActionType.ALLOWED_WITH_BALANCE_ROUNDING));
        actions[0] = _fluidRepay(T1_WSTETH_USDC_INDEX, nft, USDC, 1e6);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        actions[0] = _fluidSupply(T1_WSTETH_USDC_INDEX, nft, WST_ETH, 1e12);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
        assertEq(IERC20Extended(USDC).allowance(address(protector), FLUID_T1_WSTETH_USDC_VAULT), 0);
        actions[0] = _fluidWithdraw(T1_WSTETH_USDC_INDEX, nft, 1);
        actions[0].data = abi.encodeWithSignature(
            "operate(uint256,int256,int256,address)", nft, type(int256).min, type(int256).min, address(protector)
        );
        (action_type,,) = reader.getActionTypeByCalldata(protector, T1_WSTETH_USDC_INDEX, actions[0].data);
        assertEq(uint256(action_type), uint256(ActionType.ALLOWED_WITH_BALANCE_ROUNDING));
    }
}

contract MorphoFlashHealthFactorForkTest is MorphoFlashLoanTest {
    function test_HF_FlashCallbackRejectsDeepBorrow() external {
        uint256 price = IMorphoOracle(MORPHO_MARKET_ORACLE_WETH_USDC).price();
        vm.mockCall(MORPHO_MARKET_ORACLE_WETH_USDC, abi.encodeCall(IMorphoOracle.price, ()), abi.encode(price / 2));
        bytes memory callback_error = abi.encodeWithSignature("Error(string)", "E_41");
        vm.expectRevert(abi.encodeWithSignature("Error(string)", string(callback_error)));
        this.test_PerformMultipleActions_MorphoFlashLoanOpensLeveragedPosition();
        assertEq(IERC20Extended(USDC).balanceOf(address(protector)), 0);
    }
}

contract AaveFlashHealthFactorForkTest is AaveFlashLoanTest {
    function test_HF_FlashCallbackRejectsDeepBorrow() external {
        IAaveOracle oracle =
            IAaveOracle(IAavePoolAddressesProvider(IAavePool(AAVE_POOL).ADDRESSES_PROVIDER()).getPriceOracle());
        uint256 price = oracle.getAssetPrice(WETH);
        vm.mockCall(address(oracle), abi.encodeCall(IAaveOracle.getAssetPrice, (WETH)), abi.encode(price / 2));
        bytes memory callback_error = abi.encodeWithSignature("Error(string)", "E_41");
        vm.expectRevert(abi.encodeWithSignature("Error(string)", string(callback_error)));
        this.test_PerformMultipleActions_AaveFlashLoanOpensLeveragedPosition();
        assertEq(IERC20Extended(USDC).balanceOf(address(protector)), 0);
    }
}
