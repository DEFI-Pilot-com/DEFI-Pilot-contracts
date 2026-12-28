// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {Config, ProtectorV3, ProtocolAction, TokenConfig} from "../../../src/ProtectorV3.sol";
import {ProtocolAddressesConfig} from "../../../test/config/ProtocolAddressesConfig.sol";
import {IERC20Extended} from "../../../src/interfaces/IERC20Extended.sol";
import {IProtocolReaderV2} from "../../../src/interfaces/IProtocolReaderV2.sol";
import {IChainlinkAggregator} from "../../../src/interfaces/chainLink/IChainlinkAggregator.sol";
import {
    ApproxParams,
    IPActionSwapPTV3,
    LimitOrderData,
    SwapData,
    SwapType,
    TokenInput,
    TokenOutput
} from "../../../src/interfaces/pendle/IPActionSwapPTV3.sol";
import {ProdReader2} from "../../../src/protocolReaders/ProdReader2.sol";
import {ProtectorTestBase} from "../../helpers/ProtectorTestBase.sol";

// Protocol functions used by the independent valuation, taken from the protocols' own sources:
// github.com/pendle-finance/pendle-core-v2-public (PendleMarketV7, SYBase, PendleYieldToken, router facets).

interface IPendleMarketView {
    function readTokens() external view returns (address sy, address pt, address yt);
    function expiry() external view returns (uint256);
    function isExpired() external view returns (bool);
}

interface IPendleSy {
    function exchangeRate() external view returns (uint256);
    function assetInfo() external view returns (uint8, address, uint8);
    function yieldToken() external view returns (address);
    function previewDeposit(address tokenIn, uint256 amountTokenToDeposit) external view returns (uint256);
    function previewRedeem(address tokenOut, uint256 amountSharesToRedeem) external view returns (uint256);
}

interface IPendleOracle {
    function getPtToSyRate(address market, uint32 duration) external view returns (uint256);
}

interface IPendleYt {
    function redeemPY(address receiver) external returns (uint256);
    function pyIndexStored() external view returns (uint256);
}

interface IPendleRouterExits {
    function swapExactPtForSy(
        address receiver,
        address market,
        uint256 exactPtIn,
        uint256 minSyOut,
        LimitOrderData calldata limit
    ) external returns (uint256 netSyOut, uint256 netSyFee);

    function redeemPyToToken(address receiver, address yt, uint256 netPyIn, TokenOutput calldata output)
        external
        returns (uint256 netTokenOut, uint256 netSyInterm);
}

/// @notice Stand of the Pendle PT fork tests: a Protector over one real production reader on a pinned fork, and an
///         independent valuation of everything it holds at Chainlink prices read here, not through the Protector.
abstract contract PendleForkBase is ProtectorTestBase {
    address internal mainToken;
    address internal wrappedNative;
    address[] internal basket;
    mapping(address => address) internal feedOf;
    uint256 internal blockSeconds = 2;
    /// @notice Optional second reader at READER_INDEX + 1, e.g. a maintenance reader; its address must be the higher.
    IProtocolReaderV2 internal secondReader;

    uint8 internal constant PENDLE_SLOT = 129;

    ProdReader2 internal reader;
    address internal router;
    address internal oracle;

    function _deployProtector(
        IProtocolReaderV2 protocolReader,
        address main,
        address weth,
        address usdc,
        address sequencerFeed,
        address[] memory tokens,
        address[] memory feeds
    ) internal {
        mainToken = main;
        wrappedNative = weth;
        for (uint256 i; i < tokens.length; i++) {
            feedOf[tokens[i]] = feeds[i];
        }
        for (uint256 i = 1; i < tokens.length; i++) {
            for (uint256 j = i; j > 0 && tokens[j] < tokens[j - 1]; j--) {
                (tokens[j], tokens[j - 1]) = (tokens[j - 1], tokens[j]);
            }
        }
        basket = tokens;

        Config memory config;
        config.pilot = PILOT;
        config.platform = PLATFORM;
        config.main_token = IERC20Extended(main);
        config.accumulated_decrease_expiry_seconds = 1 days;
        config.accumulated_decrease_limit = 5e16;
        config.action_balance_delta_limit = 1e16;
        config.action_balance_rounding_limit = 1e15;
        config.max_mt_total_tvl = type(uint128).max;
        config.hwm_fee = 1500;
        config.hwm_fee_proportion = 5000;
        config.exit_fee = 10;
        config.regular_hwm_fee_cooldown_seconds = 30 days;
        config.tokens = new TokenConfig[](tokens.length);
        for (uint256 i; i < tokens.length; i++) {
            IChainlinkAggregator feed = IChainlinkAggregator(feedOf[tokens[i]]);
            config.tokens[i] = TokenConfig({
                token: IERC20Extended(tokens[i]),
                token_decimals: IERC20Extended(tokens[i]).decimals(),
                price_feed: feed,
                heartbeat_minutes: type(uint16).max,
                feed_decimals: feed.decimals(),
                is_usd_denominated: true,
                is_synthetic: false
            });
        }
        uint256 readerCount = address(secondReader) == address(0) ? 1 : 2;
        config.protocol_readers = new IProtocolReaderV2[](readerCount);
        config.protocol_readers[0] = protocolReader;
        config.contract_permissions = new bytes32[](readerCount);
        config.contract_permissions[0] = bytes32(type(uint256).max);
        if (readerCount == 2) {
            config.protocol_readers[1] = secondReader;
            config.contract_permissions[1] = bytes32(type(uint256).max);
        }
        config.sequencer_feed_address = IChainlinkAggregator(sequencerFeed);
        config.native_wrapper = IERC20Extended(weth);
        config.weth = config.native_wrapper;
        config.usdc = IERC20Extended(usdc);
        config.action_lock_seconds = 1;
        protector = new ProtectorV3(config);
    }

    /// @notice Main-token value of a token amount at the Chainlink prices of the token and of the main token.
    function _mtValue(address token, uint256 amount) internal view returns (uint256) {
        if (amount == 0 || token == mainToken) return amount;
        (uint256 price, uint256 scale) = _usdPrice(token);
        (uint256 mainPrice, uint256 mainScale) = _usdPrice(mainToken);
        return Math.mulDiv(amount * price, mainScale, mainPrice * scale);
    }

    function _usdPrice(address token) private view returns (uint256 price, uint256 scale) {
        IChainlinkAggregator feed = IChainlinkAggregator(feedOf[token]);
        require(address(feed) != address(0), "token has no feed in the stand");
        (, int256 answer,,,) = feed.latestRoundData();
        price = uint256(answer);
        scale = 10 ** (uint256(feed.decimals()) + IERC20Extended(token).decimals());
    }

    /// @notice Value of the basket tokens held by the Protector itself; native counts as the wrapped native token.
    function _walletValue() internal view returns (uint256 value) {
        for (uint256 i; i < basket.length; i++) {
            uint256 amount = IERC20Extended(basket[i]).balanceOf(address(protector));
            if (basket[i] == wrappedNative) amount += address(protector).balance;
            value += _mtValue(basket[i], amount);
        }
    }

    /// @notice Moves time and the block number together, as the chain does: Pendle YT caches its PY index per block.
    function _advanceTo(uint256 timestamp) internal {
        vm.roll(block.number + (timestamp - block.timestamp) / blockSeconds + 1);
        vm.warp(timestamp);
    }

    /// @notice Re-dates the latest answer of every basket feed to now, at the same price, for a step that jumps past
    ///      the stand's heartbeat (65 535 minutes).
    function _refreshFeeds() internal {
        for (uint256 i; i < basket.length; i++) {
            IChainlinkAggregator feed = IChainlinkAggregator(feedOf[basket[i]]);
            (uint80 roundId, int256 answer,,, uint80 answeredInRound) = feed.latestRoundData();
            vm.mockCall(
                address(feed),
                abi.encodeWithSelector(IChainlinkAggregator.latestRoundData.selector),
                abi.encode(roundId, answer, block.timestamp, block.timestamp, answeredInRound)
            );
        }
    }

    function _nav() internal view returns (uint256) {
        int256 nav = protector.getMainTokenTotalBalance();
        assertGe(nav, 0, "negative NAV");
        return uint256(nav);
    }

    /// @notice NAV must lie in [expected - below, expected + above].
    function _assertNav(uint256 expected, uint256 below, uint256 above, string memory step) internal view {
        uint256 nav = _nav();
        assertLe(nav, expected + above, step);
        assertGe(nav + below, expected, step);
    }

    function _run(ProtocolAction memory action) internal {
        ProtocolAction[] memory actions = new ProtocolAction[](1);
        actions[0] = action;
        vm.prank(PILOT);
        protector.performMultipleActions(actions, new bytes(0));
    }

    function _call(
        uint8 slot,
        address[] memory tokens,
        uint256[] memory amounts,
        uint256 nativeValue,
        bytes memory data
    ) internal pure returns (ProtocolAction memory) {
        IERC20Extended[] memory approved = new IERC20Extended[](tokens.length);
        for (uint256 i; i < tokens.length; i++) {
            approved[i] = IERC20Extended(tokens[i]);
        }
        return ProtocolAction({
            reader_index: READER_INDEX,
            contract_index: slot,
            approved_tokens: approved,
            approved_amounts: amounts,
            donation_mt_amount: 0,
            native_value: nativeValue,
            data: data,
            relative_amount_slot_indexes: new bytes(0)
        });
    }

    function _unbind(uint8 slot) internal {
        _run(_activateContract(slot, new bytes(0)));
        assertEq(uint256(_getActiveContractFlags()) & (uint256(1) << slot), 0, "slot is still active");
        assertEq(protector.reader_data(protector.getProtocolReader(READER_INDEX), slot).length, 0, "slot data left");
    }

    function _one(address a) internal pure returns (address[] memory one) {
        one = new address[](1);
        one[0] = a;
    }

    function _oneAmount(uint256 a) internal pure returns (uint256[] memory one) {
        one = new uint256[](1);
        one[0] = a;
    }

    /// @notice Revert data of performMultipleActions when the called protocol reverts: the protocol revert data is
    ///         re-raised as an Error(string) message.
    function _bubbled(bytes memory protocolRevertData) internal pure returns (bytes memory) {
        return abi.encodeWithSignature("Error(string)", string(protocolRevertData));
    }

    function _deployPendle(
        ProtocolAddressesConfig.Dev1ReaderConfig memory chain,
        address main,
        address weth,
        address usdc,
        address sequencerFeed,
        address[] memory tokens,
        address[] memory feeds
    ) internal {
        router = chain.pendleRouter;
        oracle = chain.pendleOracle;
        reader = new ProdReader2(
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            chain.pendleRouter,
            chain.pendleOracle,
            chain.pendleMarketFactory,
            chain.pendleMarketFactoryV3,
            chain.pendleMarketFactoryV4,
            chain.pendleMarketFactoryV5,
            chain.pendleMarketFactoryV6,
            chain.pendleGaugeController,
            address(0),
            address(0),
            address(0),
            address(0),
            address(0),
            address(0)
        );
        _deployProtector(IProtocolReaderV2(address(reader)), main, weth, usdc, sequencerFeed, tokens, feeds);
    }

    function _pt(address market) internal view returns (address pt) {
        (, pt,) = IPendleMarketView(market).readTokens();
    }

    function _ptBalance(address market) internal view returns (uint256) {
        return IERC20Extended(_pt(market)).balanceOf(address(protector));
    }

    /// @notice Minimum outputs the pilot sets, 0.5 % below the output at Pendle's 15-minute TWAP PT/SY rate, as
    ///      test/integration/PendleTest.t.sol does; the reader takes up to ACTION_BALANCE_DELTA_LIMIT (1 %).
    function _minPtOut(address market, address tokenIn, uint256 amountIn) internal view returns (uint256) {
        (address sy,,) = IPendleMarketView(market).readTokens();
        return IPendleSy(sy).previewDeposit(tokenIn, amountIn) * 1e18 / IPendleOracle(oracle).getPtToSyRate(market, 900)
            * 995 / 1000;
    }

    function _minTokenOut(address market, uint256 ptAmount, address tokenOut) internal view returns (uint256) {
        (address sy,,) = IPendleMarketView(market).readTokens();
        return IPendleSy(sy).previewRedeem(tokenOut, ptAmount * IPendleOracle(oracle).getPtToSyRate(market, 900) / 1e18)
            * 995 / 1000;
    }

    function _buyPtData(address market, address tokenIn, uint256 amountIn) internal view returns (bytes memory) {
        return _buyPtData(market, tokenIn, amountIn, _minPtOut(market, tokenIn, amountIn));
    }

    function _buyPtData(address market, address tokenIn, uint256 amountIn, uint256 minPtOut)
        internal
        view
        returns (bytes memory)
    {
        LimitOrderData memory noLimit;
        return abi.encodeWithSelector(
            IPActionSwapPTV3.swapExactTokenForPt.selector,
            address(protector),
            market,
            minPtOut,
            ApproxParams(0, type(uint256).max, 0, 256, 1e14),
            TokenInput({
                tokenIn: tokenIn,
                netTokenIn: amountIn,
                tokenMintSy: tokenIn,
                pendleSwap: address(0),
                swapData: SwapData(SwapType.NONE, address(0), "", false)
            }),
            noLimit
        );
    }

    /// @notice Buys PT for an exact amount of an SY input token; tokenIn = address(0) pays native.
    function _buyPt(address market, address tokenIn, uint256 amountIn) internal {
        bytes memory data = _buyPtData(market, tokenIn, amountIn);
        if (tokenIn == address(0)) _run(_call(PENDLE_SLOT, new address[](0), new uint256[](0), amountIn, data));
        else _run(_call(PENDLE_SLOT, _one(tokenIn), _oneAmount(amountIn), 0, data));
    }

    function _sellPtData(address market, uint256 ptAmount, address tokenOut) internal view returns (bytes memory) {
        return _sellPtData(market, ptAmount, tokenOut, _minTokenOut(market, ptAmount, tokenOut));
    }

    function _sellPtData(address market, uint256 ptAmount, address tokenOut, uint256 minTokenOut)
        internal
        view
        returns (bytes memory)
    {
        LimitOrderData memory noLimit;
        return abi.encodeWithSelector(
            IPActionSwapPTV3.swapExactPtForToken.selector,
            address(protector),
            market,
            ptAmount,
            TokenOutput({
                tokenOut: tokenOut,
                minTokenOut: minTokenOut,
                tokenRedeemSy: tokenOut,
                pendleSwap: address(0),
                swapData: SwapData(SwapType.NONE, address(0), "", false)
            }),
            noLimit
        );
    }

    /// @notice What a redemption of matured PT pays: the YT gives PT / max(SY.exchangeRate, pyIndexStored) SY
    ///      (PendleYieldToken._pyIndexCurrent, _calcSyRedeemableFromPY), which the SY redeems into the token.
    function _redeemPayout(address market, uint256 ptAmount, address tokenOut) internal view returns (uint256) {
        (address sy,, address yt) = IPendleMarketView(market).readTokens();
        uint256 index = Math.max(IPendleSy(sy).exchangeRate(), IPendleYt(yt).pyIndexStored());
        return IPendleSy(sy).previewRedeem(tokenOut, ptAmount * 1e18 / index);
    }

    /// @notice Redemption of matured PT through the market's YT; a matured PT is one unit of the SY asset.
    function _redeemPtData(address market, uint256 ptAmount, address tokenOut, uint256 minTokenOut)
        internal
        view
        returns (bytes memory)
    {
        (,, address yt) = IPendleMarketView(market).readTokens();
        return abi.encodeWithSelector(
            IPendleRouterExits.redeemPyToToken.selector,
            address(protector),
            yt,
            ptAmount,
            TokenOutput({
                tokenOut: tokenOut,
                minTokenOut: minTokenOut,
                tokenRedeemSy: tokenOut,
                pendleSwap: address(0),
                swapData: SwapData(SwapType.NONE, address(0), "", false)
            })
        );
    }

    function _sellPt(address market, uint256 ptAmount, address tokenOut) internal {
        _run(_call(PENDLE_SLOT, _one(_pt(market)), _oneAmount(ptAmount), 0, _sellPtData(market, ptAmount, tokenOut)));
    }

    /// @notice Value of SY shares: the SY asset at SY.exchangeRate when the stand prices the asset, otherwise the
    ///         yield token the SY redeems to.
    function _syValue(address sy, uint256 shares) internal view returns (uint256) {
        (, address asset,) = IPendleSy(sy).assetInfo();
        if (feedOf[asset] != address(0)) return _mtValue(asset, shares * IPendleSy(sy).exchangeRate() / 1e18);
        address yieldToken = IPendleSy(sy).yieldToken();
        return _mtValue(yieldToken, IPendleSy(sy).previewRedeem(yieldToken, shares));
    }

    /// @notice What the Protector's PT returns now: sold for SY in the market before expiry, redeemed through the YT
    ///         after it; run on a snapshot that is rolled back.
    function _ptExitValue(address market) internal returns (uint256 value) {
        (address sy, address pt, address yt) = IPendleMarketView(market).readTokens();
        uint256 ptAmount = IERC20Extended(pt).balanceOf(address(protector));
        if (ptAmount == 0) return 0;
        uint256 snapshot = vm.snapshotState();
        uint256 shares;
        vm.startPrank(address(protector));
        if (IPendleMarketView(market).isExpired()) {
            IERC20Extended(pt).transfer(yt, ptAmount);
            shares = IPendleYt(yt).redeemPY(address(protector));
        } else {
            LimitOrderData memory noLimit;
            IERC20Extended(pt).approve(router, ptAmount);
            (shares,) = IPendleRouterExits(router).swapExactPtForSy(address(protector), market, ptAmount, 0, noLimit);
        }
        vm.stopPrank();
        value = _syValue(sy, shares);
        vm.revertToState(snapshot);
    }

    /// @notice NAV against wallet + PT exit value. DFP prices PT at the 15-min TWAP of Pendle's oracle, which
    ///         leaves out the swap fee and price impact a sale pays: NAV above the sale by at most 0.059% of the PT was
    ///         measured for the trades here (up to 2% of a market's liquidity), so 0.1% of the PT above. Below, the
    ///         TWAP lag after our own trade and a matured PT read through the oracle (0.31% measured), so 0.5%.
    function _assertPtNav(address market, string memory step) internal {
        uint256 pt = _ptExitValue(market);
        uint256 expected = _walletValue() + pt;
        _assertNav(expected, pt / 200 + 10, pt / 1000 + expected / 1e6 + 10, step);
    }
}
