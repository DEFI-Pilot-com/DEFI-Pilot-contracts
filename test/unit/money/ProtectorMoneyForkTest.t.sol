// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Config, ProtectorV3, ProtectorExtension} from "../../../src/ProtectorV3.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {DeploymentConfigV2} from "../../../test/config/DeploymentConfigV2.sol";
import {ProtectorTestBase} from "../../helpers/ProtectorTestBase.sol";

contract ProtectorMoneyForkTest is ProtectorTestBase {
    uint256 internal constant BASE_FORK_BLOCK = 53_100_000;

    address internal constant WETH = 0x4200000000000000000000000000000000000006;
    address internal constant USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
    address internal constant WETH_USD_FEED = 0x5731Ae06077c79A3B292498940211E0aE7130bd3;
    address internal constant USDC_USD_FEED = 0x7e860098F58bBFC8648a4311b374B1D669a2bc6B;

    address internal USER = makeAddr("user");

    function setUp() public {
        vm.createSelectFork("base", BASE_FORK_BLOCK);

        Config memory config = DeploymentConfigV2.getBaseMainnetConfig();
        config.action_lock_seconds = 1;
        config.pilot = PILOT;
        config.platform = PLATFORM;
        protector = new ProtectorV3(config);
        vm.prank(PILOT);
        ProtectorExtension(payable(address(protector))).toggleActiveState("");

        deal(WETH, USER, 10 ether);
        vm.prank(USER);
        IERC20(WETH).approve(address(protector), 10 ether);
        vm.prank(PLATFORM);
        protector.increaseUserLiquidity(10 ether, USER, "");
    }

    function test_Weth9_TransferFromOwnAddressNeedsNoAllowance() public {
        assertEq(IERC20(WETH).allowance(address(protector), address(protector)), 0);

        vm.prank(address(protector));
        IERC20(WETH).transferFrom(address(protector), address(protector), 1 ether);

        assertEq(IERC20(WETH).balanceOf(address(protector)), 10 ether);
    }

    /// The Protector itself must not be accepted as the user of an entry. On WETH9 its transfer to itself needs no
    /// allowance, so the entry would mint LP against nothing.
    function test_IncreaseUserLiquidity_RejectsProtectorAsUser() public {
        uint256 supplyBefore = protector.LP_TOKEN().totalSupply();

        vm.expectRevert(bytes("E_21"));
        vm.prank(PILOT);
        protector.increaseUserLiquidity(5 ether, address(protector), "");

        assertEq(protector.LP_TOKEN().totalSupply(), supplyBefore, "LP supply");
    }

    function test_GetMainTokenValue_ConvertsUsdcToWethAtChainlinkPrices() public view {
        (, int256 ethUsd,, uint256 ethUpdatedAt,) = IChainlinkAggregator(WETH_USD_FEED).latestRoundData();
        (, int256 usdcUsd,, uint256 usdcUpdatedAt,) = IChainlinkAggregator(USDC_USD_FEED).latestRoundData();
        assertEq(IChainlinkAggregator(WETH_USD_FEED).decimals(), 18);
        assertEq(IChainlinkAggregator(USDC_USD_FEED).decimals(), 8);
        assertLt(block.timestamp - ethUpdatedAt, 1 days);
        assertLt(block.timestamp - usdcUpdatedAt, 1 days);

        // USDC / USD has 8 decimals, ETH / USD has 18
        uint256 expectedWei = 1000 * uint256(usdcUsd) * 1e10 * 1e18 / uint256(ethUsd);
        assertEq(protector.getMainTokenValue(protector.USDC_INDEX(), 1000e6), expectedWei);
        assertEq(protector.getMainTokenValue(protector.WETH_INDEX(), 3 ether), 3 ether);
    }

    function test_GetMainTokenTotalBalance_CountsNativeEthAtParWithWeth() public {
        vm.deal(USER, 2 ether);
        vm.prank(USER);
        (bool success,) = payable(address(protector)).call{value: 2 ether}("");

        assertTrue(success);
        assertEq(protector.getMainTokenTotalBalance(), 12 ether);
        assertEq(protector.getDiscountFactor(), 1.2e27);
    }
}
