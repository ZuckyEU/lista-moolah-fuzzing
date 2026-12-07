// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";

import {Moolah} from "../../src/moolah/Moolah.sol";
import {IMoolah, MarketParams, Market, Id} from "../../src/moolah/interfaces/IMoolah.sol";
import {IOracle, TokenConfig} from "../../src/moolah/interfaces/IOracle.sol";
import {IIrm} from "../../src/moolah/interfaces/IIrm.sol";
import {SharesMathLib} from "../../src/moolah/libraries/SharesMathLib.sol";
import {MarketParamsLib} from "../../src/moolah/libraries/MarketParamsLib.sol";
import {IMoolahFlashLoanCallback} from "../../src/moolah/interfaces/IMoolahCallbacks.sol";

contract MockERC20 is ERC20 {
    constructor(string memory n, string memory s) ERC20(n,s) {}
    function mint(address to, uint256 amt) external { _mint(to, amt); }
}

contract MockOracle is IOracle {
    mapping(address => uint256) public prices;
    function setPrice(address asset, uint256 price) external { prices[asset] = price; }
    function peek(address asset) external view returns (uint256) { return prices[asset]; }
    function getTokenConfig(address) external pure returns (TokenConfig memory cfg) { return cfg; }
}

contract MockIrm is IIrm {
    function borrowRate(MarketParams memory, Market memory) external pure returns (uint256) { return 0; }
    function borrowRateView(MarketParams memory, Market memory) external pure returns (uint256) { return 0; }
}

/// @notice Minimal Medusa/Echidna harness for Moolah core invariants (bounded).
contract MoolahFuzzHarness is IMoolahFlashLoanCallback {
    using MarketParamsLib for MarketParams;
    using SharesMathLib for uint256;

    Moolah public moolah;
    MockERC20 public loan;
    MockERC20 public collateral;
    MockOracle public oracle;
    MockIrm public irm;
    MarketParams public marketParams;
    Id public marketId;

    address internal USER1 = address(0x10000);
    address internal USER2 = address(0x20000);
    address internal ADMIN = address(this);

    constructor() {
        loan = new MockERC20("Loan","LOAN");
        collateral = new MockERC20("Coll","COLL");
        oracle = new MockOracle();
        irm = new MockIrm();
        oracle.setPrice(address(loan), 1e8);
        oracle.setPrice(address(collateral), 2e8);

        Moolah impl = new Moolah();
        bytes memory init = abi.encodeCall(Moolah.initialize, (ADMIN, ADMIN, ADMIN, 0));
        ERC1967Proxy proxy = new ERC1967Proxy(address(impl), init);
        moolah = Moolah(address(proxy));

        // configure
        moolah.enableIrm(address(irm));
        moolah.enableLltv(0.8e18);
        marketParams = MarketParams({
            loanToken: address(loan),
            collateralToken: address(collateral),
            oracle: address(oracle),
            irm: address(irm),
            lltv: 0.8e18
        });
        marketId = marketParams.id();
        moolah.createMarket(marketParams);

        // fund actors
        loan.mint(USER1, 1e30);
        loan.mint(USER2, 1e30);
        collateral.mint(USER1, 1e30);
        collateral.mint(USER2, 1e30);
        loan.mint(address(this), 1e30);
        collateral.mint(address(this), 1e30);

        // approvals
        loan.approve(address(moolah), type(uint256).max);
        collateral.approve(address(moolah), type(uint256).max);
        // prank-like approvals can't be done here; users will be used via this contract calls as sender context differs in medusa.
        // So harness acts as the main user.
    }

    function _bound(uint256 x, uint256 max) internal pure returns (uint256) { return max == 0 ? 0 : x % (max + 1); }

    function supply(uint256 assets) external {
        assets = _bound(assets, 1e24);
        if (assets == 0) return;
        loan.mint(address(this), assets);
        loan.approve(address(moolah), assets);
        moolah.supply(marketParams, assets, 0, address(this), "");
    }

    function withdraw(uint256 assets) external {
        assets = _bound(assets, 1e24);
        if (assets == 0) return;
        moolah.withdraw(marketParams, assets, 0, address(this), address(this));
    }

    function supplyCollateral(uint256 assets) external {
        assets = _bound(assets, 1e24);
        if (assets == 0) return;
        collateral.mint(address(this), assets);
        collateral.approve(address(moolah), assets);
        moolah.supplyCollateral(marketParams, assets, address(this), "");
    }

    function withdrawCollateral(uint256 assets) external {
        assets = _bound(assets, 1e24);
        if (assets == 0) return;
        moolah.withdrawCollateral(marketParams, assets, address(this), address(this));
    }

    function borrow(uint256 assets) external {
        assets = _bound(assets, 1e24);
        if (assets == 0) return;
        moolah.borrow(marketParams, assets, 0, address(this), address(this));
    }

    function repay(uint256 assets) external {
        assets = _bound(assets, 1e24);
        if (assets == 0) return;
        loan.mint(address(this), assets);
        loan.approve(address(moolah), assets);
        moolah.repay(marketParams, assets, 0, address(this), "");
    }

    function accrueInterest() external {
        moolah.accrueInterest(marketParams);
    }

    function flashLoan(uint256 assets) external {
        assets = _bound(assets, 1e24);
        if (assets == 0) return;
        // ensure moolah has liquidity
        uint256 bal = loan.balanceOf(address(moolah));
        if (assets > bal) assets = bal;
        if (assets == 0) return;
        uint256 balBefore = loan.balanceOf(address(moolah));
        moolah.flashLoan(address(loan), assets, "");
        uint256 balAfter = loan.balanceOf(address(moolah));
        // property inline: exact balance returned
        assert(balAfter == balBefore);
    }

    function onMoolahFlashLoan(uint256 assets, bytes calldata) external {
        require(msg.sender == address(moolah), "not moolah");
        // repay exact amount
        loan.approve(address(moolah), assets);
    }

    // --- Properties ---

    function property_solvency() public view returns (bool) {
        (uint128 totalSupplyAssets,,uint128 totalBorrowAssets,,,) = moolah.market(marketId);
        uint256 bal = loan.balanceOf(address(moolah));
        // totalSupplyAssets - totalBorrowAssets should be <= balance (allowing rounding)
        if (totalSupplyAssets >= totalBorrowAssets) {
            return bal + 1 >= uint256(totalSupplyAssets) - uint256(totalBorrowAssets);
        }
        return false; // borrow assets should never exceed supply assets
    }

    function property_borrow_not_exceed_supply() public view returns (bool) {
        (uint128 totalSupplyAssets,,uint128 totalBorrowAssets,,,) = moolah.market(marketId);
        return totalBorrowAssets <= totalSupplyAssets;
    }
}
