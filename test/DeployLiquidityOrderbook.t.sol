// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {PoolManager} from "v4-core/PoolManager.sol";
import {Hooks} from "v4-core/libraries/Hooks.sol";
import {StateLibrary} from "v4-core/libraries/StateLibrary.sol";
import {Currency} from "v4-core/types/Currency.sol";
import {PoolKey} from "v4-core/types/PoolKey.sol";
import {Chains} from "script/Chains.sol";
import {DeployLiquidityOrderbook} from "script/08_DeployLiquidityOrderbook.s.sol";
import {CreateLiquidityPool} from "script/09_CreateLiquidityPool.s.sol";
import {LiquidityOrderbook} from "src/LiquidityOrderbook.sol";
import {Token} from "./AsyncSwap.t.sol";

contract DeployLiquidityOrderbookTest is Test {
    using StateLibrary for PoolManager;

    PoolManager pm = new PoolManager(address(this));
    DeployLiquidityOrderbook script = new DeployLiquidityOrderbook();
    Token usdc = new Token(6);

    function _deploy(address token, string memory minimum) internal returns (LiquidityOrderbook) {
        return script.deploy(address(pm), token, "", minimum);
    }

    function test_deploys() public {
        LiquidityOrderbook o = _deploy(address(usdc), "10");
        assertEq(address(o.poolManager()), address(pm));
        assertEq(Currency.unwrap(o.usdc()), address(usdc));
        assertEq(o.minimum(), 10e6);
        assertEq(uint160(address(o)) & Hooks.ALL_HOOK_MASK, Hooks.BEFORE_INITIALIZE_FLAG | Hooks.AFTER_SWAP_FLAG);
        assertEq(_deploy(address(usdc), "2.5").minimum(), 2.5e6);
        assertTrue(address(_deploy(address(usdc), "10")) != address(o)); // again, at another address
    }

    function test_refusesWrongSettings() public {
        vm.expectRevert("no PoolManager here");
        script.deploy(address(1), address(usdc), "", "10");
        vm.expectRevert("no USDC here");
        _deploy(address(1), "10");
        vm.expectRevert("MINIMUM must be more than zero");
        _deploy(address(usdc), "0");
        vm.expectRevert("too many decimals");
        _deploy(address(usdc), "0.0000001");
        vm.expectRevert("USDC is native only on Arc"); // it would be ether
        _deploy(address(0), "10");

        vm.mockCall(address(usdc), abi.encodeWithSignature("symbol()"), abi.encode("USDC"));
        vm.expectRevert("not the dollar token");
        script.deploy(address(pm), address(usdc), "USDG", "10");
        script.deploy(address(pm), address(usdc), "USDC", "10");
        address other = address(new Token(18));
        vm.mockCall(other, abi.encodeWithSignature("symbol()"), abi.encode("USDC"));
        vm.expectRevert("expected 6 decimals");
        script.deploy(address(pm), other, "USDC", "10");
    }

    function test_nativeUsdcOnArc() public {
        vm.chainId(5042);
        LiquidityOrderbook o = _deploy(address(0), "10");
        assertTrue(o.usdc().isAddressZero());
        assertEq(o.minimum(), 10e18);
    }

    function test_everyChainIsComplete() public pure {
        uint256[6] memory ids = [uint256(130), 4663, 5042, 8453, 1301, 46630];
        for (uint256 i; i < ids.length; ++i) {
            Chains.Chain memory c = Chains.get(ids[i]);
            assertTrue(c.poolManager != address(0) && c.usdc != address(0) && bytes(c.symbol).length == 4);
        }
        assertEq(Chains.get(1).poolManager, address(0));
    }

    /// @dev ETH at $3,000 comes before USDC. A token at $250 comes on either side of it.
    function test_createsPools() public {
        LiquidityOrderbook o = _deploy(address(usdc), "10");
        _creates(o, Currency.wrap(address(0)), 3000e6 * 1e30 / 1e18, 3000);
        (bool before, bool after_) = (false, false);
        while (!before || !after_) {
            Token t = new Token(18);
            if (address(t) < address(usdc)) before = true;
            else after_ = true;
            _creates(o, Currency.wrap(address(t)), 250e6 * 1e30 / 1e18, 250);
        }
        CreateLiquidityPool create = new CreateLiquidityPool();
        vm.expectRevert("TOKEN is the dollar token");
        create.create(o, Currency.wrap(address(usdc)), 1e30, 500, 10);
    }

    function _creates(LiquidityOrderbook o, Currency token, uint256 price, uint256 dollars) internal {
        PoolKey memory key = new CreateLiquidityPool().create(o, token, price, 500, 10);
        (uint160 root,,,) = pm.getSlot0(key.toId());
        // What 1e18 of `token` is worth, in the dollar token.
        uint256 worth = key.currency0 == token
            ? uint256(root) * root / 2 ** 96 * 1e18 / 2 ** 96
            : uint256(1e18) * 2 ** 96 / root * 2 ** 96 / root;
        assertApproxEqRel(worth, dollars * 1e6, 1e12);
    }
}
