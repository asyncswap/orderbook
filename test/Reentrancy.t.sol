// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test, stdError} from "forge-std/Test.sol";
import {VmSafe} from "forge-std/Vm.sol";
import {IHooks} from "v4-core/interfaces/IHooks.sol";
import {SwapParams} from "v4-core/interfaces/IPoolManager.sol";
import {TickMath} from "v4-core/libraries/TickMath.sol";
import {PoolSwapTest} from "v4-core/test/PoolSwapTest.sol";
import {Currency} from "v4-core/types/Currency.sol";
import {PoolKey} from "v4-core/types/PoolKey.sol";
import {AsyncSwap, Claims, Order} from "src/AsyncSwap.sol";
import {IFiller} from "src/IFiller.sol";
import {Base, Handler, ITokenHook} from "./AsyncSwap.t.sol";

/// @dev Calls back into the contract while a flash fill, or a token transfer, is still running. Every nested action is
///      also run on the plain book in `Handler`, so a wrong amount fails at once.
contract Attacker is Handler, IFiller, ITokenHook {
    struct Act {
        uint8 kind;
        uint8 who;
        bool isBuy;
        uint96 amount;
        uint8 price;
    }

    uint256 public deepest;
    uint256 public hookRuns;
    uint256 depthNow;
    Act[] hookActs;

    constructor(bool eth) Handler(eth) {
        _fund(address(this));
        _fundClaims(address(this));
        who[2] = address(this);
    }

    /// @dev Flash fills with `acts[at]`, and runs the rest inside its callback.
    function flash(Act[] calldata acts, uint256 at) external {
        Act calldata a = acts[at];
        uint256 amount = _amount(a.isBuy, a.amount, a.who);
        (uint256 paid, uint256 gross) = _plainMatch(a.isBuy, amount, _price(a.price));
        (uint256 cost, uint256 received) =
            _flash(a.isBuy, amount, _price(a.price), _mode(a.who), abi.encode(acts, at + 1));
        assertEq(cost, paid, "flash: paid");
        assertEq(received, gross - _fee(gross), "flash: received");
    }

    function _flash(bool isBuy, uint256 amount, uint256 limit, Claims claims, bytes memory rest)
        internal
        returns (uint256, uint256)
    {
        bool payClaims = claims == Claims.Pay || claims == Claims.Both;
        return swap.fill(s, u, isBuy, amount, limit, claims, abi.encode(rest, payClaims));
    }

    /// @dev A payout can call its owner, who trades before it returns. Its balances then can't be checked
    ///      here, and `check` and `exitAll` do it instead.
    function _paidOut(Order memory o, bool asClaims, uint256[4] memory had, uint256 left, uint256 due)
        internal
        view
        override
    {
        if (hookRuns == 0) super._paidOut(o, asClaims, had, left, due);
    }

    function _moved(address by, uint256[4] memory had, bool isBuy, uint256 cost, uint256 received, Claims claims)
        internal
        view
        override
    {
        if (hookRuns == 0) super._moved(by, had, isBuy, cost, received, claims);
    }

    function onFill(Currency input, Currency, uint256 owed, uint256, bytes calldata data) external {
        require(msg.sender == address(swap));
        (bytes memory rest, bool payClaims) = abi.decode(data, (bytes, bool));
        (Act[] memory acts, uint256 at) = abi.decode(rest, (Act[], uint256));
        if (++depthNow > deepest) deepest = depthNow;
        _run(acts, at);
        --depthNow;
        if (input.isAddressZero() && !payClaims) pm.settleFor{value: owed}(address(swap));
    }

    /// @dev Sells `amount` of base from this contract, without comparing balances: the refund re-enters.
    function fillRaw(uint256 amount) external {
        (uint256 paid,) = _plainMatch(false, amount, _price(0));
        (uint256 cost,) = swap.fill{value: _value(false, amount)}(s, u, false, amount, _price(0), Claims.None, "");
        assertEq(cost, paid);
    }

    function armHook(Act[] calldata acts) external {
        stock.setHook(address(this));
        usdc.setHook(address(this));
        for (uint256 i; i < acts.length; ++i) {
            hookActs.push(acts[i]);
        }
    }

    function disarmHook() external {
        stock.setHook(address(0));
        usdc.setHook(address(0));
        delete hookActs;
    }

    /// @dev One armed action per token movement.
    function onTokenMove() external {
        _onMove();
    }

    /// @dev ETH payouts and refunds call their receiver too.
    receive() external payable {
        _onMove();
    }

    function _onMove() internal {
        if (hookActs.length == 0) return;
        Act[] memory one = new Act[](1);
        one[0] = hookActs[hookActs.length - 1];
        hookActs.pop();
        ++hookRuns;
        // Also the PoolManager's own payment steps, which a fill is in the middle of.
        if (one[0].kind % 8 == 6) pm.sync(one[0].isBuy ? s : u);
        else if (one[0].kind % 8 == 7) pm.settle();
        else _run(one, 0);
    }

    function _run(Act[] memory acts, uint256 at) internal {
        for (uint256 i = at; i < acts.length; ++i) {
            Act memory a = acts[i];
            uint256 k = a.kind % 6;
            bytes memory call;
            if (k == 0) call = abi.encodeCall(this.place, (a.who, a.isBuy, a.amount, a.price, a.who));
            else if (k == 1) call = abi.encodeCall(this.fill, (a.who, a.isBuy, a.amount, a.price, a.who));
            else if (k == 2) call = abi.encodeCall(this.claim, (a.price));
            else if (k == 3) call = abi.encodeCall(this.cancel, (a.price));
            else if (k == 4) call = abi.encodeCall(this.collect, (a.isBuy));
            else call = abi.encodeCall(this.flash, (acts, i));
            (bool ok, bytes memory why) = address(this).call(call);
            // Two refusals are right, and undo that action only: paying out more than has been paid in so far, and an
            // order that an action still running has closed.
            bytes32 error = keccak256(why);
            if (
                !ok && error != keccak256(stdError.arithmeticError)
                    && error != keccak256(abi.encodePacked(AsyncSwap.OrderClosed.selector))
            ) {
                assembly {
                    revert(add(why, 32), mload(why))
                }
            }
            if (k == 5 && ok) return; // it ran the rest
        }
    }
}

contract ReentrancyTest is Test {
    Attacker a;

    function _eth() internal pure virtual returns (bool) {
        return false;
    }

    function setUp() public {
        a = new Attacker(_eth());
        // Deep books on both sides, some of them the attacker's own.
        for (uint256 i; i < 12; ++i) {
            a.place(i, i % 2 == 0, i % 2 == 0 ? 1e9 : 4e18, i % 2 == 0 ? i % 3 : 4 + i % 3, 1);
        }
    }

    function _copy(Attacker.Act[6] memory acts, uint256 n) internal pure returns (Attacker.Act[] memory out) {
        out = new Attacker.Act[](n);
        for (uint256 i; i < n; ++i) {
            out[i] = acts[i];
        }
    }

    /// @dev Makes an action trade with the book, so its callback runs.
    function _cross(Attacker.Act memory act) internal pure {
        act.price = act.isBuy ? 6 : 0;
        act.amount = uint96(act.isBuy ? bound(act.amount, 1e8, 1e12) : bound(act.amount, 1e16, 1e20));
        if (act.who % 8 == 0) act.who = 1; // not dust
    }

    /// @dev Places, fills, claims, cancels, collects and flash fills again, up to six deep, inside a flash fill.
    function testFuzz_anythingInsideAFlashFill(Attacker.Act[6] memory acts) public {
        _cross(acts[0]);
        a.flash(_copy(acts, 6), 0);
        assertGt(a.deepest(), 0, "the callback ran");
        a.check();
        a.exitAll();
    }

    /// @dev A refusal by a contract is fine. A failed assertion, which a token or the PoolManager may have wrapped, is not.
    function _noFailedCheck(bytes memory why) internal pure {
        bytes4 failed = bytes4(keccak256("CheatcodeError(string)"));
        for (uint256 i; i + 4 <= why.length; ++i) {
            bytes4 x;
            assembly {
                x := mload(add(add(why, 32), i))
            }
            if (x == failed) revert(string.concat("a check failed inside: ", string(why)));
        }
    }

    /// @dev The same from inside token transfers, for tokens that call their holder. Such a fill may revert. If it
    ///      doesn't, nothing may be missing.
    function testFuzz_tokensThatCallBack(Attacker.Act[6] memory acts, Attacker.Act[6] memory inTransfers, uint8 first)
        public
    {
        _cross(acts[0]);
        a.armHook(_copy(inTransfers, 6));
        if (first % 3 == 0) {
            try a.cancel(acts[1].price) {}
            catch (bytes memory why) {
                _noFailedCheck(why);
            }
        } else if (first % 3 == 1) {
            try a.claim(acts[1].price) {}
            catch (bytes memory why) {
                _noFailedCheck(why);
            }
        } else {
            try a.flash(_copy(acts, 3), 0) {}
            catch (bytes memory why) {
                _noFailedCheck(why);
            }
        }
        a.disarmHook();
        a.check();
        a.exitAll();
    }

    function test_flashFillsNest() public {
        Attacker.Act[] memory acts = new Attacker.Act[](5);
        for (uint256 i; i < 5; ++i) {
            acts[i] = Attacker.Act(5, 1, i % 2 == 0, i % 2 == 0 ? 1e8 : 1e17, i % 2 == 0 ? 6 : 0);
        }
        a.flash(acts, 0);
        assertEq(a.deepest(), 5);
        a.check();
        a.exitAll();
    }

    /// @dev A token calls its holder while a payout is under way, and the holder asks for the same payout again.
    function test_payoutsCannotBeTakenTwice() public {
        for (uint256 again = 2; again < 4; ++again) {
            uint256 snapshot = vm.snapshotState();
            a.place(2, false, 4e18, 3, 1); // the attacker's order, at the best price
            a.fill(1, true, 5e8, 6, 1);
            Attacker.Act[] memory acts = new Attacker.Act[](4);
            for (uint256 i; i < 4; ++i) {
                acts[i] = Attacker.Act(uint8(again), 1, false, 0, 12);
            }
            a.armHook(acts);
            if (again == 2) a.claim(12);
            else a.cancelAs(12, false);
            assertGt(a.hookRuns(), 0, "the token called back");
            a.disarmHook();
            a.check();
            a.exitAll();
            vm.revertToState(snapshot);
        }
    }

    /// @dev An ETH refund calls the taker. Its own later fills must not eat into it, or into anyone's deposit.
    function test_refundIsPaidOnce() public {
        if (!_eth()) return;
        Attacker.Act[] memory acts = new Attacker.Act[](3);
        for (uint256 i; i < 3; ++i) {
            acts[i] = Attacker.Act(1, 2, false, 1e20, 0);
        }
        a.armHook(acts);
        a.fillRaw(1e20);
        assertEq(a.hookRuns(), 3);
        a.disarmHook();
        a.check();
        a.exitAll();
    }
}

contract EthReentrancyTest is ReentrancyTest {
    function _eth() internal pure override returns (bool) {
        return true;
    }
}

/// @notice Checks, effects, interactions: no function writes storage once it has called another contract.
contract OrderOfEffectsTest is Base {
    Order mine;

    function _eth() internal pure virtual returns (bool) {
        return false;
    }

    receive() external payable {}

    function setUp() public {
        _deploy(_eth());
        _fund(address(this));
        stock.approve(address(swap), type(uint256).max);
        usdc.approve(address(swap), type(uint256).max);
        _place(maker, false, 10e18, P250);
        (mine,,) = swap.place(s, u, true, 2_490e6, 249e18, Claims.None);
        vm.prank(taker);
        swap.fill{value: _value(false, 4e18)}(s, u, false, 4e18, 249e18, Claims.None, "");
    }

    function _check(string memory what) internal {
        VmSafe.AccountAccess[] memory seen = vm.stopAndReturnStateDiff();
        bool called;
        uint256 writes;
        for (uint256 i; i < seen.length; ++i) {
            if (seen[i].account == address(swap)) {
                for (uint256 j; j < seen[i].storageAccesses.length; ++j) {
                    VmSafe.StorageAccess memory x = seen[i].storageAccesses[j];
                    if (x.account != address(swap) || !x.isWrite) continue;
                    assertFalse(called, string.concat(what, ": a write after an outside call"));
                    ++writes;
                }
            } else if (seen[i].accessor == address(swap) && seen[i].kind == VmSafe.AccountAccessKind.Call) {
                called = true;
            }
        }
        assertGt(writes, 0, what);
        assertTrue(called, what);
    }

    function test_writesComeBeforeOutsideCalls() public {
        vm.startStateDiffRecording();
        swap.place(s, u, true, 5_000e6, P250, Claims.None); // trades and rests
        _check("place");

        vm.startStateDiffRecording();
        swap.claim(mine);
        _check("claim");

        vm.prank(taker);
        swap.fill{value: _value(false, 30e18)}(s, u, false, 30e18, P250, Claims.None, ""); // empties the better level
        vm.prank(taker);
        swap.fill{value: _value(false, 1e18)}(s, u, false, 1e18, 249e18, Claims.None, "");
        vm.startStateDiffRecording();
        swap.cancel(mine, false); // pays both what sold and what is left
        _check("cancel");

        _place(maker, true, 2_490e6, 249e18);
        vm.startStateDiffRecording();
        swap.fill{value: _value(false, 1e18)}(s, u, false, 1e18, 249e18, Claims.None, "");
        _check("fill");

        vm.startStateDiffRecording();
        swap.collect(s);
        _check("collect");

        (Currency x, Currency y) = s < u ? (s, u) : (u, s);
        PoolKey memory key = PoolKey(x, y, 3000, 60, IHooks(address(swap)));
        pm.initialize(key, 1 << 96);
        PoolSwapTest router = new PoolSwapTest(pm);
        stock.approve(address(router), type(uint256).max);
        SwapParams memory sell =
            SwapParams(x == s, -20e18, x == s ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1);
        vm.startStateDiffRecording();
        router.swap{value: _value(false, 20e18)}(
            key, sell, PoolSwapTest.TestSettings(false, false), abi.encode(address(this), s, 249e18, false)
        );
        _check("swap");
    }
}

contract EthOrderOfEffectsTest is OrderOfEffectsTest {
    function _eth() internal pure override returns (bool) {
        return true;
    }
}
