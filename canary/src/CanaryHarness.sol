// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

contract CanaryHarness {
    // Intentionally always fails to produce a detectable marker in logs.
    function property_canary_LEAKCHECK() public pure returns (bool) {
        return false;
    }
}
