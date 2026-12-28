// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.0;

import {ProtocolAddressesConfig} from "./ProtocolAddressesConfig.sol";

library ProdReader1DeploymentConfig {
    struct ProdReader1Config {
        address aaveDataProvider;
        address aavePool;
        address uniswapUniversalRouter;
        address permit2;
        address wrappedNative;
        address compoundConfigurator;
        address compoundRewards;
        address merklDistributor;
        address morphoMarket;
        address morphoVaultV2Factory;
        address uniswapV2Factory;
        address uniswapV2Router02;
        address uniswapV3NonfungiblePositionManager;
        address uniswapV4PositionManager;
        address uniswapV4PoolManager;
        address pancakeNonfungiblePositionManager;
        address pancakeMasterChefV3;
        address pancakeCake;
        address pancakeUniversalRouter;
        address pancakePermit2;
        address lifiDiamond;
    }

    struct EnabledProtocols {
        bool aave;
        bool morpho;
        bool compound;
        bool pancake;
    }

    function getEnabledProtocols(uint256 chainId) internal pure returns (EnabledProtocols memory enabled) {
        if (chainId == 1) return EnabledProtocols({aave: true, morpho: true, compound: true, pancake: true});
        if (chainId == 42161) return EnabledProtocols({aave: true, morpho: true, compound: true, pancake: true});
        if (chainId == 8453) return EnabledProtocols({aave: true, morpho: true, compound: true, pancake: true});
        if (chainId == 10) return EnabledProtocols({aave: true, morpho: true, compound: true, pancake: false});
        if (chainId == 137) return EnabledProtocols({aave: true, morpho: true, compound: true, pancake: false});
        if (chainId == 4663) return EnabledProtocols({aave: false, morpho: true, compound: false, pancake: true});
        if (chainId == 56) return EnabledProtocols({aave: true, morpho: false, compound: false, pancake: true});
        revert("Unsupported chain ID");
    }

    function getConfigByChainId(uint256 chainId) internal pure returns (ProdReader1Config memory config) {
        ProtocolAddressesConfig.Dev1ReaderConfig memory dev1 = ProtocolAddressesConfig.getConfigByChainId(chainId);
        EnabledProtocols memory enabled = getEnabledProtocols(chainId);

        config.uniswapUniversalRouter = dev1.uniswapUniversalRouter;
        config.permit2 = dev1.permit2;
        config.wrappedNative = dev1.wrappedNative;
        config.merklDistributor = dev1.merklDistributor;
        config.uniswapV2Factory = dev1.uniswapV2Factory;
        config.uniswapV2Router02 = dev1.uniswapV2Router02;
        config.uniswapV3NonfungiblePositionManager = dev1.uniswapV3NonfungiblePositionManager;
        config.uniswapV4PositionManager = dev1.uniswapV4PositionManager;
        config.uniswapV4PoolManager = dev1.uniswapV4PoolManager;
        config.lifiDiamond = dev1.lifiDiamond;

        if (enabled.aave) {
            config.aaveDataProvider = dev1.aaveDataProvider;
            config.aavePool = dev1.aavePool;
        }
        if (enabled.morpho) {
            config.morphoMarket = dev1.morphoMarket;
            config.morphoVaultV2Factory = dev1.morphoVaultV2Factory;
        }
        if (enabled.compound) {
            config.compoundConfigurator = dev1.compoundConfigurator;
            config.compoundRewards = dev1.compoundRewards;
        }
        if (enabled.pancake) {
            config.pancakeNonfungiblePositionManager = dev1.pancakeNonfungiblePositionManager;
            config.pancakeMasterChefV3 = dev1.pancakeMasterChefV3;
            config.pancakeCake = dev1.pancakeCake;
            config.pancakeUniversalRouter = dev1.pancakeUniversalRouter;
            config.pancakePermit2 = dev1.pancakePermit2;
        }
    }

    function getNetworkNameByChainId(uint256 chainId) internal pure returns (string memory) {
        return ProtocolAddressesConfig.getNetworkNameByChainId(chainId);
    }
}
