// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {SharesMathLib} from "../../src/moolah/libraries/SharesMathLib.sol";

/// @notice Halmos symbolic checks for SharesMathLib.
/// Bounds: assets/totalAssets/totalShares < 2**64 to keep solver tractable.
contract SharesMathHalmos {
    uint256 internal constant BOUND = uint256(type(uint64).max);

    function _bound(uint256 x) internal pure returns (uint256) {
        // Halmos treats this as assumption via symbolic execution path; we use require-style guard.
        return x % BOUND;
    }

    function check_toSharesDown_noFreeValue(uint256 assets, uint256 totalAssets, uint256 totalShares) external pure {
        assets = _bound(assets);
        totalAssets = _bound(totalAssets);
        totalShares = _bound(totalShares);
        uint256 shares = SharesMathLib.toSharesDown(assets, totalAssets, totalShares);
        // no free value: assets obtained back by rounding up should not exceed original assets when converting back? 
        uint256 assetsBack = SharesMathLib.toAssetsUp(shares, totalAssets, totalShares);
        // sharesDown then assetsUp should not create assets from nothing relative to input
        // (round-trip in user's favor check is separate)
        assert(assetsBack <= assets + 1e6 + 1); // loose guard; main property below
    }

    function check_roundTrip_noProfit_supply(uint256 assets, uint256 totalAssets, uint256 totalShares) external pure {
        assets = _bound(assets);
        totalAssets = _bound(totalAssets);
        totalShares = _bound(totalShares);
        uint256 shares = SharesMathLib.toSharesDown(assets, totalAssets, totalShares);
        uint256 assetsBack = SharesMathLib.toAssetsUp(shares, totalAssets, totalShares);
        // supplying then withdrawing (down then up) must not profit the user
        assert(assetsBack <= assets);
    }

    function check_roundTrip_noProfit_withdraw(uint256 shares, uint256 totalAssets, uint256 totalShares) external pure {
        shares = _bound(shares);
        totalAssets = _bound(totalAssets);
        totalShares = _bound(totalShares);
        uint256 assets = SharesMathLib.toAssetsDown(shares, totalAssets, totalShares);
        uint256 sharesBack = SharesMathLib.toSharesUp(assets, totalAssets, totalShares);
        // withdrawing assets for shares (down) then converting back (up) must not profit user
        assert(sharesBack <= shares);
    }

    function check_toSharesUp_ge_toSharesDown(uint256 assets, uint256 totalAssets, uint256 totalShares) external pure {
        assets = _bound(assets);
        totalAssets = _bound(totalAssets);
        totalShares = _bound(totalShares);
        uint256 up = SharesMathLib.toSharesUp(assets, totalAssets, totalShares);
        uint256 down = SharesMathLib.toSharesDown(assets, totalAssets, totalShares);
        assert(up >= down);
    }

    function check_toAssetsUp_ge_toAssetsDown(uint256 shares, uint256 totalAssets, uint256 totalShares) external pure {
        shares = _bound(shares);
        totalAssets = _bound(totalAssets);
        totalShares = _bound(totalShares);
        uint256 up = SharesMathLib.toAssetsUp(shares, totalAssets, totalShares);
        uint256 down = SharesMathLib.toAssetsDown(shares, totalAssets, totalShares);
        assert(up >= down);
    }

    function check_monotonic_toSharesDown(uint256 a1, uint256 a2, uint256 totalAssets, uint256 totalShares) external pure {
        a1 = _bound(a1);
        a2 = _bound(a2);
        totalAssets = _bound(totalAssets);
        totalShares = _bound(totalShares);
        if (a1 > a2) return;
        uint256 s1 = SharesMathLib.toSharesDown(a1, totalAssets, totalShares);
        uint256 s2 = SharesMathLib.toSharesDown(a2, totalAssets, totalShares);
        assert(s1 <= s2);
    }

    function check_monotonic_toAssetsDown(uint256 s1, uint256 s2, uint256 totalAssets, uint256 totalShares) external pure {
        s1 = _bound(s1);
        s2 = _bound(s2);
        totalAssets = _bound(totalAssets);
        totalShares = _bound(totalShares);
        if (s1 > s2) return;
        uint256 a1 = SharesMathLib.toAssetsDown(s1, totalAssets, totalShares);
        uint256 a2 = SharesMathLib.toAssetsDown(s2, totalAssets, totalShares);
        assert(a1 <= a2);
    }
}
