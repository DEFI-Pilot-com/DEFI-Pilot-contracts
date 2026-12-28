// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {ActionType} from "../../../src/ProtectorV3.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {ProdReader1} from "../../../src/protocolReaders/ProdReader1.sol";
import {PancakeUniversalSwapRouterLibrary} from "../../../src/protocolReaders/pancakeSwapLibrary.sol";
import {SwapReadersTestBase} from "./SwapReadersTestBase.sol";

contract PancakeSwapLibraryTest is SwapReadersTestBase {
    uint24 internal constant PANCAKE_FEE = 500;

    function test_Pancake_GetActionTypeBySelector_ExecuteNeedsCalldataVerification() external view {
        (ActionType withDeadline, address callee, address receiver) =
            reader.getActionTypeBySelector(protector, PANCAKE_SWAP_INDEX, EXECUTE_WITH_DEADLINE);
        (ActionType withoutDeadline,,) = reader.getActionTypeBySelector(protector, PANCAKE_SWAP_INDEX, EXECUTE);
        (ActionType other,,) =
            reader.getActionTypeBySelector(protector, PANCAKE_SWAP_INDEX, bytes4(keccak256("collectRewards(bytes)")));

        assertEq(uint8(withDeadline), uint8(ActionType.CALLDATA_VERIFICATION_NEEDED));
        assertEq(uint8(withoutDeadline), uint8(ActionType.CALLDATA_VERIFICATION_NEEDED));
        assertEq(uint8(other), uint8(ActionType.NOT_ALLOWED));
        assertEq(callee, PANCAKE_ROUTER);
        assertEq(receiver, PANCAKE_PERMIT2, "the Pancake router pulls through its own Permit2 slot");
    }

    function test_Pancake_GetActionTypeBySelector_ChainWithoutRouterIsNotAllowed() external {
        ProdReader1 noPancake =
            _newReader(address(router), address(permit2), address(weth), address(merkl), address(0), address(0));

        (ActionType actionType, address callee, address receiver) =
            noPancake.getActionTypeBySelector(protector, PANCAKE_SWAP_INDEX, EXECUTE_WITH_DEADLINE);

        assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
        assertEq(callee, address(0));
        assertEq(receiver, address(0));
    }

    function test_Pancake_GetActionTypeByCalldata_V3AndV2SwapsToProtectorAreAllowedWithDeltaLimit() external view {
        (ActionType v3Type, address callee, address receiver) = _classify(
            PANCAKE_SWAP_INDEX, _routerCall(0x00, _v3Input(address(protector), _pancakePath(usdc, weth), true))
        );
        (ActionType v2Type,,) =
            _classify(PANCAKE_SWAP_INDEX, _routerCall(0x08, _v2Input(address(protector), _pair(weth, usdc), true)));

        assertEq(uint8(v3Type), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
        assertEq(uint8(v2Type), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
        assertEq(callee, PANCAKE_ROUTER);
        assertEq(receiver, PANCAKE_PERMIT2);
    }

    function test_Pancake_GetActionTypeByCalldata_ExecuteWithoutDeadlineIsChecked() external view {
        bytes[] memory inputs = new bytes[](1);
        inputs[0] = _v3Input(address(protector), _pancakePath(usdc, weth), true);

        (ActionType actionType,,) = _classify(PANCAKE_SWAP_INDEX, abi.encodeWithSelector(EXECUTE, hex"00", inputs));

        assertEq(uint8(actionType), uint8(ActionType.ALLOWED_WITH_BALANCE_INCREASE_OR_DELTA_LIMIT));
    }

    function test_Pancake_GetActionTypeByCalldata_EnvelopeRules() external view {
        bytes memory input = _v3Input(address(protector), _pancakePath(usdc, weth), true);
        bytes[] memory twoInputs = new bytes[](2);
        twoInputs[0] = input;
        twoInputs[1] = abi.encode(address(usdc), OUTSIDER, uint256(0));

        (ActionType twoCommands,,) = _classify(
            PANCAKE_SWAP_INDEX, abi.encodeWithSelector(EXECUTE_WITH_DEADLINE, hex"0004", twoInputs, block.timestamp)
        );
        (ActionType oneCommandTwoInputs,,) = _classify(
            PANCAKE_SWAP_INDEX, abi.encodeWithSelector(EXECUTE_WITH_DEADLINE, hex"00", twoInputs, block.timestamp)
        );
        (ActionType allowRevert,,) = _classify(PANCAKE_SWAP_INDEX, _routerCall(0x80, input));
        (ActionType unknownSelector,,) = reader.getActionTypeByCalldata(
            protector, PANCAKE_SWAP_INDEX, abi.encodeWithSignature("sweep(address,address,uint256)", usdc, OUTSIDER, 0)
        );

        assertEq(uint8(twoCommands), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(oneCommandTwoInputs), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(allowRevert), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(unknownSelector), uint8(ActionType.NOT_ALLOWED));
    }

    function test_Pancake_GetActionTypeByCalldata_OnlyV3AndV2SwapCommandBytesPass() external view {
        bytes memory input = _v3Input(address(protector), _pancakePath(usdc, weth), true);
        for (uint256 command; command < 256; command++) {
            if (command == 0x00 || command == 0x08) continue;
            (ActionType actionType,,) = _classify(PANCAKE_SWAP_INDEX, _routerCall(bytes1(uint8(command)), input));
            assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED), vm.toString(command));
        }
    }

    function test_Pancake_GetActionTypeByCalldata_V3RecipientPayerPathAndOutputAreChecked() external view {
        bytes memory shortPath = abi.encodePacked(address(usdc), uint16(500), address(weth));
        bytes memory trailingByte = abi.encodePacked(address(usdc), PANCAKE_FEE, address(weth), uint8(0));

        (ActionType toOutsider,,) =
            _classify(PANCAKE_SWAP_INDEX, _routerCall(0x00, _v3Input(OUTSIDER, _pancakePath(usdc, weth), true)));
        (ActionType fromRouter,,) = _classify(
            PANCAKE_SWAP_INDEX, _routerCall(0x00, _v3Input(address(protector), _pancakePath(usdc, weth), false))
        );
        (ActionType shortType,,) =
            _classify(PANCAKE_SWAP_INDEX, _routerCall(0x00, _v3Input(address(protector), shortPath, true)));
        (ActionType trailingType,,) =
            _classify(PANCAKE_SWAP_INDEX, _routerCall(0x00, _v3Input(address(protector), trailingByte, true)));
        (ActionType unaccountedOutput,,) = _classify(
            PANCAKE_SWAP_INDEX, _routerCall(0x00, _v3Input(address(protector), _pancakePath(usdc, unaccounted), true))
        );
        (ActionType syntheticOutput,,) = _classify(
            PANCAKE_SWAP_INDEX, _routerCall(0x00, _v3Input(address(protector), _pancakePath(usdc, synthetic), true))
        );
        (ActionType nativeOutput,,) = _classify(
            PANCAKE_SWAP_INDEX,
            _routerCall(
                0x00, _v3Input(address(protector), abi.encodePacked(address(usdc), PANCAKE_FEE, address(0)), true)
            )
        );

        assertEq(uint8(toOutsider), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(fromRouter), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(shortType), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(trailingType), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(unaccountedOutput), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(syntheticOutput), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(nativeOutput), uint8(ActionType.NOT_ALLOWED));
    }

    function test_Pancake_GetActionTypeByCalldata_V2RecipientPayerPathAndOutputAreChecked() external view {
        address[] memory single = new address[](1);
        single[0] = address(usdc);

        (ActionType toOutsider,,) =
            _classify(PANCAKE_SWAP_INDEX, _routerCall(0x08, _v2Input(OUTSIDER, _pair(weth, usdc), true)));
        (ActionType fromRouter,,) =
            _classify(PANCAKE_SWAP_INDEX, _routerCall(0x08, _v2Input(address(protector), _pair(weth, usdc), false)));
        (ActionType singleType,,) =
            _classify(PANCAKE_SWAP_INDEX, _routerCall(0x08, _v2Input(address(protector), single, true)));
        (ActionType unaccountedOutput,,) = _classify(
            PANCAKE_SWAP_INDEX, _routerCall(0x08, _v2Input(address(protector), _pair(weth, unaccounted), true))
        );

        assertEq(uint8(toOutsider), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(fromRouter), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(singleType), uint8(ActionType.NOT_ALLOWED));
        assertEq(uint8(unaccountedOutput), uint8(ActionType.NOT_ALLOWED));
    }

    function test_Pancake_GetActionTypeByCalldata_LibraryRejectsCalldataShorterThanSelector() external view {
        (ActionType actionType,,) = PancakeUniversalSwapRouterLibrary.getActionTypeByCalldata(
            protector, hex"3593", PANCAKE_ROUTER, PANCAKE_PERMIT2
        );

        assertEq(uint8(actionType), uint8(ActionType.NOT_ALLOWED));
    }

    function _pancakePath(IERC20Extended tokenIn, IERC20Extended tokenOut) internal pure returns (bytes memory) {
        return abi.encodePacked(address(tokenIn), PANCAKE_FEE, address(tokenOut));
    }
}
