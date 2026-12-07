// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {MathLib, WAD} from "../../src/moolah/libraries/MathLib.sol";
import {LIQUIDATION_CURSOR, MAX_LIQUIDATION_INCENTIVE_FACTOR} from "../../src/moolah/libraries/ConstantsLib.sol";

/// @notice Halmos checks for liquidation incentive factor bounds.
/// Bounds: lltv < 2**64 and <= WAD.
contract LiquidationMathHalmos {
    using MathLib for uint256;

    function check_liquidationIncentiveFactor_bounds(uint256 lltv) external pure {
        lltv = lltv % (uint256(type(uint64).max));
        // Moolah requires lltv enabled and < WAD in practice; guard to valid range
        if (lltv >= WAD) return;
        uint256 factor = MAX_LIQUIDATION_INCENTIVE_FACTOR;
        uint256 computed = WAD.wDivDown(WAD - LIQUIDATION_CURSOR.wMulDown(WAD - lltv));
        if (computed < factor) factor = computed;
        // lower bound: at least WAD (1x) when lltv is 0? actually cursor gives >=1x in normal ranges
        assert(factor <= MAX_LIQUIDATION_INCENTIVE_FACTOR);
        assert(factor >= WAD); // no negative/under-1 incentive in valid range
    }
}
