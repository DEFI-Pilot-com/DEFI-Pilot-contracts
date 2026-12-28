// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {console2} from "forge-std/console2.sol";
import {CurveValuationBasket, CurveValuationHarness} from "../../unit/curve/CurveCryptoswapValuationTest.t.sol";
import {ProtectorV3} from "../../../src/ProtectorV3.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {ICurveMetaRegistry} from "../../../src/interfaces/curve/ICurveMetaRegistry.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {BalanceReport} from "../../../src/protocolReaders/libraries/BalanceAccumulator.sol";
import {CurveLpValuation} from "../../../src/protocolReaders/libraries/CurveLpValuation.sol";
import {ProtocolAddressesConfig} from "../../../test/config/ProtocolAddressesConfig.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

interface IPool3 {
    function get_dy(uint256 i, uint256 j, uint256 dx) external view returns (uint256);
    function balances(uint256 i) external view returns (uint256);
    function price_scale(uint256 i) external view returns (uint256);
    function A() external view returns (uint256);
    function gamma() external view returns (uint256);
}

interface IFactory3 {
    function deploy_pool(
        string calldata name,
        string calldata symbol,
        address[3] calldata coins,
        address weth,
        uint256 id,
        uint256 A,
        uint256 gamma,
        uint256 mid_fee,
        uint256 out_fee,
        uint256 fee_gamma,
        uint256 extra,
        uint256 step,
        uint256 ma,
        uint256[2] calldata initial_prices
    ) external returns (address);
}

interface IRate {
    function stEthPerToken() external view returns (uint256);
}

/// @dev A large swap or a price move, then arbitrage, on every cryptoswap pool of the allowlist. The LP value before
///      arbitrage is compared with the pool balances after it. Run it for a new pool before adding it to the allowlist.
contract CurveCryptoswapSkewForkTest is Test {
    uint256 internal constant ETHEREUM_BLOCK = 26691949;
    uint256 internal constant ARBITRUM_BLOCK = 535929240;
    ICurveMetaRegistry internal registry;
    CurveValuationHarness internal harness;
    CurveValuationBasket internal basket;
    address internal pool;
    address internal lp;
    address[3] internal coins;
    uint8[3] internal dec;
    uint256[3] internal px;
    uint256 internal btc;
    uint256 internal eth;

    function _fork(string memory rpcAlias) internal {
        vm.createSelectFork(
            rpcAlias,
            keccak256(bytes(rpcAlias)) == keccak256("ethereum") ? ETHEREUM_BLOCK : ARBITRUM_BLOCK
        );
        registry = ICurveMetaRegistry(
            block.chainid == 1
                ? ProtocolAddressesConfig.getEthereumMainnetConfig().curveMetaRegistry
                : ProtocolAddressesConfig.getArbitrumMainnetConfig().curveMetaRegistry
        );
        harness = new CurveValuationHarness();
        basket = new CurveValuationBasket();
        btc = uint256(
            IChainlinkAggregator(
                    block.chainid == 1
                        ? 0xF4030086522a5bEEa4988F8cA5B36dbC97BeE88c
                        : 0x6ce185860a4963106506C203335A2910413708e9
                ).latestAnswer()
        ) * 1e10;
        eth = uint256(
            IChainlinkAggregator(
                    block.chainid == 1
                        ? 0x5f4eC3Df9cbd43714FE2740f5E3616155c5b8419
                        : 0x639Fe6ab55C921f74e7fac1ee960C0B6293ba612
                ).latestAnswer()
        ) * 1e10;
    }

    function test_CrvUsdtWbtcWeth() external {
        _fork("ethereum");
        _all(0xf5f5B97624542D72A9E06f04804Bf81baA15e2B4);
    }

    function test_Crv3crypto() external {
        _fork("ethereum");
        _all(0xD51a44d3FaE010294C616388b506AcdA1bfAAE46);
    }

    function test_CrvUsdcWbtcWeth() external {
        _fork("ethereum");
        _all(0x7F86Bf177Dd4F3494b841a37e810A34dD56c829B);
    }

    function test_CrvUsdTbtcWsteth() external {
        _fork("ethereum");
        _all(0x2889302a794dA87fBF1D6Db415C1492194663D13);
    }

    function test_TricryptoGho() external {
        _fork("ethereum");
        _all(0x8a4f252812dFF2A8636E4F7EB249d8FC2E3bd77f);
    }

    function test_ArbitrumTricryptoCrvUsd() external {
        _fork("arbitrum");
        _all(0x82670f35306253222F8a165869B28c64739ac62e);
    }

    /// @dev Pool outside the allowlist with A and gamma at the factory maximum and price scales x2 and x0.5. Its LP is
    ///      overvalued by about a half, so the valuation is safe only together with the allowlist.
    function test_MaximumAAndGammaRequireTheAllowlist() external {
        _fork("ethereum");
        address[3] memory c = [
            0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48,
            0x2260FAC5E5542a773Aa44fBCfeDf7C193bc2C599,
            0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2
        ];
        address p = IFactory3(0x0c0e5f2fF0ff18a3be9b835635039256dC4B4963)
            .deploy_pool(
                "x",
                "x",
                c,
                c[2],
                6789,
                270_000_000,
                5e16,
                1_000_000,
                1_000_000,
                5e14,
                1e18,
                1e18,
                600,
                [btc * 2, eth / 2]
            );
        address[] memory allowed;
        (allowed,) = CurveLpValuation.allowedPoolsAndLpTokens(1);
        for (uint256 i; i < allowed.length; i++) {
            assertTrue(allowed[i] != p, "pool is not in the allowlist");
        }
        _load(p);
        uint256[3] memory a = [uint256(1e13), 1e13 * 1e20 / (btc * 2), 1e13 * 1e30 / (eth / 2)];
        for (uint256 i; i < 3; i++) {
            _fund(i, a[i]);
        }
        (bool ok,) = p.call(abi.encodeWithSignature("add_liquidity(uint256[3],uint256)", a, 0));
        assertTrue(ok, "seed");
        _setPrices(px);
        uint256 v = _value();
        _arb();
        assertGt(_report("maximum A and gamma", v), 400_000);
    }

    function _all(address p) internal {
        _load(p);
        console2.log("A, gamma", IPool3(p).A(), IPool3(p).gamma());
        uint256[3] memory base = px;
        uint256 snap = vm.snapshotState();
        _one("large swap 0->1, prices unchanged", base, [uint256(100), 100, 100], 0, 1);
        vm.revertToState(snap);
        snap = vm.snapshotState();
        _one("large swap 2->0, prices unchanged", base, [uint256(100), 100, 100], 2, 0);
        vm.revertToState(snap);
        snap = vm.snapshotState();
        _one("prices -10%", base, [uint256(100), 90, 90], 3, 0);
        vm.revertToState(snap);
        snap = vm.snapshotState();
        _one("prices -50%", base, [uint256(100), 50, 50], 3, 0);
        vm.revertToState(snap);
        _one("prices x2 / x0.5", base, [uint256(100), 200, 50], 3, 0);
    }

    function _one(string memory name, uint256[3] memory base, uint256[3] memory k, uint256 i, uint256 j) internal {
        _setPrices(base);
        _arb();
        uint256[3] memory q;
        for (uint256 n; n < 3; n++) {
            q[n] = base[n] * k[n] / 100;
        }
        _setPrices(q);
        if (i < 3) {
            uint256 v0 = _value();
            _swap(i, j, IPool3(pool).balances(i) / 2);
            uint256 v1 = _value();
            console2.log("  value change by the swap, 1e-6:", v1 * 1e6 / v0);
        }
        uint256 v = _value();
        assertLe(v, _spot(), "never above the share of balances");
        _arb();
        uint256 over = _report(name, v);
        assertLe(over, 2000, "overstatement within 0.2%");
    }

    function _report(string memory name, uint256 v) internal view returns (uint256 over) {
        uint256 real = _spot();
        over = v > real ? (v - real) * 1e6 / real : 0;
        console2.log(name);
        console2.log("  valued before / real after arbitrage, USD", v / 1e18, real / 1e18);
        console2.log("  overstatement, 1e-6:", over, " understatement, 1e-6:", v < real ? (real - v) * 1e6 / real : 0);
    }

    function _load(address p) internal {
        pool = p;
        lp = registry.get_lp_token(p);
        if (lp == address(0)) lp = p;
        address[8] memory c = registry.get_coins(p);
        for (uint256 i; i < 3; i++) {
            coins[i] = c[i];
            dec[i] = IERC20Extended(c[i]).decimals();
            (bool ok,) = coins[i].call(abi.encodeWithSignature("approve(address,uint256)", p, type(uint256).max));
            assertTrue(ok, "approve");
        }
        px[0] = 1e18;
        px[1] = btc;
        px[2] = eth;
        if (p == 0x2889302a794dA87fBF1D6Db415C1492194663D13) px[2] = eth * IRate(coins[2]).stEthPerToken() / 1e18;
        // some pools list ETH before BTC
        if (IPool3(p).price_scale(0) < IPool3(p).price_scale(1)) (px[1], px[2]) = (px[2], px[1]);
        _setPrices(px);
    }

    function _setPrices(uint256[3] memory q) internal {
        address[] memory c = new address[](3);
        uint256[] memory v = new uint256[](3);
        uint8[] memory d = new uint8[](3);
        for (uint256 i; i < 3; i++) {
            (c[i], v[i], d[i]) = (coins[i], q[i], dec[i]);
            px[i] = q[i];
        }
        basket.setCoins(c, v, d);
    }

    function _value() internal view returns (uint256 v) {
        CurveLpValuation.PoolCoins memory data;
        data.coins = registry.get_coins(pool);
        data.balances = registry.get_balances(pool);
        uint256 supply = IERC20Extended(lp).totalSupply();
        (, bytes memory vp) = pool.staticcall(abi.encodeWithSignature("get_virtual_price()"));
        BalanceReport memory r = harness.cryptoswap(
            ProtectorV3(payable(address(basket))),
            data,
            CurveLpValuation.Position(supply, supply, abi.decode(vp, (uint256)))
        );
        for (uint256 i; i < r.count; i++) {
            for (uint256 j; j < 3; j++) {
                if (address(r.tokens[i]) == coins[j]) v += Math.mulDiv(r.amounts[i], px[j], 10 ** dec[j]);
            }
        }
    }

    function _spot() internal view returns (uint256 v) {
        for (uint256 i; i < 3; i++) {
            v += Math.mulDiv(IPool3(pool).balances(i), px[i], 10 ** dec[i]);
        }
    }

    function _fund(uint256 i, uint256 amount) internal {
        if (IERC20Extended(coins[i]).balanceOf(address(this)) < amount) deal(coins[i], address(this), amount * 2);
    }

    function _swap(uint256 i, uint256 j, uint256 dx) internal returns (bool ok) {
        _fund(i, dx);
        (ok,) = pool.call(abi.encodeWithSignature("exchange(uint256,uint256,uint256,uint256)", i, j, dx, 0));
    }

    function _arb() internal {
        uint256 f = 4;
        for (uint256 it; it < 260 && f < 60_000; it++) {
            (uint256 gain, uint256 bi, uint256 bj) = _best(f);
            if (gain == 0 || !_swap(bi, bj, IPool3(pool).balances(bi) / f)) f *= 2;
        }
        assertGe(f, 60_000, "arbitrage finished");
    }

    function _best(uint256 f) internal view returns (uint256 gain, uint256 bi, uint256 bj) {
        for (uint256 i; i < 3; i++) {
            uint256 dx = IPool3(pool).balances(i) / f;
            uint256 given = Math.mulDiv(dx, px[i], 10 ** dec[i]);
            for (uint256 j; j < 3; j++) {
                if (i == j) continue;
                try IPool3(pool).get_dy(i, j, dx) returns (uint256 dy) {
                    uint256 got = Math.mulDiv(dy, px[j], 10 ** dec[j]);
                    if (got > given && got - given > gain) (gain, bi, bj) = (got - given, i, j);
                } catch {}
            }
        }
    }
}
