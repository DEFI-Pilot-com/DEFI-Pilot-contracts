// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC4626} from "@openzeppelin/contracts/interfaces/IERC4626.sol";
import {ProtectorV3, ProtectorExtension, Config, ActionType} from "../../../src/ProtectorV3.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IAccountant} from "../../../src/interfaces/stakeDAO/IAccountant.sol";
import {IProtocolController} from "../../../src/interfaces/stakeDAO/IProtocolController.sol";
import {IStaker} from "../../../src/interfaces/convex/IStaker.sol";
import {IRewardContract} from "../../../src/interfaces/convex/IRewardContract.sol";
import {IPActionSwapPTV3} from "../../../src/interfaces/pendle/IPActionSwapPTV3.sol";
import {IPMarket} from "../../../src/interfaces/pendle/IPMarket.sol";
import {ISYToken} from "../../../src/interfaces/pendle/ISYToken.sol";
import {IFToken} from "../../../src/interfaces/fluid/IFToken.sol";
import {IFluidLiquidityResolver} from "../../../src/interfaces/fluid/IFluidLiquidityResolver.sol";
import {IPendlePYLpOracle} from "../../../src/interfaces/pendle/IPendlePYLpOracle.sol";
import {IReader} from "../../../src/interfaces/gmx/IReader.sol";
import {Withdrawal} from "../../../src/interfaces/gmx/libraries/Withdrawal.sol";
import {ProdReader2} from "../../../src/protocolReaders/ProdReader2.sol";
import {MainTokenKind, ProtectorParams} from "../../helpers/MockProtectorTestBase.sol";
import {ProdReaderTestBase} from "./ProdReaderTestBase.sol";

contract ProdReader2RoutingTest is ProdReaderTestBase {
    bytes4 internal constant CURVE_ADD_LIQUIDITY_TWO = bytes4(keccak256("add_liquidity(uint256[2],uint256)"));
    bytes4 internal constant FTOKEN_DEPOSIT = bytes4(keccak256("deposit(uint256,address,uint256)"));
    bytes4 internal constant FLUID_T1_OPERATE = bytes4(keccak256("operate(uint256,int256,int256,address)"));
    bytes4 internal constant GMX_MULTICALL = bytes4(keccak256("multicall(bytes[])"));
    bytes4 internal constant WETH_WITHDRAW = bytes4(keccak256("withdraw(uint256)"));
    bytes4 internal constant GMX_CANCEL_DEPOSIT = bytes4(keccak256("cancelDeposit(bytes32)"));
    bytes4 internal constant GMX_CANCEL_WITHDRAWAL = bytes4(keccak256("cancelWithdrawal(bytes32)"));
    uint256 internal constant CONVEX_PID = 7;
    uint256 internal constant FLUID_NFT_ID = 9;

    ProdReader2 internal reader;
    address internal CURVE_META_REGISTRY = makeAddr("curveMetaRegistry");
    address internal CONVEX_META_REGISTRY = makeAddr("convexMetaRegistry");
    address internal CONVEX_BOOSTER = makeAddr("convexBooster");
    address internal STAKEDAO_META_REGISTRY = makeAddr("stakeDaoMetaRegistry");
    address internal STAKEDAO_ACCOUNTANT = makeAddr("stakeDaoAccountant");
    address internal PENDLE_ROUTER = makeAddr("pendleRouter");
    address internal PENDLE_ORACLE = makeAddr("pendleOracle");
    address internal PENDLE_MARKET_FACTORY = makeAddr("pendleMarketFactory");
    address internal PENDLE_MARKET_FACTORY_V3 = makeAddr("pendleMarketFactoryV3");
    address internal PENDLE_MARKET_FACTORY_V4 = makeAddr("pendleMarketFactoryV4");
    address internal PENDLE_MARKET_FACTORY_V5 = makeAddr("pendleMarketFactoryV5");
    address internal PENDLE_MARKET_FACTORY_V6 = makeAddr("pendleMarketFactoryV6");
    address internal PENDLE_GAUGE_CONTROLLER = makeAddr("pendleGaugeController");
    address internal FLUID_LENDING_RESOLVER = makeAddr("fluidLendingResolver");
    address internal FLUID_VAULT_RESOLVER = makeAddr("fluidVaultResolver");
    address internal GMX_DATA_STORE = makeAddr("gmxDataStore");
    address internal GMX_READER = makeAddr("gmxReader");
    address internal GMX_ROUTER = makeAddr("gmxExchangeRouter");
    address internal GMX_APPROVAL_ROUTER = makeAddr("gmxRouter");
    address internal CURVE_POOL = makeAddr("curvePool");
    address internal CONVEX_REWARD_POOL = makeAddr("convexRewardPool");
    address internal STAKEDAO_VAULT = makeAddr("stakeDaoRewardVault");
    address internal PENDLE_MARKET = makeAddr("pendleMarket");
    address internal FTOKEN = makeAddr("fluidFToken");
    address internal FLUID_T1_VAULT = makeAddr("fluidT1Vault");
    address internal GMX_MARKET = makeAddr("gmxMarket");

    function setUp() public {
        ProtectorParams memory params = ProtectorParams(MainTokenKind.USDC, 0, 0, 0, 0, 0, type(uint128).max);
        _deployTokens(params);
        address[19] memory protocolAddresses = _protocolAddresses();
        reader = _deployReader(protocolAddresses);
        routedReader = IProtocolReaderV2(address(reader));
        for (uint256 i = 0; i < protocolAddresses.length; i++) {
            vm.etch(protocolAddresses[i], hex"00");
        }
        address[7] memory positionAddresses = [
            CURVE_POOL,
            CONVEX_REWARD_POOL,
            STAKEDAO_VAULT,
            PENDLE_MARKET,
            FTOKEN,
            FLUID_T1_VAULT,
            GMX_MARKET
        ];
        for (uint256 i = 0; i < positionAddresses.length; i++) {
            vm.etch(positionAddresses[i], hex"00");
        }

        IProtocolReaderV2[] memory readers = new IProtocolReaderV2[](1);
        readers[0] = IProtocolReaderV2(address(reader));
        bytes32[] memory permissions = new bytes32[](1);
        permissions[0] = bytes32(type(uint256).max);
        Config memory config = _buildConfig(params, readers, permissions);
        config.action_lock_seconds = 1;
        protector = new ProtectorV3(config);
        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector))).toggleActiveState("");
    }

    function test_Constructor_StoresEveryProtocolAddress() public view {
        assertEq(address(reader.CURVE_META_REGISTRY()), CURVE_META_REGISTRY);
        assertEq(address(reader.CONVEX_META_REGISTRY()), CONVEX_META_REGISTRY);
        assertEq(reader.CONVEX_BOOSTER(), CONVEX_BOOSTER);
        assertEq(address(reader.STAKEDAO_META_REGISTRY()), STAKEDAO_META_REGISTRY);
        assertEq(address(reader.STAKEDAO_ACCOUNTANT()), STAKEDAO_ACCOUNTANT);
        assertEq(reader.PENDLE_ROUTER(), PENDLE_ROUTER);
        assertEq(address(reader.PENDLE_ORACLE()), PENDLE_ORACLE);
        assertEq(reader.PENDLE_MARKET_FACTORY(), PENDLE_MARKET_FACTORY);
        assertEq(reader.PENDLE_MARKET_FACTORY_V3(), PENDLE_MARKET_FACTORY_V3);
        assertEq(reader.PENDLE_MARKET_FACTORY_V4(), PENDLE_MARKET_FACTORY_V4);
        assertEq(reader.PENDLE_MARKET_FACTORY_V5(), PENDLE_MARKET_FACTORY_V5);
        assertEq(reader.PENDLE_MARKET_FACTORY_V6(), PENDLE_MARKET_FACTORY_V6);
        assertEq(reader.PENDLE_GAUGE_CONTROLLER(), PENDLE_GAUGE_CONTROLLER);
        assertEq(address(reader.FLUID_LENDING_RESOLVER()), FLUID_LENDING_RESOLVER);
        assertEq(address(reader.FLUID_VAULT_RESOLVER()), FLUID_VAULT_RESOLVER);
        assertEq(address(reader.GMX_DATA_STORE()), GMX_DATA_STORE);
        assertEq(address(reader.GMX_READER()), GMX_READER);
        assertEq(reader.GMX_ROUTER(), GMX_ROUTER);
        assertEq(reader.GMX_APPROVAL_ROUTER(), GMX_APPROVAL_ROUTER);
    }

    function test_GetLibraryInfo_ListsTheIndexMap() public view {
        string[] memory info = reader.getLibraryInfo();

        assertEq(info.length, 9);
        assertEq(info[0], "0-0 StakeDAORewardsLibrary");
        assertEq(info[1], "1-32 CurveLibrary");
        assertEq(info[2], "33-64 ConvexDepositLibrary");
        assertEq(info[3], "65-96 ConvexRewardsLibrary");
        assertEq(info[4], "97-128 StakeDAOVaultLibrary");
        assertEq(info[5], "129-160 PendleLibrary");
        assertEq(info[6], "161-176 FluidFTokenLibrary");
        assertEq(info[7], "177-192 FluidVaultT1Library");
        assertEq(info[8], "193-208 GmxLibrary");
    }

    function test_GetActionTypeBySelector_StakeDaoRewardsSlotClaimsAtTheRegisteredAccountant() public {
        address controller = makeAddr("stakeDaoProtocolController");
        vm.etch(controller, hex"00");
        vm.mockCall(
            STAKEDAO_ACCOUNTANT,
            abi.encodeWithSelector(IAccountant.PROTOCOL_CONTROLLER.selector),
            abi.encode(controller)
        );
        vm.mockCall(
            STAKEDAO_ACCOUNTANT,
            abi.encodeWithSelector(IAccountant.PROTOCOL_ID.selector),
            abi.encode(bytes4(0x11223344))
        );
        vm.mockCall(
            controller,
            abi.encodeCall(IProtocolController.accountant, (bytes4(0x11223344))),
            abi.encode(STAKEDAO_ACCOUNTANT)
        );

        _assertSelectorRoute(
            0,
            IAccountant.claim.selector,
            ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE,
            STAKEDAO_ACCOUNTANT,
            STAKEDAO_ACCOUNTANT
        );
        _assertSelectorNotAllowed(1, IAccountant.claim.selector);
    }

    function test_GetActionTypeBySelector_RangesRouteAtBothEnds() public {
        _storeRangeData();

        _assertSelectorRoute(
            1, CURVE_ADD_LIQUIDITY_TWO, ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT, CURVE_POOL, CURVE_POOL
        );
        _assertSelectorRoute(
            32, CURVE_ADD_LIQUIDITY_TWO, ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT, CURVE_POOL, CURVE_POOL
        );
        _assertSelectorRoute(
            33, IStaker.deposit.selector, ActionType.CALLDATA_VERIFICATION_NEEDED, CONVEX_BOOSTER, CONVEX_BOOSTER
        );
        _assertSelectorRoute(
            64, IStaker.deposit.selector, ActionType.CALLDATA_VERIFICATION_NEEDED, CONVEX_BOOSTER, CONVEX_BOOSTER
        );
        _assertSelectorRoute(
            65,
            IRewardContract.getReward.selector,
            ActionType.ALLOWED_WITH_BALANCE_ROUNDING,
            CONVEX_REWARD_POOL,
            CONVEX_REWARD_POOL
        );
        _assertSelectorRoute(
            96,
            IRewardContract.getReward.selector,
            ActionType.ALLOWED_WITH_BALANCE_ROUNDING,
            CONVEX_REWARD_POOL,
            CONVEX_REWARD_POOL
        );
        _assertSelectorRoute(
            97, IERC4626.deposit.selector, ActionType.CALLDATA_VERIFICATION_NEEDED, STAKEDAO_VAULT, STAKEDAO_VAULT
        );
        _assertSelectorRoute(
            128, IERC4626.deposit.selector, ActionType.CALLDATA_VERIFICATION_NEEDED, STAKEDAO_VAULT, STAKEDAO_VAULT
        );
        _assertSelectorRoute(
            129,
            IPActionSwapPTV3.swapExactTokenForPt.selector,
            ActionType.CALLDATA_VERIFICATION_NEEDED,
            PENDLE_ROUTER,
            PENDLE_ROUTER
        );
        _assertSelectorRoute(
            160,
            IPActionSwapPTV3.swapExactPtForToken.selector,
            ActionType.CALLDATA_VERIFICATION_NEEDED,
            PENDLE_ROUTER,
            PENDLE_ROUTER
        );
        _assertSelectorRoute(161, FTOKEN_DEPOSIT, ActionType.CALLDATA_VERIFICATION_NEEDED, FTOKEN, FTOKEN);
        _assertSelectorRoute(176, FTOKEN_DEPOSIT, ActionType.CALLDATA_VERIFICATION_NEEDED, FTOKEN, FTOKEN);
        _assertSelectorRoute(
            177, FLUID_T1_OPERATE, ActionType.CALLDATA_VERIFICATION_NEEDED, FLUID_T1_VAULT, FLUID_T1_VAULT
        );
        _assertSelectorRoute(
            192, FLUID_T1_OPERATE, ActionType.CALLDATA_VERIFICATION_NEEDED, FLUID_T1_VAULT, FLUID_T1_VAULT
        );
        _assertSelectorRoute(
            193, GMX_MULTICALL, ActionType.CALLDATA_VERIFICATION_NEEDED, GMX_ROUTER, GMX_APPROVAL_ROUTER
        );
        _assertSelectorRoute(
            208, GMX_MULTICALL, ActionType.CALLDATA_VERIFICATION_NEEDED, GMX_ROUTER, GMX_APPROVAL_ROUTER
        );
        // the cancel of the Protector's own GMX request goes to the calldata check of the GMX range
        _assertSelectorRoute(
            193, GMX_CANCEL_DEPOSIT, ActionType.CALLDATA_VERIFICATION_NEEDED, GMX_ROUTER, GMX_APPROVAL_ROUTER
        );
        _assertSelectorRoute(
            208, GMX_CANCEL_WITHDRAWAL, ActionType.CALLDATA_VERIFICATION_NEEDED, GMX_ROUTER, GMX_APPROVAL_ROUTER
        );
    }

    function test_GetActionTypeBySelector_GmxSlotUnwrapsTheProtectorWeth() public {
        _storeReaderData(IProtocolReaderV2(address(reader)), 193, abi.encode(GMX_MARKET));

        _assertSelectorRoute(
            193, WETH_WITHDRAW, ActionType.ALLOWED_WITHOUT_BALANCE_CHANGE, address(weth), address(weth)
        );
    }

    function test_GetActionTypeBySelector_RangesStopAtTheirEnds() public {
        _storeRangeData();

        _assertSelectorNotAllowed(32, IStaker.deposit.selector);
        _assertSelectorNotAllowed(33, CURVE_ADD_LIQUIDITY_TWO);
        _assertSelectorNotAllowed(64, IRewardContract.getReward.selector);
        _assertSelectorNotAllowed(65, IStaker.deposit.selector);
        _assertSelectorNotAllowed(96, IERC4626.deposit.selector);
        _assertSelectorNotAllowed(97, IRewardContract.getReward.selector);
        _assertSelectorNotAllowed(128, IPActionSwapPTV3.swapExactTokenForPt.selector);
        _assertSelectorNotAllowed(129, IERC4626.deposit.selector);
        _assertSelectorNotAllowed(160, FTOKEN_DEPOSIT);
        _assertSelectorNotAllowed(161, IPActionSwapPTV3.swapExactTokenForPt.selector);
        _assertSelectorNotAllowed(176, FLUID_T1_OPERATE);
        _assertSelectorNotAllowed(177, FTOKEN_DEPOSIT);
        _assertSelectorNotAllowed(192, GMX_MULTICALL);
        _assertSelectorNotAllowed(193, FLUID_T1_OPERATE);
        _assertSelectorNotAllowed(209, GMX_MULTICALL);
        _assertSelectorNotAllowed(255, GMX_MULTICALL);
    }

    function test_GetActionTypeBySelector_RangesNeedTheSlotData() public view {
        _assertSelectorNotAllowed(1, CURVE_ADD_LIQUIDITY_TWO);
        _assertSelectorNotAllowed(65, IRewardContract.getReward.selector);
        _assertSelectorNotAllowed(97, IERC4626.deposit.selector);
        _assertSelectorNotAllowed(129, IPActionSwapPTV3.swapExactTokenForPt.selector);
        _assertSelectorNotAllowed(161, FTOKEN_DEPOSIT);
        _assertSelectorNotAllowed(177, FLUID_T1_OPERATE);
        _assertSelectorNotAllowed(193, GMX_MULTICALL);
    }

    function test_GetActionTypeByCalldata_ShortCalldataAndIndexesWithoutCalldataCheckAllowNothing() public {
        _storeRangeData();
        bytes memory curveCalldata = abi.encodeWithSelector(CURVE_ADD_LIQUIDITY_TWO, [uint256(1), uint256(1)], 0);
        bytes memory getRewardCalldata = abi.encodeCall(IRewardContract.getReward, (address(protector)));
        uint8[6] memory indexes = [0, 1, 32, 65, 96, 209];

        for (uint256 i = 0; i < indexes.length; i++) {
            _assertCalldataNotAllowed(indexes[i], curveCalldata);
            _assertCalldataNotAllowed(indexes[i], getRewardCalldata);
        }
        _assertCalldataNotAllowed(33, hex"000000");
        _assertCalldataNotAllowed(193, hex"000000");
    }

    function test_GetActionTypeByCalldata_VaultRangesRouteAtBothEnds() public {
        _storeRangeData();
        vm.mockCall(FTOKEN, abi.encodeWithSelector(IFToken.asset.selector), abi.encode(address(usdc)));
        bytes memory convexDeposit = abi.encodeCall(IStaker.deposit, (CONVEX_PID, 1));
        bytes memory stakeDaoDeposit = abi.encodeCall(IERC4626.deposit, (1, address(protector)));
        bytes memory fTokenDeposit = abi.encodeWithSelector(FTOKEN_DEPOSIT, 1, address(protector), 0);
        bytes memory t1Open = abi.encodeWithSelector(FLUID_T1_OPERATE, 0, int256(1), int256(0), address(protector));

        _assertCalldataRoute(
            33, convexDeposit, ActionType.ALLOWED_WITH_BALANCE_ROUNDING, CONVEX_BOOSTER, CONVEX_BOOSTER
        );
        _assertCalldataRoute(
            64, convexDeposit, ActionType.ALLOWED_WITH_BALANCE_ROUNDING, CONVEX_BOOSTER, CONVEX_BOOSTER
        );
        _assertCalldataRoute(
            97, stakeDaoDeposit, ActionType.ALLOWED_WITH_BALANCE_ROUNDING, STAKEDAO_VAULT, STAKEDAO_VAULT
        );
        _assertCalldataRoute(
            128, stakeDaoDeposit, ActionType.ALLOWED_WITH_BALANCE_ROUNDING, STAKEDAO_VAULT, STAKEDAO_VAULT
        );
        // an fToken deposit or withdrawal changes value only by share rounding
        _assertCalldataRoute(161, fTokenDeposit, ActionType.ALLOWED_WITH_BALANCE_ROUNDING, FTOKEN, FTOKEN);
        _assertCalldataRoute(176, fTokenDeposit, ActionType.ALLOWED_WITH_BALANCE_ROUNDING, FTOKEN, FTOKEN);
        _assertCalldataRoute(
            177, t1Open, ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT, FLUID_T1_VAULT, FLUID_T1_VAULT
        );
        _assertCalldataRoute(
            192, t1Open, ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT, FLUID_T1_VAULT, FLUID_T1_VAULT
        );
        _assertCalldataNotAllowed(65, convexDeposit);
        _assertCalldataNotAllowed(96, stakeDaoDeposit);
        _assertCalldataNotAllowed(176, t1Open);
    }

    /// @dev The resolver position is read for a withdrawal or a borrow (to check health after
    ///      it); adding collateral or repaying checks only the vault and the NFT owner.
    function test_GetActionTypeByCalldata_FluidT1ExistingPositionAsksTheVaultResolver() public {
        _storeReaderData(IProtocolReaderV2(address(reader)), 177, abi.encode(FLUID_T1_VAULT, FLUID_NFT_ID));
        vm.mockCallRevert(
            FLUID_VAULT_RESOLVER,
            abi.encodeWithSelector(IFluidLiquidityResolver.positionByNftId.selector),
            "no position"
        );
        bytes memory t1Operate =
            abi.encodeWithSelector(FLUID_T1_OPERATE, FLUID_NFT_ID, int256(-1), int256(0), address(protector));

        vm.expectCall(FLUID_VAULT_RESOLVER, abi.encodeCall(IFluidLiquidityResolver.positionByNftId, (FLUID_NFT_ID)));
        _assertCalldataNotAllowed(177, t1Operate);
    }

    function test_GetActionTypeByCalldata_PendleRangeReadsTheSlotMarket() public {
        _storeReaderData(IProtocolReaderV2(address(reader)), 129, abi.encode(PENDLE_MARKET));
        _storeReaderData(IProtocolReaderV2(address(reader)), 160, abi.encode(PENDLE_MARKET));
        address sy = makeAddr("pendleSy");
        vm.etch(sy, hex"00");
        vm.mockCall(
            PENDLE_MARKET, abi.encodeWithSelector(IPMarket.readTokens.selector), abi.encode(sy, address(1), address(2))
        );
        vm.mockCall(
            sy,
            abi.encodeWithSelector(ISYToken.assetInfo.selector),
            abi.encode(ISYToken.AssetType.TOKEN, address(usdc), uint8(6))
        );
        // the reader takes the 15-minute TWAP rate of the slot's market before it looks at the selector
        vm.mockCall(
            PENDLE_ORACLE,
            abi.encodeCall(IPendlePYLpOracle.getPtToSyRate, (PENDLE_MARKET, uint32(900))),
            abi.encode(uint256(1e18))
        );
        bytes memory unknownSwap = abi.encodeWithSelector(bytes4(0xdeadbeef), address(protector));

        vm.expectCall(PENDLE_MARKET, abi.encodeWithSelector(IPMarket.readTokens.selector), 2);
        _assertCalldataNotAllowed(129, unknownSwap);
        _assertCalldataNotAllowed(160, unknownSwap);
        _assertCalldataNotAllowed(161, unknownSwap);
    }

    /// The multicall check needs the whole GMX quote path, which the GMX group tests; the
    /// routing is checked with the cancel of the Protector's own withdrawal, which reads the request through the
    /// GMX reader and compares its market with the slot's.
    function test_GetActionTypeByCalldata_GmxRangeChecksTheMarketThroughTheGmxReader() public {
        _storeReaderData(IProtocolReaderV2(address(reader)), 193, abi.encode(GMX_MARKET));
        _storeReaderData(IProtocolReaderV2(address(reader)), 208, abi.encode(GMX_MARKET));
        bytes32 key = keccak256("gmx withdrawal key");
        Withdrawal.Props memory withdrawal;
        withdrawal.addresses.account = address(protector);
        withdrawal.addresses.market = GMX_MARKET;
        vm.mockCall(GMX_READER, abi.encodeCall(IReader.getWithdrawal, (GMX_DATA_STORE, key)), abi.encode(withdrawal));
        bytes memory cancel = abi.encodeWithSelector(GMX_CANCEL_WITHDRAWAL, key);

        vm.expectCall(GMX_READER, abi.encodeCall(IReader.getWithdrawal, (GMX_DATA_STORE, key)), 2);
        _assertCalldataRoute(193, cancel, ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE, GMX_ROUTER, address(0));
        _assertCalldataRoute(208, cancel, ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE, GMX_ROUTER, address(0));
        _assertCalldataNotAllowed(209, cancel);
    }

    function test_CheckReaderData_SingleSlotAndUnusedIndexesRejectData() public view {
        assertFalse(reader.checkReaderData(protector, 0, abi.encode(STAKEDAO_ACCOUNTANT)));
        for (uint256 i = 209; i < 256; i++) {
            assertFalse(reader.checkReaderData(protector, uint8(i), abi.encode(GMX_MARKET)));
            assertFalse(reader.checkReaderData(protector, uint8(i), hex"00"));
        }
    }

    function test_CheckReaderData_UniquenessScanMatchesEachRange() public {
        uint8[6] memory firsts = [1, 33, 65, 97, 161, 193];
        uint8[6] memory lasts = [32, 64, 96, 128, 176, 208];
        _expectReaderDataReads(0, 0);
        _expectReaderDataReads(209, 0);
        for (uint256 i = 0; i < firsts.length; i++) {
            _expectReaderDataReads(firsts[i], 0);
            _expectReaderDataReads(firsts[i] + 1, 1);
            _expectReaderDataReads(lasts[i], 1);
        }

        for (uint256 i = 0; i < firsts.length; i++) {
            bytes memory payload = firsts[i] == 33 ? abi.encode(CONVEX_PID) : abi.encode(address(0));
            assertFalse(reader.checkReaderData(protector, firsts[i], payload));
        }
    }

    function test_CheckReaderData_ConvexDepositRangeAsksTheBooster() public {
        vm.expectCall(CONVEX_BOOSTER, abi.encodeWithSignature("poolInfo(uint256)", CONVEX_PID));

        assertFalse(reader.checkReaderData(protector, 64, abi.encode(CONVEX_PID)), "booster has no such pool");
    }

    function test_CheckReaderData_PendleRangeAsksTheMarketFactory() public {
        vm.mockCallRevert(PENDLE_MARKET, abi.encodeWithSelector(IPMarket.factory.selector), "not a market");

        vm.expectCall(PENDLE_MARKET, abi.encodeWithSelector(IPMarket.factory.selector), 2);
        assertFalse(reader.checkReaderData(protector, 129, abi.encode(PENDLE_MARKET)));
        assertFalse(reader.checkReaderData(protector, 160, abi.encode(PENDLE_MARKET)));
    }

    function test_CheckReaderData_FluidT1RangeAsksTheVaultResolver() public {
        vm.mockCallRevert(
            FLUID_VAULT_RESOLVER,
            abi.encodeWithSelector(IFluidLiquidityResolver.positionByNftId.selector),
            "no position"
        );

        vm.expectCall(FLUID_VAULT_RESOLVER, abi.encodeCall(IFluidLiquidityResolver.positionByNftId, (FLUID_NFT_ID)), 2);
        assertFalse(reader.checkReaderData(protector, 177, abi.encode(FLUID_T1_VAULT, FLUID_NFT_ID)));
        assertFalse(reader.checkReaderData(protector, 192, abi.encode(FLUID_T1_VAULT, FLUID_NFT_ID)));
    }

    function test_GetTokenBalances_NoActiveSlotReadsNothing() public view {
        (IERC20Extended[] memory tokens,,) = reader.getTokenBalances(protector, bytes32(0));

        assertEq(tokens.length, 0);
    }

    function test_GetActionTypeBySelector_EverySlotAfterFluidThrough208RoutesToGmx() public {
        for (uint8 slot = 193; slot <= 208; slot++) {
            _storeReaderData(IProtocolReaderV2(address(reader)), slot, abi.encode(GMX_MARKET));
            _assertSelectorRoute(
                slot, GMX_MULTICALL, ActionType.CALLDATA_VERIFICATION_NEEDED, GMX_ROUTER, GMX_APPROVAL_ROUTER
            );
        }
    }

    function test_GetTokenBalances_EachRangeIsReadByItsLibrary() public {
        uint8[16] memory indexes = [1, 32, 33, 64, 65, 96, 97, 128, 129, 160, 161, 176, 177, 192, 193, 208];
        string[8] memory tags = [
            string("CRV: data"),
            "CVX: data",
            "CVXR: data",
            "SDAO: data",
            "PDL: data",
            "FTKN: data",
            "FLT1: data",
            "GMX: data"
        ];

        for (uint256 i = 0; i < indexes.length; i++) {
            _storeReaderData(IProtocolReaderV2(address(reader)), indexes[i], hex"01");
            vm.expectRevert(bytes(tags[i / 2]));
            reader.getTokenBalances(protector, bytes32(uint256(1) << indexes[i]));
            _storeReaderData(IProtocolReaderV2(address(reader)), indexes[i], "");
        }
    }

    function test_GetTokenBalances_RewardsFlagAndFlagsAfterLastRangeAreIgnored() public {
        bytes32 flags = bytes32(uint256(1));
        for (uint256 i = 209; i < 256; i++) {
            flags |= bytes32(uint256(1) << i);
        }
        _storeReaderData(IProtocolReaderV2(address(reader)), 0, hex"01");
        _storeReaderData(IProtocolReaderV2(address(reader)), 209, hex"01");

        (IERC20Extended[] memory tokens,,) = reader.getTokenBalances(protector, flags);

        assertEq(tokens.length, 0);
    }

    function test_ReaderData_IsReadUnderTheReaderAddressWhenRegisteredDirectly() public {
        _storeReaderData(IProtocolReaderV2(makeAddr("otherReader")), 1, hex"01");
        (IERC20Extended[] memory tokens,,) = reader.getTokenBalances(protector, bytes32(uint256(1) << 1));
        assertEq(tokens.length, 0, "another reader's data is not seen");

        _storeReaderData(IProtocolReaderV2(address(reader)), 1, hex"01");
        vm.expectRevert(bytes("CRV: data"));
        reader.getTokenBalances(protector, bytes32(uint256(1) << 1));
    }

    function _storeRangeData() internal {
        IProtocolReaderV2 readerKey = IProtocolReaderV2(address(reader));
        uint8[2] memory curve = [1, 32];
        for (uint256 i = 0; i < 2; i++) {
            _storeReaderData(readerKey, curve[i], abi.encode(CURVE_POOL));
            _storeReaderData(readerKey, curve[i] + 32, abi.encode(CONVEX_PID));
            _storeReaderData(readerKey, curve[i] + 64, abi.encode(CONVEX_REWARD_POOL));
            _storeReaderData(readerKey, curve[i] + 96, abi.encode(STAKEDAO_VAULT));
            _storeReaderData(readerKey, curve[i] + 128, abi.encode(PENDLE_MARKET));
        }
        uint8[2] memory sixteen = [161, 176];
        for (uint256 i = 0; i < 2; i++) {
            _storeReaderData(readerKey, sixteen[i], abi.encode(FTOKEN));
            _storeReaderData(readerKey, sixteen[i] + 16, abi.encode(FLUID_T1_VAULT, uint256(0)));
            _storeReaderData(readerKey, sixteen[i] + 32, abi.encode(GMX_MARKET));
        }
        _storeReaderData(readerKey, 209, abi.encode(GMX_MARKET));
        _storeReaderData(readerKey, 255, abi.encode(GMX_MARKET));
    }

    function _protocolAddresses() internal view returns (address[19] memory) {
        return [
            CURVE_META_REGISTRY,
            CONVEX_META_REGISTRY,
            CONVEX_BOOSTER,
            STAKEDAO_META_REGISTRY,
            STAKEDAO_ACCOUNTANT,
            PENDLE_ROUTER,
            PENDLE_ORACLE,
            PENDLE_MARKET_FACTORY,
            PENDLE_MARKET_FACTORY_V3,
            PENDLE_MARKET_FACTORY_V4,
            PENDLE_MARKET_FACTORY_V5,
            PENDLE_MARKET_FACTORY_V6,
            PENDLE_GAUGE_CONTROLLER,
            FLUID_LENDING_RESOLVER,
            FLUID_VAULT_RESOLVER,
            GMX_DATA_STORE,
            GMX_READER,
            GMX_ROUTER,
            GMX_APPROVAL_ROUTER
        ];
    }

    function _deployReader(address[19] memory protocolAddresses) internal returns (ProdReader2 deployed) {
        bytes memory initCode = abi.encodePacked(type(ProdReader2).creationCode, abi.encode(protocolAddresses));
        assembly { deployed := create(0, add(initCode, 32), mload(initCode)) }
    }
}
