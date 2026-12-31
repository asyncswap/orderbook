// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {PoolBase} from "./Orderbook.t.sol";
import {Orderbook} from "src/Orderbook.sol";

/// From a source review: the deposit is capped (`RangeTooLarge`), but accrued LP fees are not, so cancel and claim must
/// stay possible for an order that has earned heavy fees. The int128 ceiling the pool would hit is far beyond any real
/// token supply; these cover the reachable envelope.
contract ReviewHardeningTest is PoolBase {
    function setUp() public {
        _deploy(false);
    }

    function test_heavyFeesStillAllowCancel() public {
        (uint256 id, uint256 paid) = _place(ana, 100, true, 1e18);
        // Trade back and forth inside the one-tick range, piling up LP fees without crossing it.
        for (uint256 i; i < 50; ++i) {
            _moveTo(104);
            _moveTo(100);
        }
        assertFalse(orders.getOrderbook(id).filled, "must not have crossed");
        (uint256 amount0, uint256 amount1) = _cancel(ana, id);
        assertGt(amount0, paid, "deposit plus currency0 fees");
        assertGt(amount1, 0, "currency1 fees");
    }

    function test_heavyFeesStillAllowClaim() public {
        (uint256 id,) = _place(ana, 100, true, 1e18);
        for (uint256 i; i < 50; ++i) {
            _moveTo(104);
            _moveTo(100);
        }
        _moveTo(120); // now cross it; afterSwap fills it
        assertTrue(orders.getOrderbook(id).filled, "must be filled");
        (, uint256 amount1) = orders.claim(id, ana);
        assertGt(amount1, 0, "proceeds paid");
    }
}
