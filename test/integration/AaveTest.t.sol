// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType, Config, ProtectorV3, ProtocolAction} from "../../src/ProtectorV3.sol";
import {DeploymentConfigV2} from "../../test/config/DeploymentConfigV2.sol";
import {IERC20Extended} from "../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../src/interfaces/IProtocolReaderV2.sol";
import {ProdReader1} from "../../src/protocolReaders/ProdReader1.sol";
import {IAaveDataProvider} from "../../src/interfaces/aave/IAaveDataProvider.sol";
import {IAavePool} from "../../src/interfaces/aave/IAavePool.sol";
import {ProtectorTestBase} from "../helpers/ProtectorTestBase.sol";

contract AaveTest is ProtectorTestBase {
    address internal constant WETH = 0x4200000000000000000000000000000000000006;
    address internal constant USDC = 0x0b2C639c533813f4Aa9D7837CAf62653d097Ff85;

    address internal constant AAVE_POOL = 0x794a61358D6845594F94dc1DB02A252b5b4814aD;
    address internal constant AAVE_DATA_PROVIDER = 0x243Aa95cAC2a25651eda86e80bEe66114413c43b;

    uint8 internal constant USDC_INDEX = 0;
    uint8 internal constant WETH_INDEX = 1;
    uint8 internal constant AAVE_POOL_INDEX = 2;

    uint256 internal constant TEST_ACTION_BALANCE_DELTA_LIMIT = 5e17;
    uint256 internal constant TEST_ACCUMULATED_DECREASE_LIMIT = 8e17;

    ProdReader1 internal reader;

    function setUp() external {
        vm.createSelectFork("optimism");

        reader = new ProdReader1(
            AAVE_DATA_PROVIDER,
            AAVE_POOL,
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0)
        );

        protector = new ProtectorV3(_buildConfigWithReader());
    }

    function test_PerformMultipleActions_AaveSupply() external {
        uint256 supplyAmount = 0.2 ether;
        deal(WETH, address(protector), supplyAmount);

        (address aWeth,,) = IAaveDataProvider(AAVE_DATA_PROVIDER).getReserveTokensAddresses(WETH);

        ProtocolAction[] memory actions = new ProtocolAction[](2);
        actions[0] = _activateContract(AAVE_POOL_INDEX, hex"00");
        actions[1] = _aaveSupply(WETH, supplyAmount);

        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) = IProtocolReaderV2(address(reader)).getTokenBalances(protector, _getActiveContractFlags());
        int256 wethBalance = _getNetProtocolBalance(tokens, amounts, isDebt, WETH_INDEX);
        int256 usdcBalance = _getNetProtocolBalance(tokens, amounts, isDebt, USDC_INDEX);

        assertApproxEqAbs(wethBalance, int256(supplyAmount), 2);
        assertEq(usdcBalance, 0);
        assertApproxEqAbs(IERC20Extended(aWeth).balanceOf(address(protector)), supplyAmount, 2);
        assertEq(IERC20Extended(WETH).balanceOf(address(protector)), 0);
        assertEq(IERC20Extended(WETH).allowance(address(protector), AAVE_POOL), 0);
    }

    function test_PerformMultipleActions_AaveBorrow() external {
        uint256 collateralAmount = 0.2 ether;
        uint256 borrowAmount = 100 * 1e6;
        deal(WETH, address(protector), collateralAmount);

        (, , address variableDebtUsdc) = IAaveDataProvider(AAVE_DATA_PROVIDER).getReserveTokensAddresses(USDC);

        ProtocolAction[] memory supplyActions = new ProtocolAction[](2);
        supplyActions[0] = _activateContract(AAVE_POOL_INDEX, hex"00");
        supplyActions[1] = _aaveSupply(WETH, collateralAmount);

        vm.prank(PILOT);
        protector.performMultipleActions(supplyActions, new bytes(0));

        ProtocolAction[] memory borrowActions = new ProtocolAction[](1);
        borrowActions[0] = _aaveBorrow(USDC, borrowAmount);

        vm.prank(PILOT);
        protector.performMultipleActions(borrowActions, new bytes(0));

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) = IProtocolReaderV2(address(reader)).getTokenBalances(protector, _getActiveContractFlags());
        int256 usdcBalance = _getNetProtocolBalance(tokens, amounts, isDebt, USDC_INDEX);

        assertApproxEqAbs(usdcBalance, -int256(borrowAmount), 2);
        assertApproxEqAbs(IERC20Extended(variableDebtUsdc).balanceOf(address(protector)), borrowAmount, 2);
        assertEq(IERC20Extended(USDC).balanceOf(address(protector)), borrowAmount);
    }

    function test_PerformMultipleActions_AaveSetUserEMode() external {
        deal(WETH, address(protector), 0.2 ether);

        ProtocolAction[] memory openPosition = new ProtocolAction[](3);
        openPosition[0] = _activateContract(AAVE_POOL_INDEX, hex"00");
        openPosition[1] = _aaveSupply(WETH, 0.2 ether);
        openPosition[2] = _aaveBorrow(WETH, 0.05 ether);
        vm.prank(PILOT);
        protector.performMultipleActions(openPosition, new bytes(0));

        IAavePool pool = IAavePool(AAVE_POOL);
        uint8 category = 2;
        assertEq(pool.getUserEMode(address(protector)), 0);
        (uint256 collateralBefore, uint256 debtBefore,,,,) = pool.getUserAccountData(address(protector));

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _aaveSetUserEMode(category);
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        assertEq(pool.getUserEMode(address(protector)), category);
        (uint256 collateral, uint256 debt,, uint256 threshold,, uint256 hf) = pool.getUserAccountData(address(protector));
        assertEq(collateral, collateralBefore);
        assertEq(debt, debtBefore);
        assertGt(debt, 0);
        assertApproxEqAbs(hf, collateral * threshold * 1e18 / debt / 1e4, 1);
        assertGe(hf, 1.05e18);
    }

    /// @dev Enter eMode 2 with WETH collateral, borrow WETH up to base HF 1.02, then leave eMode. The reader refuses
    ///      the exit; Aave itself accepts it and leaves the Protector between HF 1 and 1.05. After a partial repayment the
    ///      reader allows the exit, and Aave reports HF of at least 1.05 in category 0.
    function test_PerformMultipleActions_AaveEModeEnterBorrowExitMatchesAaveHealthFactor() external {
        IAavePool pool = IAavePool(AAVE_POOL);
        uint8 category = 2;
        uint256 collateralAmount = 1 ether;
        deal(WETH, address(protector), collateralAmount);

        ProtocolAction[] memory enter = new ProtocolAction[](3);
        enter[0] = _activateContract(AAVE_POOL_INDEX, hex"00");
        enter[1] = _aaveSupply(WETH, collateralAmount);
        enter[2] = _aaveSetUserEMode(category);
        vm.prank(PILOT);
        protector.performMultipleActions(enter, new bytes(0));
        assertEq(pool.getUserEMode(address(protector)), category);

        (uint16 categoryLtv, uint16 categoryThreshold,) = pool.getEModeCategoryCollateralConfig(category);
        uint256 baseThreshold = (pool.getConfiguration(WETH) >> 16) & 0xffff;
        uint256 borrowAmount = collateralAmount * baseThreshold / 10_200;
        assertLt(borrowAmount * 1e4 / collateralAmount, categoryLtv, "borrow fits the category LTV");
        assertGt(uint256(categoryThreshold) * 1e4 / baseThreshold, 10_300, "category HF stays above 1.05");

        ProtocolAction[] memory borrow = new ProtocolAction[](1);
        borrow[0] = _aaveBorrow(WETH, borrowAmount);
        vm.prank(PILOT);
        protector.performMultipleActions(borrow, new bytes(0));

        (,,,,, uint256 categoryHf) = pool.getUserAccountData(address(protector));
        assertGe(categoryHf, 1.05e18, "HF in the category");
        _assertExitVerdict(false);

        uint256 snapshot = vm.snapshotState();
        vm.prank(address(protector));
        (bool exited,) = AAVE_POOL.call(abi.encodeCall(IAavePool.setUserEMode, (0)));
        assertTrue(exited, "Aave accepts the exit at HF above 1");
        (,,,,, uint256 exitHf) = pool.getUserAccountData(address(protector));
        assertGe(exitHf, 1e18, "Aave HF after the exit is above 1");
        assertLt(exitHf, 1.05e18, "Aave HF after the exit the reader refused");
        vm.revertToState(snapshot);

        ProtocolAction[] memory repay = new ProtocolAction[](1);
        repay[0] = _aaveRepay(WETH, borrowAmount / 10);
        vm.prank(PILOT);
        protector.performMultipleActions(repay, new bytes(0));
        _assertExitVerdict(true);

        ProtocolAction[] memory exit = new ProtocolAction[](1);
        exit[0] = _aaveSetUserEMode(0);
        vm.prank(PILOT);
        protector.performMultipleActions(exit, new bytes(0));
        assertEq(pool.getUserEMode(address(protector)), 0);
        (,,,,, uint256 baseHf) = pool.getUserAccountData(address(protector));
        assertGe(baseHf, 1.05e18, "Aave HF after the allowed exit");
    }

    function test_PerformMultipleActions_AaveRepay() external {
        uint256 collateralAmount = 0.2 ether;
        uint256 borrowAmount = 100 * 1e6;
        uint256 repayAmount = borrowAmount / 2;
        deal(WETH, address(protector), collateralAmount);

        (, , address variableDebtUsdc) = IAaveDataProvider(AAVE_DATA_PROVIDER).getReserveTokensAddresses(USDC);

        ProtocolAction[] memory borrowActions = new ProtocolAction[](3);
        borrowActions[0] = _activateContract(AAVE_POOL_INDEX, hex"00");
        borrowActions[1] = _aaveSupply(WETH, collateralAmount);
        borrowActions[2] = _aaveBorrow(USDC, borrowAmount);

        vm.prank(PILOT);
        protector.performMultipleActions(borrowActions, new bytes(0));

        ProtocolAction[] memory repayActions = new ProtocolAction[](1);
        repayActions[0] = _aaveRepay(USDC, repayAmount);

        vm.prank(PILOT);
        protector.performMultipleActions(repayActions, new bytes(0));

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) = IProtocolReaderV2(address(reader)).getTokenBalances(protector, _getActiveContractFlags());
        int256 usdcBalance = _getNetProtocolBalance(tokens, amounts, isDebt, USDC_INDEX);

        assertApproxEqAbs(usdcBalance, -int256(borrowAmount - repayAmount), 2);
        assertApproxEqAbs(IERC20Extended(variableDebtUsdc).balanceOf(address(protector)), borrowAmount - repayAmount, 2);
        assertEq(IERC20Extended(USDC).balanceOf(address(protector)), borrowAmount - repayAmount);
        assertEq(IERC20Extended(USDC).allowance(address(protector), AAVE_POOL), 0);
    }

    function test_PerformMultipleActions_AaveWithdraw() external {
        uint256 supplyAmount = 0.2 ether;
        uint256 withdrawAmount = supplyAmount / 2;
        deal(WETH, address(protector), supplyAmount);

        (address aWeth,,) = IAaveDataProvider(AAVE_DATA_PROVIDER).getReserveTokensAddresses(WETH);

        ProtocolAction[] memory supplyActions = new ProtocolAction[](2);
        supplyActions[0] = _activateContract(AAVE_POOL_INDEX, hex"00");
        supplyActions[1] = _aaveSupply(WETH, supplyAmount);

        vm.prank(PILOT);
        protector.performMultipleActions(supplyActions, new bytes(0));

        ProtocolAction[] memory withdrawActions = new ProtocolAction[](1);
        withdrawActions[0] = _aaveWithdraw(WETH, withdrawAmount);

        vm.prank(PILOT);
        protector.performMultipleActions(withdrawActions, new bytes(0));

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) = IProtocolReaderV2(address(reader)).getTokenBalances(protector, _getActiveContractFlags());
        int256 wethBalance = _getNetProtocolBalance(tokens, amounts, isDebt, WETH_INDEX);

        assertApproxEqAbs(wethBalance, int256(supplyAmount - withdrawAmount), 2);
        assertApproxEqAbs(IERC20Extended(aWeth).balanceOf(address(protector)), supplyAmount - withdrawAmount, 2);
        assertEq(IERC20Extended(WETH).balanceOf(address(protector)), withdrawAmount);
    }

    function test_PerformMultipleActions_AaveWithdrawMax() external {
        uint256 supplyAmount = 0.2 ether;
        deal(WETH, address(protector), supplyAmount);

        (address aWeth,,) = IAaveDataProvider(AAVE_DATA_PROVIDER).getReserveTokensAddresses(WETH);

        ProtocolAction[] memory supplyActions = new ProtocolAction[](2);
        supplyActions[0] = _activateContract(AAVE_POOL_INDEX, hex"00");
        supplyActions[1] = _aaveSupply(WETH, supplyAmount);

        vm.prank(PILOT);
        protector.performMultipleActions(supplyActions, new bytes(0));

        ProtocolAction[] memory withdrawActions = new ProtocolAction[](1);
        withdrawActions[0] = _aaveWithdraw(WETH, type(uint256).max);

        vm.prank(PILOT);
        protector.performMultipleActions(withdrawActions, new bytes(0));

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) = IProtocolReaderV2(address(reader)).getTokenBalances(protector, _getActiveContractFlags());
        int256 wethBalance = _getNetProtocolBalance(tokens, amounts, isDebt, WETH_INDEX);

        assertEq(wethBalance, 0);
        assertEq(IERC20Extended(aWeth).balanceOf(address(protector)), 0);
        assertApproxEqAbs(IERC20Extended(WETH).balanceOf(address(protector)), supplyAmount, 2);
    }

    function test_PerformMultipleActions_AaveRepayMax() external {
        uint256 collateralAmount = 0.2 ether;
        uint256 borrowAmount = 100 * 1e6;
        uint256 usdcBuffer = 1e6;
        deal(WETH, address(protector), collateralAmount);
        deal(USDC, address(protector), usdcBuffer);

        (, , address variableDebtUsdc) = IAaveDataProvider(AAVE_DATA_PROVIDER).getReserveTokensAddresses(USDC);

        ProtocolAction[] memory borrowActions = new ProtocolAction[](3);
        borrowActions[0] = _activateContract(AAVE_POOL_INDEX, hex"00");
        borrowActions[1] = _aaveSupply(WETH, collateralAmount);
        borrowActions[2] = _aaveBorrow(USDC, borrowAmount);

        vm.prank(PILOT);
        protector.performMultipleActions(borrowActions, new bytes(0));

        ProtocolAction[] memory repayActions = new ProtocolAction[](1);
        repayActions[0] = _aaveRepay(USDC, type(uint256).max);

        vm.prank(PILOT);
        protector.performMultipleActions(repayActions, new bytes(0));

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) = IProtocolReaderV2(address(reader)).getTokenBalances(protector, _getActiveContractFlags());
        int256 usdcBalance = _getNetProtocolBalance(tokens, amounts, isDebt, USDC_INDEX);

        assertEq(usdcBalance, 0);
        assertEq(IERC20Extended(variableDebtUsdc).balanceOf(address(protector)), 0);
        assertApproxEqAbs(IERC20Extended(USDC).balanceOf(address(protector)), usdcBuffer, 2);
        assertEq(IERC20Extended(USDC).allowance(address(protector), AAVE_POOL), 0);
    }

    function _buildConfigWithReader() internal view returns (Config memory config) {
        config = DeploymentConfigV2.getOptimismMainnetConfig();
        config.action_lock_seconds = 1;
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.protocol_readers = new IProtocolReaderV2[](1);
        config.protocol_readers[0] = IProtocolReaderV2(address(reader));
        config.contract_permissions = new bytes32[](1);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        config.action_balance_delta_limit = TEST_ACTION_BALANCE_DELTA_LIMIT;
        config.accumulated_decrease_limit = TEST_ACCUMULATED_DECREASE_LIMIT;
    }

    function _assertExitVerdict(bool allowed) internal view {
        (ActionType actionType,,) = reader.getActionTypeByCalldata(
            protector, AAVE_POOL_INDEX, abi.encodeCall(IAavePool.setUserEMode, (uint8(0)))
        );
        assertEq(
            uint8(actionType),
            uint8(allowed ? ActionType.ALLOWED_WITHOUT_BALANCE_CHANGE : ActionType.NOT_ALLOWED),
            "reader verdict on the exit"
        );
    }

    // --- Aave actions ---

    function _aaveSetUserEMode(uint8 category) internal pure returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: AAVE_POOL_INDEX,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeCall(IAavePool.setUserEMode, (category)),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _aaveSupply(address token, uint256 amount) internal view returns (ProtocolAction memory) {
        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(token);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = amount;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: AAVE_POOL_INDEX,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSignature(
                "supply(address,uint256,address,uint16)", token, amount, address(protector), uint16(0)
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _aaveBorrow(address token, uint256 amount) internal view returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: AAVE_POOL_INDEX,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSignature(
                "borrow(address,uint256,uint256,uint16,address)",
                token,
                amount,
                uint256(2),
                uint16(0),
                address(protector)
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _aaveRepay(address token, uint256 amount) internal view returns (ProtocolAction memory) {
        IERC20Extended[] memory approvedTokens = new IERC20Extended[](1);
        approvedTokens[0] = IERC20Extended(token);
        uint256[] memory approvedAmounts = new uint256[](1);
        approvedAmounts[0] = amount;

        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: AAVE_POOL_INDEX,
            approved_tokens: approvedTokens,
            approved_amounts: approvedAmounts,
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSignature(
                "repay(address,uint256,uint256,address)", token, amount, uint256(2), address(protector)
            ),
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _aaveWithdraw(address token, uint256 amount) internal view returns (ProtocolAction memory) {
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: AAVE_POOL_INDEX,
            approved_tokens: new IERC20Extended[](0),
            approved_amounts: new uint256[](0),
            donation_mt_amount: 0,
            native_value: 0,
            data: abi.encodeWithSignature("withdraw(address,uint256,address)", token, amount, address(protector)),
            relative_amount_slot_indexes: new bytes(0)
        });
    }
}
