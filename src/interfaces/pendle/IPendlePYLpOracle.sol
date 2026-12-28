// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

interface IPendlePYLpOracle {
    function getPtToSyRate(address market, uint32 duration) external view returns (uint256 pt_to_sy_rate);

    function getPtToAssetRate(address market, uint32 duration) external view returns (uint256 pt_to_asset_rate);

    function getOracleState(address market, uint32 duration)
        external
        view
        returns (bool increase_cardinality_required, uint16 cardinality_required, bool oldest_observation_satisfied);
}
