// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType, ProtocolAction} from "../../../src/ProtectorV3.sol";
import {ICurveMetaRegistry} from "../../../src/interfaces/curve/ICurveMetaRegistry.sol";
import {CurveLibrary} from "../../../src/protocolReaders/curveLibrary.sol";
import {ProdReader2DeploymentConfig} from "../../../test/config/ProdReader2DeploymentConfig.sol";
import {MockToken} from "../../helpers/MockToken.sol";
import {CurveReaderTestBase} from "./CurveReaderTestBase.sol";
import {MockCurvePool, MockStakeDaoRewardVault} from "./CurveProtocolMocks.sol";

/// @notice Curve pool allow list: a Curve, Convex deposit or Stake DAO
///         Curve-LP slot can store only a pool listed for the current chain; the StableSwap NG oracle and meta pool
///         gate is gone.
contract CurveAllowListTest is CurveReaderTestBase {
    uint256 internal constant ROBINHOOD_CHAIN_ID = 4663;
    uint256 internal constant CONVEX_PID = 7;

    address[28] internal ETHEREUM_POOLS = [
        0xbEbc44782C7dB0a1A60Cb6fe97d0b483032FF1C7,
        0x21E27a5E5513D6e65C4f830167390997aA84843a,
        0xC2921134073151490193AC7369313c8e0b08e1E7,
        0xc061caa073f3d95F80f8e5428d32D2d76F5e1622,
        0xf5f5B97624542D72A9E06f04804Bf81baA15e2B4,
        0x4DEcE678ceceb27446b35C672dC7d61F30bAD69E,
        0x383E6b4437b59fff47B619CBA855CA29342A8559,
        0xB7ECB2AA52AA64a717180E030241bC75Cd946726,
        0xD51a44d3FaE010294C616388b506AcdA1bfAAE46,
        0xDB74dfDD3BB46bE8Ce6C33dC9D82777BCFc3dEd5,
        0x0Bdb2c3AF83EE1d3196FA64d3162e54624B5f6b0,
        0x390f3595bCa2Df7d23783dFd126427CCeb997BF4,
        0xEFc6516323FbD28e80B85A497B65A86243a54B3E,
        0x971add32Ea87f10bD192671630be3BE8A11b8623,
        0xD001aE433f254283FeCE51d4ACcE8c53263aa186,
        0x7F86Bf177Dd4F3494b841a37e810A34dD56c829B,
        0x4f493B7dE8aAC7d55F71853688b1F7C8F0243C85,
        0x2889302a794dA87fBF1D6Db415C1492194663D13,
        0x2C7C98A3b1582D83c43987202aEFf638312478aE,
        0xd29f8980852c2c76fC3f6E96a7Aa06E0BedCC1B1,
        0x839d6bDeDFF886404A6d7a788ef241e4e28F4802,
        0x635EF0056A597D13863B73825CcA297236578595,
        0x625E92624Bc2D88619ACCc1788365A69767f6200,
        0x5B03CcCAb7BA3010fA5CAd23746cbf0794938e96,
        0x57064F49Ad7123C92560882a45518374ad982e85,
        0x8a4f252812dFF2A8636E4F7EB249d8FC2E3bd77f,
        0xAE6Ee608b297305AbF3EB609B81FEBbb8F6A0bb3,
        0xC48A38499A90E3b883c509ca08eC1b540CDF15EE
    ];
    address internal constant ROBINHOOD_WSTETH_WETH_POOL = 0x1E8D78e9b3f0152D54d32904B7933f1cFE439Df1;
    // pools excluded from the list (native ETH, Yield Basis) and the oracle pool of the removed NG gate that is not
    // listed
    address[9] internal EXCLUDED_POOLS = [
        0xDC24316b9AE028F1497c275EB9192a3Ea0f67022,
        0x862CB4E988FB66E72f128d1183829f8c05B6c6A0,
        0x313698667d7FDD6789a9BC70821309ff891E729A,
        0x656341Ef90b622c6634e0573772FfB7f3669b9f3,
        0x83f24023d15d835a213df24fd309c47dAb5BEb32,
        0xf1F435B05D255a5dBdE37333C0f61DA6F69c6127,
        0xD9FF8396554A0d18B2CFbeC53e1979b7ecCe8373,
        0x6eB2dc694eB516B16Dc9FBc678C60052BbdD7d80,
        0x9EfE1A1Cbd6Ca51Ee8319AFc4573d253C3B732af
    ];

    function test_GetAllowedPools_ListsTheOwnersPoolsOfEachChain() external view {
        address[] memory ethereum = CurveLibrary.getAllowedPools(ETHEREUM_CHAIN_ID);
        address[] memory arbitrum = CurveLibrary.getAllowedPools(ARBITRUM_CHAIN_ID);

        assertEq(ethereum.length, ETHEREUM_POOLS.length, "Ethereum");
        for (uint256 i; i < ethereum.length; i++) {
            assertEq(ethereum[i], ETHEREUM_POOLS[i], vm.toString(i));
        }
        assertEq(arbitrum.length, 7, "Arbitrum");
        for (uint256 i; i < arbitrum.length; i++) {
            assertEq(arbitrum[i], ARBITRUM_LISTED_POOLS[i], vm.toString(i));
        }
    }

    function test_GetAllowedPools_OtherChainsListNothing() external pure {
        // Optimism, Base, Polygon, Robinhood, BSC, Sepolia, an unknown chain and chain id 0
        uint256[8] memory chains = [uint256(10), 8453, 137, ROBINHOOD_CHAIN_ID, 56, 11155111, 999, 0];
        for (uint256 i; i < chains.length; i++) {
            assertEq(CurveLibrary.getAllowedPools(chains[i]).length, 0, vm.toString(chains[i]));
        }
    }

    function test_GetAllowedPools_ExcludedPoolsAreOnNoChain() external view {
        uint256[2] memory chains = [ETHEREUM_CHAIN_ID, ARBITRUM_CHAIN_ID];
        for (uint256 c; c < chains.length; c++) {
            address[] memory list = CurveLibrary.getAllowedPools(chains[c]);
            for (uint256 i; i < list.length; i++) {
                assertTrue(list[i] != address(0), "zero address listed");
                for (uint256 j; j < EXCLUDED_POOLS.length; j++) {
                    assertTrue(list[i] != EXCLUDED_POOLS[j], vm.toString(EXCLUDED_POOLS[j]));
                }
                for (uint256 j = i + 1; j < list.length; j++) {
                    assertTrue(list[i] != list[j], "listed twice");
                }
            }
        }
    }

    function test_CheckReaderData_SamePoolAcceptedOnlyAtAListedAddress() external {
        MockCurvePool listed = _deployStablePool();
        MockCurvePool unlisted = _newUnlistedPool(1.2e18, false);
        unlisted.mint(LP_HOLDER, 2_500_000e18);
        registry.setPool(address(unlisted), address(unlisted), _stableCoins(), _stableBalances());

        assertTrue(_checkReaderData(CURVE_INDEX, abi.encode(address(listed))), "listed");
        assertFalse(_checkReaderData(CURVE_INDEX, abi.encode(address(unlisted))), "unlisted");

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activateContract(CURVE_INDEX, abi.encode(address(unlisted)));
        actions[0].reader_index = readerIndex;
        vm.expectRevert(bytes("E_43"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, "");
    }

    function test_CheckReaderData_ListOfTheCurrentChainDecides() external {
        MockCurvePool arbitrumPool = _deployStablePool();
        uint256[4] memory otherChains = [ETHEREUM_CHAIN_ID, ROBINHOOD_CHAIN_ID, 10, 8453];

        for (uint256 i; i < otherChains.length; i++) {
            vm.chainId(otherChains[i]);
            assertFalse(_checkReaderData(CURVE_INDEX, abi.encode(address(arbitrumPool))), vm.toString(otherChains[i]));
        }
        vm.chainId(ARBITRUM_CHAIN_ID);
        assertTrue(_checkReaderData(CURVE_INDEX, abi.encode(address(arbitrumPool))));
    }

    function test_ProdReader2_CurveDisabledOnRobinhood() external pure {
        assertFalse(ProdReader2DeploymentConfig.getEnabledProtocols(ROBINHOOD_CHAIN_ID).curve);
        assertEq(ProdReader2DeploymentConfig.getConfigByChainId(ROBINHOOD_CHAIN_ID).curveMetaRegistry, address(0));
    }

    function test_ProdReader2_RejectsRobinhoodPoolWithoutCurveLibrary() external {
        vm.chainId(ROBINHOOD_CHAIN_ID);
        reader = _deployReader(address(0), address(0), address(0));
        vm.etch(address(CurveLibrary), hex"");
        assertFalse(_checkReaderData(CURVE_INDEX, abi.encode(ROBINHOOD_WSTETH_WETH_POOL)));

        _mockReaderData(CURVE_INDEX, abi.encode(ROBINHOOD_WSTETH_WETH_POOL));
        (ActionType actionType, address callee, address receiver) = reader.getActionTypeBySelector(
            protector, CURVE_INDEX, bytes4(keccak256("add_liquidity(uint256[2],uint256)"))
        );
        assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
        assertEq(callee, address(0));
        assertEq(receiver, address(0));

        vm.expectRevert(bytes(""));
        reader.getTokenBalances(protector, bytes32(uint256(1) << CURVE_INDEX));
    }

    function test_CheckReaderData_RemovedRobinhoodPoolRefused() external {
        address[] memory coins = new address[](2);
        coins[0] = address(dai);
        coins[1] = address(weth);
        uint256[] memory balances = new uint256[](2);
        balances[0] = 1_000e18;
        balances[1] = 1_000e18;
        _poolAt(ROBINHOOD_WSTETH_WETH_POOL, 1.01e18, false);
        MockCurvePool(ROBINHOOD_WSTETH_WETH_POOL).mint(LP_HOLDER, 2_000e18);
        registry.setPool(ROBINHOOD_WSTETH_WETH_POOL, ROBINHOOD_WSTETH_WETH_POOL, coins, balances);

        assertFalse(_checkReaderData(CURVE_INDEX, abi.encode(ROBINHOOD_WSTETH_WETH_POOL)), "on Arbitrum");
        vm.chainId(ROBINHOOD_CHAIN_ID);
        assertFalse(_checkReaderData(CURVE_INDEX, abi.encode(ROBINHOOD_WSTETH_WETH_POOL)), "on Robinhood");
    }

    function test_CheckReaderData_ConvexPidOfUnlistedPoolRefused() external {
        MockToken rewardPool = new MockToken("Curve.fi Convex Deposit", "cvxLP", 18, false);
        MockCurvePool listed = _deployStablePool();
        MockCurvePool unlisted = _newUnlistedPool(1.2e18, false);
        unlisted.mint(LP_HOLDER, 2_500_000e18);
        registry.setPool(address(unlisted), address(unlisted), _stableCoins(), _stableBalances());

        booster.setPoolInfoL2(CONVEX_PID, address(listed), address(1), address(rewardPool), false, address(2));
        assertTrue(_checkReaderData(CONVEX_DEPOSIT_INDEX, abi.encode(CONVEX_PID)), "listed pool");

        booster.setPoolInfoL2(CONVEX_PID, address(unlisted), address(1), address(rewardPool), false, address(2));
        assertFalse(_checkReaderData(CONVEX_DEPOSIT_INDEX, abi.encode(CONVEX_PID)), "unlisted pool");
    }

    function test_CheckReaderData_ConvexLpTokenOfListedPoolAcceptedThroughTheAllowList() external {
        vm.chainId(ETHEREUM_CHAIN_ID);
        MockToken rewardPool = new MockToken("Curve.fi Convex Deposit", "cvxLP", 18, false);
        vm.etch(ETHEREUM_3POOL_LP, address(new MockToken("Curve 3pool", "3CRV", 18, false)).code);
        MockToken lpToken = MockToken(ETHEREUM_3POOL_LP);
        lpToken.mint(LP_HOLDER, 2_500_000e18);
        MockCurvePool listed = _poolAt(ETHEREUM_3POOL, 1.2e18, false);
        registry.setPool(address(listed), address(lpToken), _stableCoins(), _stableBalances());
        booster.setPoolInfoL1(CONVEX_PID, address(lpToken), address(rewardPool), false);

        vm.expectCall(
            address(registry), abi.encodeCall(ICurveMetaRegistry.get_pool_from_lp_token, (address(lpToken))), 0
        );
        assertTrue(_checkReaderData(CONVEX_DEPOSIT_INDEX, abi.encode(CONVEX_PID)));
    }

    function test_CheckReaderData_StakeDaoVaultOfUnlistedPoolRefused() external {
        MockCurvePool listed = _deployStablePool();
        MockCurvePool unlisted = _newUnlistedPool(1.2e18, false);
        unlisted.mint(LP_HOLDER, 2_500_000e18);
        registry.setPool(address(unlisted), address(unlisted), _stableCoins(), _stableBalances());
        MockStakeDaoRewardVault listedVault = _registerVault(address(listed), makeAddr("listed gauge"));
        MockStakeDaoRewardVault unlistedVault = _registerVault(address(unlisted), makeAddr("unlisted gauge"));

        assertTrue(_checkReaderData(STAKEDAO_VAULT_INDEX, abi.encode(address(listedVault))), "listed pool");
        assertFalse(_checkReaderData(STAKEDAO_VAULT_INDEX, abi.encode(address(unlistedVault))), "unlisted pool");

        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activateContract(STAKEDAO_VAULT_INDEX, abi.encode(address(unlistedVault)));
        actions[0].reader_index = readerIndex;
        vm.expectRevert(bytes("E_43"));
        vm.prank(PILOT);
        protector.performMultipleActions(actions, "");

        registry.setPool(address(unlisted), address(usdc), _stableCoins(), _stableBalances());
        MockStakeDaoRewardVault accountedLpVault = _registerVault(address(usdc), makeAddr("accounted LP gauge"));
        assertFalse(_checkReaderData(STAKEDAO_VAULT_INDEX, abi.encode(address(accountedLpVault))), "unlisted LP");
    }

    function test_GetMainTokenTotalBalance_StoredPoolOutsideTheListReverts() external {
        MockCurvePool pool = _deployStablePool();
        _activate(CURVE_INDEX, abi.encode(address(pool)));
        _moveLp(pool, address(protector), 25_000e18);

        vm.chainId(10);

        vm.expectRevert("CRV: pool");
        protector.getMainTokenTotalBalance();
    }

    function _registerVault(address asset, address gauge) internal returns (MockStakeDaoRewardVault vault) {
        vault = new MockStakeDaoRewardVault(asset, gauge, accountant);
        controller.setGauge(gauge, address(vault), asset, CURVE_PROTOCOL_ID, false);
    }
}
