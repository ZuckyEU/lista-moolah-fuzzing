// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Counter} from "./Counter.sol";

contract CounterHarness {
    Counter internal c;

    constructor() {
        c = new Counter();
    }

    // Intentionally always fails to produce a detectable marker in logs.
    function property_canary_LEAKCHECK() public returns (bool) {
        c.inc();
        return false;
    }
}
