// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {LpToken} from "../../../src/LpToken.sol";

contract LpTokenTest is Test {
    address internal PROTECTOR = makeAddr("protector");
    address internal HOLDER = makeAddr("holder");
    address internal RECEIVER = makeAddr("receiver");
    address internal OUTSIDER = makeAddr("outsider");

    LpToken internal lpToken;

    function setUp() public {
        vm.startPrank(PROTECTOR);
        lpToken = new LpToken();
        lpToken.mint(HOLDER, 100e8);
        vm.stopPrank();
    }

    function test_Mint_OnlyProtector() public {
        vm.expectEmit(address(lpToken));
        emit LpToken.Minted(RECEIVER, 5e8);
        vm.prank(PROTECTOR);
        lpToken.mint(RECEIVER, 5e8);
        assertEq(lpToken.balanceOf(RECEIVER), 5e8);
        assertEq(lpToken.totalSupply(), 105e8);

        vm.expectRevert(abi.encodeWithSelector(LpToken.UnauthorizedCaller.selector, HOLDER));
        vm.prank(HOLDER);
        lpToken.mint(HOLDER, 1);
    }

    function test_BurnFrom_ProtectorBurnsShares() public {
        vm.expectEmit(address(lpToken));
        emit LpToken.Burned(HOLDER, 40e8);
        vm.prank(PROTECTOR);
        lpToken.burnFrom(HOLDER, 40e8);

        assertEq(lpToken.balanceOf(HOLDER), 60e8);
        assertEq(lpToken.totalSupply(), 60e8);
    }

    function test_BurnFrom_RejectsAnyoneButProtector() public {
        vm.expectRevert(abi.encodeWithSelector(LpToken.UnauthorizedCaller.selector, OUTSIDER));
        vm.prank(OUTSIDER);
        lpToken.burnFrom(HOLDER, 1);

        vm.expectRevert(abi.encodeWithSelector(LpToken.UnauthorizedCaller.selector, HOLDER));
        vm.prank(HOLDER);
        lpToken.burnFrom(HOLDER, 1);
    }

    function test_BurnFrom_RejectsMoreThanBalance() public {
        vm.expectRevert(abi.encodeWithSelector(LpToken.InsufficientBalance.selector, HOLDER, 100e8, 100e8 + 1));
        vm.prank(PROTECTOR);
        lpToken.burnFrom(HOLDER, 100e8 + 1);
    }
}
