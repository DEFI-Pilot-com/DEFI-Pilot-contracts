// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ProtectorV3, ProtectorExtension, Config, ProtocolAction, ActionType} from "../../../src/ProtectorV3.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {ICompoundConfigurator, CompoundConfiguration} from "../../../src/interfaces/compound/ICompoundConfigurator.sol";
import {ICometRewards} from "../../../src/interfaces/compound/ICometRewards.sol";
import {IComet} from "../../../src/interfaces/compound/IComet.sol";
import {IAssetList} from "../../../src/interfaces/compound/IAssetList.sol";
import {MarketParams} from "../../../src/interfaces/morpho/IMorphoMarket.sol";
import {IMorphoVault} from "../../../src/interfaces/morpho/IMorphoVault.sol";
import {IUniswapV2Factory} from "../../../src/interfaces/uniswap/v2/IUniswapV2Factory.sol";
import {INonfungiblePositionManager} from "../../../src/interfaces/uniswap/INonfungiblePositionManager.sol";
import {
    INonfungiblePositionManager as IPancakePositionManager
} from "../../../src/interfaces/pancake/interfaces/INonfungiblePositionManager.sol";
import {IMasterChefV3} from "../../../src/interfaces/pancake/IMasterChefV3.sol";
import {IAaveDataProvider} from "../../../src/interfaces/aave/IAaveDataProvider.sol";
import {IGenericSwapFacetV3} from "../../../src/interfaces/lifi/IGenericSwapFacetV3.sol";
import {ProdReader1} from "../../../src/protocolReaders/ProdReader1.sol";
import {MainTokenKind, ProtectorParams} from "../../helpers/MockProtectorTestBase.sol";
import {MockToken} from "../../helpers/MockToken.sol";
import {ProdReaderTestBase} from "./ProdReaderTestBase.sol";

contract ProdReader1RoutingTest is ProdReaderTestBase {
    bytes4 internal constant PERMIT2_APPROVE = bytes4(keccak256("approve(address,address,uint160,uint48)"));
    bytes4 internal constant ROUTER_EXECUTE = bytes4(keccak256("execute(bytes,bytes[])"));
    bytes4 internal constant AAVE_SUPPLY = bytes4(keccak256("supply(address,uint256,address,uint16)"));
    bytes4 internal constant WRAPPED_NATIVE_DEPOSIT = bytes4(keccak256("deposit()"));
    bytes4 internal constant MERKL_CLAIM = bytes4(keccak256("claim(address[],address[],uint256[],bytes32[][])"));
    bytes4 internal constant MORPHO_FLASH_LOAN = bytes4(keccak256("flashLoan(address,uint256,bytes)"));
    bytes4 internal constant COMET_SUPPLY = bytes4(keccak256("supply(address,uint256)"));
    bytes4 internal constant MORPHO_SUPPLY =
        bytes4(keccak256("supply((address,address,address,address,uint256),uint256,uint256,address,bytes)"));
    bytes4 internal constant EARN_DEPOSIT = bytes4(keccak256("deposit(uint256,address)"));
    bytes4 internal constant V2_ADD_LIQUIDITY =
        bytes4(keccak256("addLiquidity(address,address,uint256,uint256,uint256,uint256,address,uint256)"));
    bytes4 internal constant V4_MODIFY_LIQUIDITIES = bytes4(keccak256("modifyLiquidities(bytes,uint256)"));
    uint256 internal constant TOKEN_ID = 5;

    ProdReader1 internal reader;
    address internal AAVE_DATA_PROVIDER = makeAddr("aaveDataProvider");
    address internal AAVE_POOL = makeAddr("aavePool");
    address internal UNISWAP_ROUTER = makeAddr("uniswapUniversalRouter");
    address internal PERMIT2 = makeAddr("permit2");
    address internal WRAPPED_NATIVE = makeAddr("wrappedNative");
    address internal COMPOUND_CONFIGURATOR = makeAddr("compoundConfigurator");
    address internal COMPOUND_REWARDS = makeAddr("compoundRewards");
    address internal MERKL_DISTRIBUTOR = makeAddr("merklDistributor");
    address internal MORPHO = makeAddr("morpho");
    address internal MORPHO_VAULT_V2_FACTORY = makeAddr("morphoVaultV2Factory");
    address internal UNISWAP_V2_FACTORY = makeAddr("uniswapV2Factory");
    address internal UNISWAP_V2_ROUTER = makeAddr("uniswapV2Router02");
    address internal UNISWAP_V3_POSITION_MANAGER = makeAddr("uniswapV3PositionManager");
    address internal UNISWAP_V4_POSITION_MANAGER = makeAddr("uniswapV4PositionManager");
    address internal UNISWAP_V4_POOL_MANAGER = makeAddr("uniswapV4PoolManager");
    address internal PANCAKE_POSITION_MANAGER = makeAddr("pancakePositionManager");
    address internal PANCAKE_MASTER_CHEF = makeAddr("pancakeMasterChefV3");
    address internal PANCAKE_CAKE = makeAddr("cake");
    address internal PANCAKE_ROUTER = makeAddr("pancakeUniversalRouter");
    address internal PANCAKE_PERMIT2 = makeAddr("pancakePermit2");
    address internal LIFI_DIAMOND = makeAddr("lifiDiamond");
    address internal COMET = makeAddr("comet");
    address internal EARN_VAULT = makeAddr("morphoEarnVault");
    address internal V2_PAIR = makeAddr("uniswapV2Pair");
    MarketParams internal marketParams;

    function setUp() public {
        ProtectorParams memory params = ProtectorParams(MainTokenKind.USDC, 0, 0, 0, 0, 0, type(uint128).max);
        _deployTokens(params);
        address[21] memory protocolAddresses = _protocolAddresses();
        bytes memory initCode = abi.encodePacked(type(ProdReader1).creationCode, abi.encode(protocolAddresses));
        address deployed;
        assembly { deployed := create(0, add(initCode, 32), mload(initCode)) }
        reader = ProdReader1(deployed);
        routedReader = IProtocolReaderV2(address(reader));
        for (uint256 i = 0; i < protocolAddresses.length; i++) {
            vm.etch(protocolAddresses[i], hex"00");
        }
        vm.etch(COMET, hex"00");
        vm.etch(EARN_VAULT, hex"00");
        vm.etch(V2_PAIR, hex"00");

        IProtocolReaderV2[] memory readers = new IProtocolReaderV2[](1);
        readers[0] = IProtocolReaderV2(address(reader));
        bytes32[] memory permissions = new bytes32[](1);
        permissions[0] = bytes32(type(uint256).max);
        Config memory config = _buildConfig(params, readers, permissions);
        config.action_lock_seconds = 1;
        protector = new ProtectorV3(config);
        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector))).toggleActiveState("");
        marketParams = MarketParams(address(usdc), address(weth), makeAddr("oracle"), makeAddr("irm"), 0.86e18);
    }

    function test_Constructor_StoresEveryProtocolAddress() public view {
        assertEq(reader.AAVE_CONTRACT(), AAVE_POOL);
        assertEq(reader.UNISWAP_UNIVERSAL_ROUTER(), UNISWAP_ROUTER);
        assertEq(reader.PERMIT2(), PERMIT2);
        assertEq(reader.WRAPPED_NATIVE(), WRAPPED_NATIVE);
        assertEq(address(reader.COMPOUND_CONFIGURATOR()), COMPOUND_CONFIGURATOR);
        assertEq(reader.COMPOUND_REWARDS(), COMPOUND_REWARDS);
        assertEq(reader.MERKL_DISTRIBUTOR(), MERKL_DISTRIBUTOR);
        assertEq(address(reader.MORPHO_MARKET()), MORPHO);
        assertEq(address(reader.MORPHO_VAULT_V2_FACTORY()), MORPHO_VAULT_V2_FACTORY);
        assertEq(address(reader.UNISWAP_V2_FACTORY()), UNISWAP_V2_FACTORY);
        assertEq(reader.UNISWAP_V2_ROUTER02(), UNISWAP_V2_ROUTER);
        assertEq(reader.UNISWAP_NONFUNGIBLE_POSITION_MANAGER(), UNISWAP_V3_POSITION_MANAGER);
        assertEq(reader.UNISWAP_V4_POSITION_MANAGER(), UNISWAP_V4_POSITION_MANAGER);
        assertEq(address(reader.UNISWAP_V4_POOL_MANAGER()), UNISWAP_V4_POOL_MANAGER);
        assertEq(reader.PANCAKE_NONFUNGIBLE_POSITION_MANAGER(), PANCAKE_POSITION_MANAGER);
        assertEq(reader.PANCAKE_MASTER_CHEF_V3(), PANCAKE_MASTER_CHEF);
        assertEq(reader.PANCAKE_CAKE(), PANCAKE_CAKE);
        assertEq(reader.PANCAKE_UNIVERSAL_ROUTER(), PANCAKE_ROUTER);
        assertEq(reader.PANCAKE_PERMIT2(), PANCAKE_PERMIT2);
        assertEq(reader.LIFI_DIAMOND(), LIFI_DIAMOND);
    }

    function test_GetLibraryInfo_ListsTheIndexMap() public view {
        string[] memory info = reader.getLibraryInfo();

        assertEq(info.length, 17);
        assertEq(info[0], "0-0 Permit2Library");
        assertEq(info[1], "1-1 UniswapUniversalSwapRouterLibrary");
        assertEq(info[2], "2-2 AaveLibrary");
        assertEq(info[3], "3-3 NativeUnWrapLibrary");
        assertEq(info[4], "4-4 CompoundRewardsLibrary");
        assertEq(info[5], "5-5 MerklLibrary");
        assertEq(info[6], "6-6 MorphoMarketLibrary (flashLoan)");
        assertEq(info[7], "7-7 PancakeUniversalSwapRouterLibrary");
        assertEq(info[8], "8-8 Permit2Library (Pancake router)");
        assertEq(info[9], "9-9 LiFiLibrary");
        assertEq(info[10], "10-25 CompoundCometLibrary");
        assertEq(info[11], "26-41 MorphoMarketLibrary");
        assertEq(info[12], "42-57 MorphoEarnLibrary");
        assertEq(info[13], "58-73 UniswapV2Pool");
        assertEq(info[14], "74-105 UniswapV3PoolLibrary");
        assertEq(info[15], "106-137 UniswapV4PoolLibrary");
        assertEq(info[16], "138-169 PancakeLibrary");
    }

    function test_GetActionTypeBySelector_SingleSlotIndexes() public view {
        _assertSelectorRoute(0, PERMIT2_APPROVE, ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE, PERMIT2, PERMIT2);
        _assertSelectorRoute(1, ROUTER_EXECUTE, ActionType.CALLDATA_VERIFICATION_NEEDED, UNISWAP_ROUTER, PERMIT2);
        _assertSelectorRoute(2, AAVE_SUPPLY, ActionType.CALLDATA_VERIFICATION_NEEDED, AAVE_POOL, AAVE_POOL);
        _assertSelectorRoute(
            3, WRAPPED_NATIVE_DEPOSIT, ActionType.ALLOWED_WITHOUT_BALANCE_CHANGE, WRAPPED_NATIVE, WRAPPED_NATIVE
        );
        _assertSelectorRoute(
            4,
            ICometRewards.claim.selector,
            ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE,
            COMPOUND_REWARDS,
            COMPOUND_REWARDS
        );
        _assertSelectorRoute(
            5, MERKL_CLAIM, ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE, MERKL_DISTRIBUTOR, MERKL_DISTRIBUTOR
        );
        _assertSelectorRoute(6, MORPHO_FLASH_LOAN, ActionType.CALLDATA_VERIFICATION_NEEDED, MORPHO, MORPHO);
        _assertSelectorRoute(
            7, ROUTER_EXECUTE, ActionType.CALLDATA_VERIFICATION_NEEDED, PANCAKE_ROUTER, PANCAKE_PERMIT2
        );
        _assertSelectorRoute(
            8, PERMIT2_APPROVE, ActionType.ALLOWED_WITHOUT_BALANCE_DECREASE, PANCAKE_PERMIT2, PANCAKE_PERMIT2
        );
        _assertSelectorRoute(
            9,
            IGenericSwapFacetV3.swapTokensSingleV3ERC20ToERC20.selector,
            ActionType.CALLDATA_VERIFICATION_NEEDED,
            LIFI_DIAMOND,
            LIFI_DIAMOND
        );
    }

    function test_GetActionTypeBySelector_SingleSlotIndexesRejectOtherSlotsSelectors() public view {
        _assertSelectorNotAllowed(0, ROUTER_EXECUTE);
        _assertSelectorNotAllowed(1, PERMIT2_APPROVE);
        _assertSelectorNotAllowed(2, ROUTER_EXECUTE);
        _assertSelectorNotAllowed(3, AAVE_SUPPLY);
        _assertSelectorNotAllowed(5, ICometRewards.claim.selector);
        _assertSelectorNotAllowed(6, MORPHO_SUPPLY);
        _assertSelectorNotAllowed(9, ROUTER_EXECUTE);
    }

    function test_GetActionTypeBySelector_UnusedIndexesAllowNothing() public {
        _storeReaderData(IProtocolReaderV2(address(reader)), 170, abi.encode(COMET));
        _storeReaderData(IProtocolReaderV2(address(reader)), 171, abi.encode(COMET));
        bytes4[11] memory selectors = [
            PERMIT2_APPROVE,
            ROUTER_EXECUTE,
            AAVE_SUPPLY,
            WRAPPED_NATIVE_DEPOSIT,
            MERKL_CLAIM,
            MORPHO_FLASH_LOAN,
            COMET_SUPPLY,
            EARN_DEPOSIT,
            INonfungiblePositionManager.mint.selector,
            V4_MODIFY_LIQUIDITIES,
            IMasterChefV3.harvest.selector
        ];
        uint8[4] memory unusedIndexes = [170, 171, 254, 255];

        for (uint256 i = 0; i < unusedIndexes.length; i++) {
            for (uint256 j = 0; j < selectors.length; j++) {
                _assertSelectorNotAllowed(unusedIndexes[i], selectors[j]);
            }
        }
    }

    function test_GetActionTypeBySelector_ReaderDataRangesRouteAtBothEnds() public {
        IProtocolReaderV2 readerKey = IProtocolReaderV2(address(reader));
        bytes32 marketId = keccak256(abi.encode(_market()));
        _storeReaderData(readerKey, 10, abi.encode(COMET));
        _storeReaderData(readerKey, 25, abi.encode(COMET));
        _storeReaderData(readerKey, 26, abi.encode(marketId));
        _storeReaderData(readerKey, 41, abi.encode(marketId));
        _storeReaderData(readerKey, 42, abi.encode(EARN_VAULT));
        _storeReaderData(readerKey, 57, abi.encode(EARN_VAULT));
        _storeReaderData(readerKey, 58, abi.encode(V2_PAIR));
        _storeReaderData(readerKey, 73, abi.encode(V2_PAIR));

        _assertSelectorRoute(10, COMET_SUPPLY, ActionType.CALLDATA_VERIFICATION_NEEDED, COMET, COMET);
        _assertSelectorRoute(25, COMET_SUPPLY, ActionType.CALLDATA_VERIFICATION_NEEDED, COMET, COMET);
        _assertSelectorRoute(26, MORPHO_SUPPLY, ActionType.CALLDATA_VERIFICATION_NEEDED, MORPHO, MORPHO);
        _assertSelectorRoute(41, MORPHO_SUPPLY, ActionType.CALLDATA_VERIFICATION_NEEDED, MORPHO, MORPHO);
        _assertSelectorRoute(42, EARN_DEPOSIT, ActionType.CALLDATA_VERIFICATION_NEEDED, EARN_VAULT, EARN_VAULT);
        _assertSelectorRoute(57, EARN_DEPOSIT, ActionType.CALLDATA_VERIFICATION_NEEDED, EARN_VAULT, EARN_VAULT);
        _assertSelectorRoute(
            58, V2_ADD_LIQUIDITY, ActionType.CALLDATA_VERIFICATION_NEEDED, UNISWAP_V2_ROUTER, UNISWAP_V2_ROUTER
        );
        _assertSelectorRoute(
            73, V2_ADD_LIQUIDITY, ActionType.CALLDATA_VERIFICATION_NEEDED, UNISWAP_V2_ROUTER, UNISWAP_V2_ROUTER
        );
    }

    function test_GetActionTypeBySelector_ReaderDataRangesStopAtTheirEnds() public {
        IProtocolReaderV2 readerKey = IProtocolReaderV2(address(reader));
        _storeReaderData(readerKey, 9, abi.encode(COMET));
        _storeReaderData(readerKey, 26, abi.encode(COMET));
        _storeReaderData(readerKey, 25, abi.encode(COMET));
        _storeReaderData(readerKey, 42, abi.encode(EARN_VAULT));
        _storeReaderData(readerKey, 41, abi.encode(EARN_VAULT));
        _storeReaderData(readerKey, 58, abi.encode(V2_PAIR));
        _storeReaderData(readerKey, 57, abi.encode(V2_PAIR));
        _storeReaderData(readerKey, 74, abi.encode(V2_PAIR));

        _assertSelectorNotAllowed(9, COMET_SUPPLY);
        _assertSelectorNotAllowed(26, COMET_SUPPLY);
        _assertSelectorNotAllowed(25, MORPHO_SUPPLY);
        _assertSelectorNotAllowed(42, MORPHO_SUPPLY);
        _assertSelectorNotAllowed(41, EARN_DEPOSIT);
        _assertSelectorNotAllowed(58, EARN_DEPOSIT);
        _assertSelectorNotAllowed(57, V2_ADD_LIQUIDITY);
        _assertSelectorNotAllowed(74, V2_ADD_LIQUIDITY);
    }

    function test_GetActionTypeBySelector_ReaderDataRangesNeedTheSlotData() public view {
        _assertSelectorNotAllowed(10, COMET_SUPPLY);
        _assertSelectorNotAllowed(26, MORPHO_SUPPLY);
        _assertSelectorNotAllowed(42, EARN_DEPOSIT);
        _assertSelectorNotAllowed(58, V2_ADD_LIQUIDITY);
    }

    function test_GetActionTypeBySelector_PositionRangesRouteAtBothEnds() public view {
        bytes4 v3Mint = INonfungiblePositionManager.mint.selector;
        bytes4 pancakeHarvest = IMasterChefV3.harvest.selector;

        _assertSelectorRoute(74, v3Mint, ActionType.CALLDATA_VERIFICATION_NEEDED, address(0), address(0));
        _assertSelectorRoute(105, v3Mint, ActionType.CALLDATA_VERIFICATION_NEEDED, address(0), address(0));
        _assertSelectorNotAllowed(105, V4_MODIFY_LIQUIDITIES);
        _assertSelectorRoute(
            106, V4_MODIFY_LIQUIDITIES, ActionType.CALLDATA_VERIFICATION_NEEDED, address(0), address(0)
        );
        _assertSelectorRoute(
            137, V4_MODIFY_LIQUIDITIES, ActionType.CALLDATA_VERIFICATION_NEEDED, address(0), address(0)
        );
        _assertSelectorNotAllowed(106, v3Mint);
        _assertSelectorNotAllowed(137, pancakeHarvest);
        _assertSelectorRoute(138, pancakeHarvest, ActionType.CALLDATA_VERIFICATION_NEEDED, address(0), address(0));
        _assertSelectorRoute(169, pancakeHarvest, ActionType.CALLDATA_VERIFICATION_NEEDED, address(0), address(0));
        _assertSelectorNotAllowed(138, V4_MODIFY_LIQUIDITIES);
        _assertSelectorNotAllowed(170, pancakeHarvest);
    }

    function test_GetActionTypeBySelector_MorphoFlashLoanOnlyInItsOwnSlot() public {
        bytes32 marketId = keccak256(abi.encode(_market()));
        _storeReaderData(IProtocolReaderV2(address(reader)), 26, abi.encode(marketId));
        _storeReaderData(IProtocolReaderV2(address(reader)), 6, abi.encode(marketId));

        _assertSelectorRoute(6, MORPHO_FLASH_LOAN, ActionType.CALLDATA_VERIFICATION_NEEDED, MORPHO, MORPHO);
        _assertSelectorNotAllowed(6, MORPHO_SUPPLY);
        _assertSelectorNotAllowed(26, MORPHO_FLASH_LOAN);
        _assertSelectorNotAllowed(41, MORPHO_FLASH_LOAN);
    }

    function test_GetActionTypeByCalldata_ShortCalldataAllowsNothing() public {
        _storeReaderData(IProtocolReaderV2(address(reader)), 10, abi.encode(COMET));
        uint8[5] memory indexes = [1, 2, 6, 10, 74];

        for (uint256 i = 0; i < indexes.length; i++) {
            (ActionType actionType, address callee, address receiver) =
                reader.getActionTypeByCalldata(protector, indexes[i], hex"000000");
            _assertNotAllowed(actionType, callee, receiver, "three bytes of calldata");
        }
    }

    function test_GetActionTypeByCalldata_IndexesWithoutCalldataCheckAllowNothing() public view {
        bytes memory approveCalldata =
            abi.encodeWithSelector(PERMIT2_APPROVE, address(usdc), UNISWAP_ROUTER, uint160(1), uint48(1));
        bytes memory swapCalldata = _uniswapV2SwapCalldata();
        uint8[8] memory indexes = [0, 3, 4, 5, 8, 170, 171, 255];

        for (uint256 i = 0; i < indexes.length; i++) {
            (ActionType approveType, address approveCallee, address approveReceiver) =
                reader.getActionTypeByCalldata(protector, indexes[i], approveCalldata);
            (ActionType swapType, address swapCallee, address swapReceiver) =
                reader.getActionTypeByCalldata(protector, indexes[i], swapCalldata);
            _assertNotAllowed(approveType, approveCallee, approveReceiver, "permit2 approve calldata");
            _assertNotAllowed(swapType, swapCallee, swapReceiver, "router calldata");
        }
    }

    function test_GetActionTypeByCalldata_SingleSlotIndexes() public view {
        IGenericSwapFacetV3.SwapData memory lifiSwap =
            IGenericSwapFacetV3.SwapData(LIFI_DIAMOND, LIFI_DIAMOND, address(weth), address(usdc), 1, "", false);
        bytes memory lifiCalldata = abi.encodeCall(
            IGenericSwapFacetV3.swapTokensSingleV3ERC20ToERC20,
            (bytes32(0), "", "", payable(address(protector)), 1, lifiSwap)
        );
        bytes memory flashLoanCalldata = abi.encodeWithSelector(
            MORPHO_FLASH_LOAN, address(usdc), 1, abi.encodeWithSelector(ProtectorV3.performCallbackActions.selector)
        );

        _assertCalldataRoute(
            1,
            _uniswapV2SwapCalldata(),
            ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT,
            UNISWAP_ROUTER,
            PERMIT2
        );
        _assertCalldataRoute(
            2,
            abi.encodeWithSelector(AAVE_SUPPLY, address(usdc), 1, address(protector), uint16(0)),
            ActionType.ALLOWED_WITH_BALANCE_ROUNDING,
            AAVE_POOL,
            AAVE_POOL
        );
        _assertCalldataRoute(
            6, flashLoanCalldata, ActionType.ALLOWED_WITH_CALLBACK_AND_BALANCE_DELTA_LIMIT, MORPHO, MORPHO
        );
        _assertCalldataRoute(
            7,
            _uniswapV2SwapCalldata(),
            ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT,
            PANCAKE_ROUTER,
            PANCAKE_PERMIT2
        );
        _assertCalldataRoute(
            9, lifiCalldata, ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT, LIFI_DIAMOND, LIFI_DIAMOND
        );
    }

    function test_GetActionTypeByCalldata_LendingRangesRouteAtBothEnds() public {
        IProtocolReaderV2 readerKey = IProtocolReaderV2(address(reader));
        bytes32 marketId = keccak256(abi.encode(_market()));
        _storeReaderData(readerKey, 10, abi.encode(COMET));
        _storeReaderData(readerKey, 25, abi.encode(COMET));
        _storeReaderData(readerKey, 26, abi.encode(marketId));
        _storeReaderData(readerKey, 41, abi.encode(marketId));
        _storeReaderData(readerKey, 42, abi.encode(EARN_VAULT));
        _storeReaderData(readerKey, 57, abi.encode(EARN_VAULT));
        vm.mockCall(EARN_VAULT, abi.encodeWithSelector(IMorphoVault.asset.selector), abi.encode(address(usdc)));
        bytes memory cometSupply = abi.encodeWithSelector(COMET_SUPPLY, address(usdc), 1);
        bytes memory morphoSupply = abi.encodeWithSelector(MORPHO_SUPPLY, _market(), 1, 0, address(protector), "");
        bytes memory earnDeposit = abi.encodeWithSelector(EARN_DEPOSIT, 1, address(protector));

        _assertCalldataRoute(10, cometSupply, ActionType.ALLOWED_WITH_BALANCE_ROUNDING, COMET, COMET);
        _assertCalldataRoute(25, cometSupply, ActionType.ALLOWED_WITH_BALANCE_ROUNDING, COMET, COMET);
        _assertCalldataRoute(26, morphoSupply, ActionType.ALLOWED_WITH_BALANCE_ROUNDING, MORPHO, MORPHO);
        _assertCalldataRoute(41, morphoSupply, ActionType.ALLOWED_WITH_BALANCE_ROUNDING, MORPHO, MORPHO);
        _assertCalldataRoute(42, earnDeposit, ActionType.ALLOWED_WITH_BALANCE_ROUNDING, EARN_VAULT, EARN_VAULT);
        _assertCalldataRoute(57, earnDeposit, ActionType.ALLOWED_WITH_BALANCE_ROUNDING, EARN_VAULT, EARN_VAULT);
        _assertCalldataNotAllowed(9, cometSupply);
        _assertCalldataNotAllowed(26, cometSupply);
        _assertCalldataNotAllowed(42, morphoSupply);
        _assertCalldataNotAllowed(
            26,
            abi.encodeWithSelector(
                MORPHO_FLASH_LOAN, address(usdc), 1, abi.encodeWithSelector(ProtectorV3.performCallbackActions.selector)
            )
        );
    }

    function test_GetActionTypeByCalldata_PoolRangesRouteAtBothEnds() public {
        IProtocolReaderV2 readerKey = IProtocolReaderV2(address(reader));
        _storeReaderData(readerKey, 58, abi.encode(V2_PAIR));
        _storeReaderData(readerKey, 73, abi.encode(V2_PAIR));
        _storeReaderData(readerKey, 74, abi.encode(uint256(0)));
        _storeReaderData(readerKey, 105, abi.encode(uint256(0)));
        _storeReaderData(readerKey, 106, abi.encode(uint256(0)));
        _storeReaderData(readerKey, 137, abi.encode(uint256(0)));
        vm.mockCall(
            UNISWAP_V2_FACTORY,
            abi.encodeCall(IUniswapV2Factory.getPair, (address(usdc), address(weth))),
            abi.encode(V2_PAIR)
        );
        bytes memory addLiquidity = abi.encodeWithSelector(
            V2_ADD_LIQUIDITY, address(usdc), address(weth), 1, 1, 0, 0, address(protector), block.timestamp
        );
        bytes memory v3Mint = abi.encodeCall(
            INonfungiblePositionManager.mint,
            (INonfungiblePositionManager.MintParams(
                    address(usdc), address(weth), 500, -10, 10, 1, 1, 0, 0, address(protector), block.timestamp
                ))
        );
        bytes memory v4Modify = abi.encodeWithSelector(V4_MODIFY_LIQUIDITIES, abi.encode(bytes(""), new bytes[](0)), 1);
        bytes memory pancakeMint = abi.encodeCall(
            IPancakePositionManager.mint,
            (IPancakePositionManager.MintParams(
                    address(usdc), address(weth), 500, -10, 10, 1, 1, 0, 0, address(protector), block.timestamp
                ))
        );
        ActionType increaseOrDelta = ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT;

        _assertCalldataRoute(
            58, addLiquidity, ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT, UNISWAP_V2_ROUTER, UNISWAP_V2_ROUTER
        );
        _assertCalldataRoute(
            73, addLiquidity, ActionType.ALLOWED_WITH_BALANCE_DELTA_LIMIT, UNISWAP_V2_ROUTER, UNISWAP_V2_ROUTER
        );
        _assertCalldataRoute(74, v3Mint, increaseOrDelta, UNISWAP_V3_POSITION_MANAGER, UNISWAP_V3_POSITION_MANAGER);
        _assertCalldataRoute(105, v3Mint, increaseOrDelta, UNISWAP_V3_POSITION_MANAGER, UNISWAP_V3_POSITION_MANAGER);
        _assertCalldataRoute(106, v4Modify, increaseOrDelta, UNISWAP_V4_POSITION_MANAGER, PERMIT2);
        _assertCalldataRoute(137, v4Modify, increaseOrDelta, UNISWAP_V4_POSITION_MANAGER, PERMIT2);
        _assertCalldataRoute(138, pancakeMint, increaseOrDelta, PANCAKE_POSITION_MANAGER, PANCAKE_POSITION_MANAGER);
        _assertCalldataRoute(169, pancakeMint, increaseOrDelta, PANCAKE_POSITION_MANAGER, PANCAKE_POSITION_MANAGER);
        _assertCalldataNotAllowed(57, addLiquidity);
        _assertCalldataNotAllowed(74, addLiquidity);
        _assertCalldataNotAllowed(105, v4Modify);
        _assertCalldataNotAllowed(170, pancakeMint);
    }

    function test_CheckReaderData_SingleSlotAndUnusedIndexesRejectData() public view {
        bytes[3] memory payloads = [bytes(hex"00"), abi.encode(COMET), abi.encode(uint256(0), uint256(0))];
        for (uint256 i = 0; i < 10; i++) {
            for (uint256 j = 0; j < payloads.length; j++) {
                assertFalse(reader.checkReaderData(protector, uint8(i), payloads[j]));
            }
        }
        for (uint256 i = 170; i < 256; i++) {
            for (uint256 j = 0; j < payloads.length; j++) {
                assertFalse(reader.checkReaderData(protector, uint8(i), payloads[j]));
            }
        }
    }

    function test_CheckReaderData_CometRangeChecksTheConfiguredBaseToken() public {
        _mockCometConfiguration(COMET, address(usdc));
        address foreignComet = makeAddr("foreignComet");
        _mockCometConfiguration(foreignComet, makeAddr("foreignBase"));

        assertTrue(reader.checkReaderData(protector, 10, abi.encode(COMET)));
        assertTrue(reader.checkReaderData(protector, 25, abi.encode(COMET)));
        assertFalse(reader.checkReaderData(protector, 10, abi.encode(foreignComet)));
    }

    function test_CheckReaderData_CometUniquenessCoversTheWholeRangeOnly() public {
        _mockCometConfiguration(COMET, address(usdc));
        _storeReaderData(IProtocolReaderV2(address(reader)), 26, abi.encode(COMET));
        _storeReaderData(IProtocolReaderV2(address(reader)), 9, abi.encode(COMET));
        assertTrue(reader.checkReaderData(protector, 10, abi.encode(COMET)), "slots outside 10-25 do not count");

        _storeReaderData(IProtocolReaderV2(address(reader)), 25, abi.encode(COMET));
        assertFalse(reader.checkReaderData(protector, 10, abi.encode(COMET)), "slot 25 already holds the comet");
        assertTrue(reader.checkReaderData(protector, 25, abi.encode(COMET)), "own slot is skipped");
    }

    function test_CheckReaderData_UniquenessScanMatchesEachRange() public {
        uint8[3] memory firsts = [26, 42, 58];
        uint8[3] memory lasts = [41, 57, 73];
        _expectReaderDataReads(25, 0);
        _expectReaderDataReads(74, 0);
        for (uint256 i = 0; i < firsts.length; i++) {
            _expectReaderDataReads(firsts[i], 0);
            _expectReaderDataReads(firsts[i] + 1, 1);
            _expectReaderDataReads(lasts[i], 1);
        }

        assertFalse(reader.checkReaderData(protector, 26, abi.encode(bytes32(uint256(1)))), "market not allow-listed");
        assertFalse(reader.checkReaderData(protector, 42, abi.encode(EARN_VAULT)), "vault not allow-listed");
        assertFalse(reader.checkReaderData(protector, 58, abi.encode(address(0))), "zero pair");
    }

    function test_CheckReaderData_PositionRangesAcceptEmptyMintSlot() public view {
        bytes memory emptyTokenId = abi.encode(uint256(0));

        assertTrue(reader.checkReaderData(protector, 74, emptyTokenId));
        assertTrue(reader.checkReaderData(protector, 105, emptyTokenId));
        assertTrue(reader.checkReaderData(protector, 106, emptyTokenId));
        assertTrue(reader.checkReaderData(protector, 137, emptyTokenId));
        assertTrue(reader.checkReaderData(protector, 138, emptyTokenId));
        assertTrue(reader.checkReaderData(protector, 169, emptyTokenId));
        assertFalse(reader.checkReaderData(protector, 169, abi.encode(uint256(0), uint256(0))), "pancake slot is one word");
        assertFalse(reader.checkReaderData(protector, 73, emptyTokenId), "zero pair");
    }

    function test_CheckReaderData_PositionRangesAskTheirPositionManager() public {
        vm.mockCall(
            UNISWAP_V3_POSITION_MANAGER,
            abi.encodeWithSignature("ownerOf(uint256)", TOKEN_ID),
            abi.encode(address(protector))
        );
        vm.mockCall(
            PANCAKE_MASTER_CHEF,
            abi.encodeCall(IMasterChefV3.userPositionInfos, (TOKEN_ID)),
            abi.encode(
                uint128(1),
                uint128(0),
                int24(0),
                int24(0),
                uint256(0),
                uint256(0),
                address(protector),
                uint256(1),
                uint256(0)
            )
        );

        vm.expectCall(UNISWAP_V3_POSITION_MANAGER, abi.encodeWithSignature("ownerOf(uint256)", TOKEN_ID));
        assertTrue(reader.checkReaderData(protector, 74, abi.encode(TOKEN_ID)));
        vm.expectCall(PANCAKE_MASTER_CHEF, abi.encodeCall(IMasterChefV3.userPositionInfos, (TOKEN_ID)));
        assertTrue(reader.checkReaderData(protector, 138, abi.encode(TOKEN_ID)));
    }

    function test_GetTokenBalances_NoActiveSlotReadsNothing() public {
        vm.expectCall(
            AAVE_DATA_PROVIDER, abi.encodeWithSelector(IAaveDataProvider.getReserveTokensAddresses.selector), 0
        );

        (IERC20Extended[] memory tokens,,) = reader.getTokenBalances(protector, bytes32(0));

        assertEq(tokens.length, 0);
    }

    function test_GetTokenBalances_AaveSlotReportsDepositsAndDebtsFromTheDataProvider() public {
        MockToken aUsdc = new MockToken("Aave USDC", "aUSDC", 6, false);
        MockToken variableDebtUsdc = new MockToken("Aave debt USDC", "vUSDC", 6, false);
        aUsdc.mint(address(protector), 100e6);
        variableDebtUsdc.mint(address(protector), 40e6);
        vm.mockCall(
            AAVE_DATA_PROVIDER,
            abi.encodeCall(IAaveDataProvider.getReserveTokensAddresses, (address(usdc))),
            abi.encode(address(aUsdc), address(0), address(variableDebtUsdc))
        );
        vm.mockCall(
            AAVE_DATA_PROVIDER,
            abi.encodeCall(IAaveDataProvider.getReserveTokensAddresses, (address(weth))),
            abi.encode(address(0), address(0), address(0))
        );

        (IERC20Extended[] memory tokens, uint256[] memory amounts, bool[] memory isDebt) =
            reader.getTokenBalances(protector, bytes32(uint256(1) << 2));

        assertEq(tokens.length, 2);
        assertEq(address(tokens[0]), address(usdc));
        assertEq(amounts[0], 100e6);
        assertFalse(isDebt[0]);
        assertEq(address(tokens[1]), address(usdc));
        assertEq(amounts[1], 40e6);
        assertTrue(isDebt[1]);
    }

    function test_GetTokenBalances_EachRangeIsReadByItsLibrary() public {
        uint8[14] memory indexes = [10, 25, 26, 41, 42, 57, 58, 73, 74, 105, 106, 137, 138, 169];
        string[7] memory tags =
            [string("CMT: data"), "MRPM: data", "MRPH: data", "UNI2: data", "UNI3: data", "UNI4: data", "PCS: data"];

        for (uint256 i = 0; i < indexes.length; i++) {
            _storeReaderData(IProtocolReaderV2(address(reader)), indexes[i], hex"01");
            vm.expectRevert(bytes(tags[i / 2]));
            reader.getTokenBalances(protector, bytes32(uint256(1) << indexes[i]));
            _storeReaderData(IProtocolReaderV2(address(reader)), indexes[i], "");
        }
    }

    function test_GetTokenBalances_FlagsOutsideThePositionRangesAreIgnored() public {
        bytes32 flags;
        for (uint256 i = 0; i < 10; i++) {
            if (i != 2) flags |= bytes32(uint256(1) << i);
        }
        for (uint256 i = 170; i < 256; i++) {
            flags |= bytes32(uint256(1) << i);
        }
        _storeReaderData(IProtocolReaderV2(address(reader)), 9, hex"01");
        _storeReaderData(IProtocolReaderV2(address(reader)), 170, hex"01");

        (IERC20Extended[] memory tokens,,) = reader.getTokenBalances(protector, flags);

        assertEq(tokens.length, 0);
    }

    function test_ReaderData_IsReadUnderTheReaderAddressWhenRegisteredDirectly() public {
        _storeReaderData(IProtocolReaderV2(makeAddr("otherReader")), 10, hex"01");
        (IERC20Extended[] memory tokens,,) = reader.getTokenBalances(protector, bytes32(uint256(1) << 10));
        assertEq(tokens.length, 0, "another reader's data is not seen");

        _storeReaderData(IProtocolReaderV2(address(reader)), 10, hex"01");
        vm.expectRevert(bytes("CMT: data"));
        reader.getTokenBalances(protector, bytes32(uint256(1) << 10));
    }

    function test_ReaderData_CometSelectorUsesOnlyThisReadersSlot() public {
        _storeReaderData(IProtocolReaderV2(makeAddr("otherReader")), 10, abi.encode(COMET));
        _assertSelectorNotAllowed(10, COMET_SUPPLY);

        _storeReaderData(routedReader, 10, abi.encode(COMET));
        _assertSelectorRoute(10, COMET_SUPPLY, ActionType.CALLDATA_VERIFICATION_NEEDED, COMET, COMET);
    }

    function test_PerformMultipleActions_DirectlyRegisteredReaderActivatesCometSlot() public {
        _mockCometConfiguration(COMET, address(usdc));
        address assetList = makeAddr("cometAssetList");
        vm.etch(assetList, hex"00");
        vm.mockCall(COMET, abi.encodeWithSelector(IComet.assetList.selector), abi.encode(assetList));
        vm.mockCall(assetList, abi.encodeWithSelector(IAssetList.numAssets.selector), abi.encode(uint8(0)));
        vm.mockCall(COMET, abi.encodeWithSelector(IComet.baseToken.selector), abi.encode(address(usdc)));
        vm.mockCall(
            COMET, abi.encodeWithSelector(IComet.balanceOf.selector, address(protector)), abi.encode(uint256(25e6))
        );
        vm.mockCall(
            COMET, abi.encodeWithSelector(IComet.borrowBalanceOf.selector, address(protector)), abi.encode(uint256(0))
        );
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = _activateContract(10, abi.encode(COMET));

        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));

        (ActionType actionType, address callee, address receiver) =
            reader.getActionTypeBySelector(protector, 10, COMET_SUPPLY);
        assertEq(protector.reader_data(IProtocolReaderV2(address(reader)), 10), abi.encode(COMET));
        _assertRoute(
            actionType, callee, receiver, ActionType.CALLDATA_VERIFICATION_NEEDED, COMET, COMET, "activated comet"
        );
        assertEq(uint256(protector.getMainTokenTotalBalance()), 25e6, "comet supply counted in NAV");
    }

    function _protocolAddresses() internal view returns (address[21] memory) {
        return [
            AAVE_DATA_PROVIDER,
            AAVE_POOL,
            UNISWAP_ROUTER,
            PERMIT2,
            WRAPPED_NATIVE,
            COMPOUND_CONFIGURATOR,
            COMPOUND_REWARDS,
            MERKL_DISTRIBUTOR,
            MORPHO,
            MORPHO_VAULT_V2_FACTORY,
            UNISWAP_V2_FACTORY,
            UNISWAP_V2_ROUTER,
            UNISWAP_V3_POSITION_MANAGER,
            UNISWAP_V4_POSITION_MANAGER,
            UNISWAP_V4_POOL_MANAGER,
            PANCAKE_POSITION_MANAGER,
            PANCAKE_MASTER_CHEF,
            PANCAKE_CAKE,
            PANCAKE_ROUTER,
            PANCAKE_PERMIT2,
            LIFI_DIAMOND
        ];
    }

    function _market() internal view returns (MarketParams memory) {
        return marketParams;
    }

    function _uniswapV2SwapCalldata() internal view returns (bytes memory) {
        address[] memory path = new address[](2);
        (path[0], path[1]) = (address(weth), address(usdc));
        return abi.encodeWithSelector(
            ROUTER_EXECUTE, bytes(hex"08"), _oneInput(abi.encode(address(protector), 1, 0, path, true))
        );
    }

    function _oneInput(bytes memory input) internal pure returns (bytes[] memory inputs) {
        inputs = new bytes[](1);
        inputs[0] = input;
    }

    function _mockCometConfiguration(address comet, address baseToken) internal {
        CompoundConfiguration memory configuration;
        configuration.baseToken = baseToken;
        vm.mockCall(
            COMPOUND_CONFIGURATOR,
            abi.encodeCall(ICompoundConfigurator.getConfiguration, (comet)),
            abi.encode(configuration)
        );
    }
}
