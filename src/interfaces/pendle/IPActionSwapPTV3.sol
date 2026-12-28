// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

enum SwapType {
    NONE,
    KYBERSWAP,
    ODOS,
    ETH_WETH,
    OKX,
    ONE_INCH,
    PARASWAP,
    RESERVE_2,
    RESERVE_3,
    RESERVE_4,
    RESERVE_5
}

enum OrderType {
    SY_FOR_PT,
    PT_FOR_SY,
    SY_FOR_YT,
    YT_FOR_SY
}

struct SwapData {
    SwapType swapType;
    address extRouter;
    bytes extCalldata;
    bool needScale;
}

struct TokenInput {
    address tokenIn;
    uint256 netTokenIn;
    address tokenMintSy;
    address pendleSwap;
    SwapData swapData;
}

struct TokenOutput {
    address tokenOut;
    uint256 minTokenOut;
    address tokenRedeemSy;
    address pendleSwap;
    SwapData swapData;
}

struct ApproxParams {
    uint256 guessMin;
    uint256 guessMax;
    uint256 guessOffchain;
    uint256 maxIteration;
    uint256 eps;
}

struct Order {
    uint256 salt;
    uint256 expiry;
    uint256 nonce;
    OrderType orderType;
    address token;
    address YT;
    address maker;
    address receiver;
    uint256 makingAmount;
    uint256 lnImpliedRate;
    uint256 failSafeRate;
    bytes permit;
}

struct FillOrderParams {
    Order order;
    bytes signature;
    uint256 makingAmount;
}

struct LimitOrderData {
    address limitRouter;
    uint256 epsSkipMarket;
    FillOrderParams[] normalFills;
    FillOrderParams[] flashFills;
    bytes optData;
}

interface IPActionSwapPTV3 {
    function swapExactTokenForPt(
        address receiver,
        address market,
        uint256 minimum_pt,
        ApproxParams calldata approximation,
        TokenInput calldata token_input,
        LimitOrderData calldata orders
    ) external payable returns (uint256 pt_received, uint256 sy_fee, uint256 intermediate_sy);

    function swapExactPtForToken(
        address receiver,
        address market,
        uint256 pt_amount,
        TokenOutput calldata token_output,
        LimitOrderData calldata orders
    ) external returns (uint256 tokens_received, uint256 sy_fee, uint256 intermediate_sy);
}
