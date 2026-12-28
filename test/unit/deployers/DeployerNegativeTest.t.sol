// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.0;

import {Test} from "forge-std/Test.sol";
import {Create2Deployer} from "../../../src/deployers/Create2Deployer.sol";
import {CreateDeployer} from "../../../src/deployers/CreateDeployer.sol";

/// @notice Stand-in for the strategy contract: the deployers only see its creation code.
contract DeployProbe {
    uint256 public immutable VALUE;

    constructor(uint256 value) {
        VALUE = value;
    }
}

/// @notice Contract whose constructor always reverts.
contract RevertingProbe {
    constructor() {
        revert("probe constructor");
    }
}

/// @notice Negative cases of Create2Deployer and CreateDeployer.
contract DeployerNegativeTest is Test {
    bytes32 internal constant SALT = keccak256("create-deployer");

    Create2Deployer internal factory;
    address internal owner = makeAddr("owner");
    address internal stranger = makeAddr("stranger");

    function setUp() external {
        factory = new Create2Deployer();
    }

    function _deployerInitCode(address deployer_owner) internal pure returns (bytes memory) {
        return abi.encodePacked(type(CreateDeployer).creationCode, abi.encode(deployer_owner));
    }

    function _probeInitCode(uint256 value) internal pure returns (bytes memory) {
        return abi.encodePacked(type(DeployProbe).creationCode, abi.encode(value));
    }

    function test_SameSalt_StrangerGetsOtherDeployerAndOtherStrategyAddress() external {
        vm.prank(owner);
        CreateDeployer owner_deployer = CreateDeployer(factory.deploy(SALT, _deployerInitCode(owner)));
        vm.prank(stranger);
        CreateDeployer stranger_deployer = CreateDeployer(factory.deploy(SALT, _deployerInitCode(stranger)));

        assertTrue(address(owner_deployer) != address(stranger_deployer), "deployer address");
        assertEq(owner_deployer.OWNER(), owner);
        assertEq(stranger_deployer.OWNER(), stranger);

        vm.prank(owner);
        address owner_strategy = owner_deployer.deploy(_probeInitCode(1));
        vm.prank(stranger);
        address stranger_strategy = stranger_deployer.deploy(_probeInitCode(1));

        assertTrue(owner_strategy != stranger_strategy, "strategy address");
        assertEq(owner_strategy, vm.computeCreateAddress(address(owner_deployer), 1));
        assertEq(stranger_strategy, vm.computeCreateAddress(address(stranger_deployer), 1));
    }

    function test_StrangerDeploysOwnersInitCode_DeployerStillBelongsToOwner() external {
        address expected = vm.computeCreate2Address(SALT, keccak256(_deployerInitCode(owner)), address(factory));

        vm.prank(stranger);
        address deployed = factory.deploy(SALT, _deployerInitCode(owner));
        assertEq(deployed, expected);
        assertEq(CreateDeployer(deployed).OWNER(), owner);

        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(CreateDeployer.UnauthorizedCaller.selector, stranger));
        CreateDeployer(deployed).deploy(_probeInitCode(1));

        vm.prank(owner);
        address strategy = CreateDeployer(deployed).deploy(_probeInitCode(1));
        assertEq(strategy, vm.computeCreateAddress(deployed, 1));
    }

    function test_Factory_SecondDeployOfSameSaltAndInitCodeReverts() external {
        factory.deploy(SALT, _deployerInitCode(owner));

        vm.prank(owner);
        vm.expectRevert("CREATE2_DEPLOY_FAILED");
        factory.deploy(SALT, _deployerInitCode(owner));
    }

    function test_Deploy_RevertsForNonOwner() external {
        CreateDeployer deployer = new CreateDeployer(owner);

        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(CreateDeployer.UnauthorizedCaller.selector, stranger));
        deployer.deploy(_probeInitCode(1));

        assertEq(vm.getNonce(address(deployer)), 1, "nonce unchanged");
    }

    function testFuzz_Deploy_RevertsForAnyNonOwner(address caller) external {
        vm.assume(caller != owner);
        CreateDeployer deployer = new CreateDeployer(owner);

        vm.prank(caller);
        vm.expectRevert(abi.encodeWithSelector(CreateDeployer.UnauthorizedCaller.selector, caller));
        deployer.deploy(_probeInitCode(1));
    }

    function test_Constructor_RevertsOnZeroOwner() external {
        vm.expectRevert(CreateDeployer.InvalidOwner.selector);
        new CreateDeployer(address(0));
    }

    function test_Factory_RevertsOnZeroOwner() external {
        vm.expectRevert("CREATE2_DEPLOY_FAILED");
        factory.deploy(SALT, _deployerInitCode(address(0)));
    }

    function test_Deploy_RevertsWhenConstructorReverts() external {
        CreateDeployer deployer = new CreateDeployer(owner);

        vm.prank(owner);
        vm.expectRevert("CREATE_DEPLOY_FAILED");
        deployer.deploy(type(RevertingProbe).creationCode);
    }
}
