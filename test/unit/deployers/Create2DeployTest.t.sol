// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.0;

import {Test} from "forge-std/Test.sol";
import {DeploymentConfigV2} from "../../../test/config/DeploymentConfigV2.sol";
import {ProtectorV3, Config} from "../../../src/ProtectorV3.sol";
import {Create2Deployer} from "../../../src/deployers/Create2Deployer.sol";
import {CreateDeployer} from "../../../src/deployers/CreateDeployer.sol";

contract Create2DeployTest is Test {
    function test_Create2ThenCreate_SameAddresses_ArbitrumBase() external {
        uint256 arbFork = vm.createFork("arbitrum");
        uint256 baseFork = vm.createFork("base");

        address factoryDeployer = makeAddr("factory-deployer");
        address wallet = makeAddr("wallet");
        address pilot = makeAddr("pilot");
        address platform = makeAddr("platform");
        uint64 create2DeployerNonce = 111;
        bytes32 createDeployerSalt = keccak256(abi.encodePacked("create-deployer"));
        bytes memory createDeployerInitCode = abi.encodePacked(type(CreateDeployer).creationCode, abi.encode(wallet));

        vm.selectFork(arbFork);
        vm.setNonceUnsafe(factoryDeployer, create2DeployerNonce);
        vm.prank(factoryDeployer);
        Create2Deployer arbCreate2Deployer = new Create2Deployer();
        vm.setNonceUnsafe(factoryDeployer, 1);
        vm.prank(factoryDeployer);
        CreateDeployer arbCreateDeployer =
            CreateDeployer(arbCreate2Deployer.deploy(createDeployerSalt, createDeployerInitCode));
        assertEq(arbCreateDeployer.OWNER(), wallet);

        vm.selectFork(baseFork);
        vm.setNonceUnsafe(factoryDeployer, create2DeployerNonce);
        vm.prank(factoryDeployer);
        Create2Deployer baseCreate2Deployer = new Create2Deployer();
        vm.setNonceUnsafe(factoryDeployer, 100);
        vm.prank(factoryDeployer);
        CreateDeployer baseCreateDeployer =
            CreateDeployer(baseCreate2Deployer.deploy(createDeployerSalt, createDeployerInitCode));
        assertEq(baseCreateDeployer.OWNER(), wallet);

        assertEq(address(arbCreate2Deployer), address(baseCreate2Deployer));
        assertEq(address(arbCreateDeployer), address(baseCreateDeployer));

        vm.selectFork(arbFork);
        Config memory arbConfig = DeploymentConfigV2.getArbitrumMainnetConfig();
        arbConfig.pilot = pilot;
        arbConfig.platform = platform;
        bytes memory arbProtectorInitCode = abi.encodePacked(type(ProtectorV3).creationCode, abi.encode(arbConfig));
        vm.prank(wallet);
        address arbProtectorAddress = arbCreateDeployer.deploy(arbProtectorInitCode);

        vm.selectFork(baseFork);
        Config memory baseConfig = DeploymentConfigV2.getBaseMainnetConfig();
        baseConfig.pilot = pilot;
        baseConfig.platform = platform;
        bytes memory baseProtectorInitCode = abi.encodePacked(type(ProtectorV3).creationCode, abi.encode(baseConfig));
        vm.prank(wallet);
        address baseProtectorAddress = baseCreateDeployer.deploy(baseProtectorInitCode);

        assertEq(arbProtectorAddress, baseProtectorAddress);
    }

    function test_DeploymentTemplates_SetANonZeroActionLock() external {
        vm.createSelectFork("arbitrum");
        assertGt(DeploymentConfigV2.getArbitrumMainnetConfig().action_lock_seconds, 0, "Arbitrum template");
        vm.createSelectFork("base");
        assertGt(DeploymentConfigV2.getBaseMainnetConfig().action_lock_seconds, 0, "Base template");
        vm.createSelectFork("optimism");
        assertGt(DeploymentConfigV2.getOptimismMainnetConfig().action_lock_seconds, 0, "Optimism template");
    }
}
