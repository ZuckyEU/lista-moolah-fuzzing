// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";

import {Moolah} from "../../src/moolah/Moolah.sol";
import {IMoolah, MarketParams, Market, Position, Id} from "../../src/moolah/interfaces/IMoolah.sol";
import {IOracle, TokenConfig} from "../../src/moolah/interfaces/IOracle.sol";
import {IIrm} from "../../src/moolah/interfaces/IIrm.sol";
import {IMoolahFlashLoanCallback} from "../../src/moolah/interfaces/IMoolahCallbacks.sol";
import {SharesMathLib} from "../../src/moolah/libraries/SharesMathLib.sol";
import {MarketParamsLib} from "../../src/moolah/libraries/MarketParamsLib.sol";
import {MathLib, WAD} from "../../src/moolah/libraries/MathLib.sol";
import {
    ORACLE_PRICE_SCALE,
    MAX_LIQUIDATION_INCENTIVE_FACTOR
} from "../../src/moolah/libraries/ConstantsLib.sol";

/// @notice Minimal ERC20 used by the Moolah core harness. Mint is unrestricted so the
///         harness can fund actors without depending on a real token.
contract ListaCoreToken {
    string public name;
    string public symbol;
    uint8 public constant decimals = 18;
    uint256 public totalSupply;
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner, address indexed spender, uint256 value);

    constructor(string memory n, string memory s) {
        name = n;
        symbol = s;
    }

    function mint(address to, uint256 amount) external {
        require(to != address(0), "zero address");
        totalSupply += amount;
        balanceOf[to] += amount;
        emit Transfer(address(0), to, amount);
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        emit Approval(msg.sender, spender, amount);
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        _transfer(msg.sender, to, amount);
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        uint256 allowed = allowance[from][msg.sender];
        require(allowed >= amount, "insufficient allowance");
        if (allowed != type(uint256).max) allowance[from][msg.sender] = allowed - amount;
        _transfer(from, to, amount);
        return true;
    }

    function _transfer(address from, address to, uint256 amount) internal {
        require(to != address(0), "zero address");
        require(balanceOf[from] >= amount, "insufficient balance");
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        emit Transfer(from, to, amount);
    }
}

/// @notice Mock oracle. `peek` returns USD prices with 8 decimals, matching the
///         Lista oracle adaptor convention. The harness only moves the collateral price.
contract ListaCoreOracle is IOracle {
    mapping(address => uint256) public price;

    function setPrice(address asset, uint256 newPrice) external {
        price[asset] = newPrice;
    }

    function peek(address asset) external view returns (uint256) {
        return price[asset];
    }

    function getTokenConfig(address) external pure returns (TokenConfig memory cfg) {
        return cfg;
    }
}

/// @notice Deterministic non-zero interest rate model. Utilisation is charged at
///         roughly 100% APR at full utilisation, which is a realistic non-zero rate.
contract ListaCoreIrm is IIrm {
    function borrowRate(MarketParams memory, Market memory market) external pure returns (uint256) {
        return _rate(market);
    }

    function borrowRateView(MarketParams memory, Market memory market) external pure returns (uint256) {
        return _rate(market);
    }

    function _rate(Market memory market) internal pure returns (uint256) {
        uint256 supplyAssets = uint256(market.totalSupplyAssets);
        if (supplyAssets == 0) return 0;
        uint256 utilisation = (uint256(market.totalBorrowAssets) * WAD) / supplyAssets;
        if (utilisation == 0) return 0;
        uint256 rate = utilisation / 365 days;
        return rate == 0 ? 1 : rate;
    }
}

/// @notice Per-actor forwarder so that Moolah sees a stable, distinct msg.sender for
///         every position. The harness itself is only admin/manager and never a user.
contract ListaCoreActor is IMoolahFlashLoanCallback {
    IMoolah public immutable moolah;
    ListaCoreToken public immutable loanToken;
    ListaCoreToken public immutable collateralToken;

    constructor(IMoolah moolah_, ListaCoreToken loan_, ListaCoreToken collateral_) {
        moolah = moolah_;
        loanToken = loan_;
        collateralToken = collateral_;
        loan_.approve(address(moolah_), type(uint256).max);
        collateral_.approve(address(moolah_), type(uint256).max);
    }

    function supply(MarketParams calldata params, uint256 assets) external returns (uint256, uint256) {
        return moolah.supply(params, assets, 0, address(this), "");
    }

    function withdraw(MarketParams calldata params, uint256 shares) external returns (uint256, uint256) {
        return moolah.withdraw(params, 0, shares, address(this), address(this));
    }

    function supplyCollateral(MarketParams calldata params, uint256 assets) external {
        moolah.supplyCollateral(params, assets, address(this), "");
    }

    function withdrawCollateral(MarketParams calldata params, uint256 assets) external {
        moolah.withdrawCollateral(params, assets, address(this), address(this));
    }

    function borrow(MarketParams calldata params, uint256 assets) external returns (uint256, uint256) {
        return moolah.borrow(params, assets, 0, address(this), address(this));
    }

    function repayAssets(MarketParams calldata params, uint256 assets) external returns (uint256, uint256) {
        return moolah.repay(params, assets, 0, address(this), "");
    }

    function repayShares(MarketParams calldata params, uint256 shares) external returns (uint256, uint256) {
        return moolah.repay(params, 0, shares, address(this), "");
    }

    function liquidate(
        MarketParams calldata params,
        address borrower,
        uint256 seizedAssets,
        uint256 repaidShares
    ) external returns (uint256, uint256) {
        return moolah.liquidate(params, borrower, seizedAssets, repaidShares, "");
    }

    function flashLoan(MarketParams calldata params, uint256 assets) external {
        moolah.flashLoan(params.loanToken, assets, "");
    }

    function onMoolahFlashLoan(uint256 assets, bytes calldata) external {
        require(msg.sender == address(moolah), "only moolah");
        loanToken.approve(address(moolah), assets);
    }
}

/// @notice Medusa/Echidna harness for the Moolah core market.
/// @dev Actions are bounded and only move the collateral oracle between 0.5x and 2x
///      of its initial price. Every action ends with the core invariant assertions.
contract ListaMoolahCoreHarness {
    using MarketParamsLib for MarketParams;
    using SharesMathLib for uint256;

    uint256 internal constant MIN_LOAN_VALUE = 1e8;
    uint256 internal constant START_COLL_PRICE = 1e8;
    uint256 internal constant MIN_AMOUNT = 1e18;
    uint256 internal constant MAX_AMOUNT = 1e23;
    uint256 internal constant ACTOR_FUND = 1e30;
    uint256 internal constant ACTOR_SUPPLY = 2e23;
    uint256 internal constant ACTOR_COLLATERAL = 2e23;
    uint256 internal constant ACTOR_BORROW = 1e23;

    IMoolah public moolah;
    ListaCoreToken public loanToken;
    ListaCoreToken public collateralToken;
    ListaCoreOracle public oracle;
    ListaCoreIrm public irm;
    Id public marketId;

    MarketParams internal params;
    ListaCoreActor internal alice;
    ListaCoreActor internal bob;
    ListaCoreActor internal carol;
    ListaCoreActor internal liquidator;

    /// @dev Set by `_recordLiquidation`; remains true for the whole run unless an
    ///      assertion in the liquidation accounting fires.
    bool internal liquidationRecorded = true;

    /// @dev Updated by `action_repay`; a successful partial repay must leave the
    ///      borrower either debt free or at/above `minLoan`. Liquidation is allowed
    ///      to leave healthy dust debt, so this flag is only touched by repay.
    bool internal repayDustOk = true;

    constructor() {
        loanToken = new ListaCoreToken("Lista Loan", "lLOAN");
        collateralToken = new ListaCoreToken("Lista Collateral", "lCOLL");
        oracle = new ListaCoreOracle();
        irm = new ListaCoreIrm();

        oracle.setPrice(address(loanToken), 1e8);
        oracle.setPrice(address(collateralToken), START_COLL_PRICE);

        Moolah implementation = new Moolah();
        ERC1967Proxy proxy = new ERC1967Proxy(
            address(implementation),
            abi.encodeCall(
                Moolah.initialize,
                (address(this), address(this), address(this), MIN_LOAN_VALUE)
            )
        );
        moolah = IMoolah(address(proxy));

        moolah.enableIrm(address(irm));
        moolah.enableLltv(0.8e18);

        params = MarketParams({
            loanToken: address(loanToken),
            collateralToken: address(collateralToken),
            oracle: address(oracle),
            irm: address(irm),
            lltv: 0.8e18
        });
        marketId = params.id();
        moolah.createMarket(params);

        alice = new ListaCoreActor(moolah, loanToken, collateralToken);
        bob = new ListaCoreActor(moolah, loanToken, collateralToken);
        carol = new ListaCoreActor(moolah, loanToken, collateralToken);
        liquidator = new ListaCoreActor(moolah, loanToken, collateralToken);

        _seedActor(alice);
        _seedActor(bob);
        _seedActor(carol);
        loanToken.mint(address(liquidator), ACTOR_FUND);

        // Only the dedicated liquidator may liquidate. Everything else (supply,
        // borrow, collateral) stays open because the market whitelist is empty.
        Id[] memory ids = new Id[](1);
        ids[0] = marketId;
        address[][] memory accounts = new address[][](1);
        accounts[0] = new address[](1);
        accounts[0][0] = address(liquidator);
        moolah.batchToggleLiquidationWhitelist(ids, accounts, true);

        assert(_invariantsHold());
    }

    /* ------------------------------------------------------------------ */
    /*                               ACTIONS                              */
    /* ------------------------------------------------------------------ */

    function action_supply(uint256 actorSeed, uint256 amountSeed) external {
        ListaCoreActor actor = _actor(actorSeed);
        actor.supply(params, _amount(amountSeed));
        _checkInvariants();
    }

    function action_withdraw(uint256 actorSeed, uint256 sharesSeed) external {
        ListaCoreActor actor = _actor(actorSeed);
        Position memory p = moolah.position(marketId, address(actor));
        if (p.supplyShares == 0) return;
        uint256 shares = 1 + (sharesSeed % p.supplyShares);
        actor.withdraw(params, shares);
        _checkInvariants();
    }

    function action_supplyCollateral(uint256 actorSeed, uint256 amountSeed) external {
        ListaCoreActor actor = _actor(actorSeed);
        actor.supplyCollateral(params, _amount(amountSeed));
        _checkInvariants();
    }

    function action_withdrawCollateral(uint256 actorSeed, uint256 amountSeed) external {
        ListaCoreActor actor = _actor(actorSeed);
        Position memory p = moolah.position(marketId, address(actor));
        if (p.collateral == 0) return;
        uint256 assets = 1 + (amountSeed % p.collateral);
        actor.withdrawCollateral(params, assets);
        _checkInvariants();
    }

    function action_borrow(uint256 actorSeed, uint256 amountSeed) external {
        ListaCoreActor actor = _actor(actorSeed);
        actor.borrow(params, _amount(amountSeed));
        _checkInvariants();
    }

    function action_repay(uint256 actorSeed, uint256 shareSeed) external {
        ListaCoreActor actor = _actor(actorSeed);
        Position memory p = moolah.position(marketId, address(actor));
        if (p.borrowShares == 0) return;
        uint256 shares = 1 + (shareSeed % p.borrowShares);
        uint256 minimum = moolah.minLoan(params);
        Market memory market = moolah.market(marketId);

        // Moolah rejects a partial repay that leaves debt below `minLoan`, so either
        // leave enough debt or repay the whole position.
        if (shares < p.borrowShares) {
            uint256 remainingAssets = uint256(p.borrowShares - shares).toAssetsDown(
                market.totalBorrowAssets,
                market.totalBorrowShares
            );
            if (remainingAssets < minimum) shares = p.borrowShares;
        }

        actor.repayShares(params, shares);

        // A partial repay that survives must leave the borrower at or above minLoan.
        if (shares < p.borrowShares) {
            repayDustOk = _debtOk(address(actor), moolah.market(marketId), minimum);
            assert(repayDustOk);
        }
        _checkInvariants();
    }

    function action_accrueInterest() external {
        moolah.accrueInterest(params);
        _checkInvariants();
    }

    function action_setPrice(uint256 priceSeed) external {
        uint256 newPrice = 5e7 + (priceSeed % (2e8 - 5e7 + 1));
        oracle.setPrice(address(collateralToken), newPrice);
        _checkInvariants();
    }

    function action_flashLoan(uint256 actorSeed, uint256 amountSeed) external {
        ListaCoreActor actor = _actor(actorSeed);
        uint256 available = loanToken.balanceOf(address(moolah));
        if (available == 0) return;
        uint256 assets = 1 + (amountSeed % available);
        uint256 balanceBefore = loanToken.balanceOf(address(actor));
        actor.flashLoan(params, assets);
        assert(loanToken.balanceOf(address(actor)) == balanceBefore);
        _checkInvariants();
    }

    /// @dev Supply and withdraw the resulting shares atomically. The user must not
    ///      end up with more loan tokens than before the round trip.
    function action_supplyThenWithdraw(uint256 actorSeed, uint256 amountSeed) external {
        ListaCoreActor actor = _actor(actorSeed);
        uint256 balanceBefore = loanToken.balanceOf(address(actor));
        (, uint256 shares) = actor.supply(params, _amount(amountSeed));
        actor.withdraw(params, shares);
        assert(loanToken.balanceOf(address(actor)) <= balanceBefore);
        _checkInvariants();
    }

    /// @dev Borrow and repay the resulting shares atomically. The borrower must not
    ///      end up with more loan tokens than before the round trip.
    function action_borrowThenRepay(uint256 actorSeed, uint256 amountSeed) external {
        ListaCoreActor actor = _actor(actorSeed);
        uint256 balanceBefore = loanToken.balanceOf(address(actor));
        (, uint256 shares) = actor.borrow(params, _amount(amountSeed));
        if (shares == 0) return;
        actor.repayShares(params, shares);
        assert(loanToken.balanceOf(address(actor)) <= balanceBefore);
        _checkInvariants();
    }

    function action_liquidate(uint256 borrowerSeed, uint256 modeSeed, uint256 amountSeed) external {
        ListaCoreActor borrower = _actor(borrowerSeed);
        Position memory before = moolah.position(marketId, address(borrower));
        if (before.borrowShares == 0 || before.collateral == 0) return;

        // Accrue first so the market snapshot and the liquidation use identical state.
        moolah.accrueInterest(params);
        Market memory marketBefore = moolah.market(marketId);
        uint256 price = moolah.getPrice(params);

        uint256 seized;
        uint256 repaidShares;
        if (modeSeed % 2 == 0) {
            seized = 1 + (amountSeed % before.collateral);
        } else {
            repaidShares = 1 + (amountSeed % before.borrowShares);
        }

        (uint256 seizedOut, uint256 repaidOut) =
            liquidator.liquidate(params, address(borrower), seized, repaidShares);
        _recordLiquidation(seizedOut, repaidOut, price);

        Position memory positionAfter = moolah.position(marketId, address(borrower));
        if (positionAfter.collateral == 0) {
            _checkBadDebt(marketBefore, repaidOut);
        }
        _checkInvariants();
    }

    /* ------------------------------------------------------------------ */
    /*                              PROPERTIES                            */
    /* ------------------------------------------------------------------ */

    function property_supplySharesSum() external view returns (bool) {
        return _supplySharesSumOk();
    }

    function property_borrowSharesSum() external view returns (bool) {
        return _borrowSharesSumOk();
    }

    function property_cashBacked() external view returns (bool) {
        return _cashBackedOk();
    }

    function property_repayLeavesNoDust() external view returns (bool) {
        return repayDustOk;
    }

    function property_liquidationSeizureBound() external view returns (bool) {
        return liquidationRecorded;
    }

    function assert_invariants() external view {
        assert(_invariantsHold());
    }

    /* ------------------------------------------------------------------ */
    /*                               HELPERS                              */
    /* ------------------------------------------------------------------ */

    function _seedActor(ListaCoreActor actor) internal {
        loanToken.mint(address(actor), ACTOR_FUND);
        collateralToken.mint(address(actor), ACTOR_FUND);
        actor.supply(params, ACTOR_SUPPLY);
        actor.supplyCollateral(params, ACTOR_COLLATERAL);
        // Seed a position that is healthy at the start price but becomes liquidatable
        // once the collateral price drops towards 0.5x.
        actor.borrow(params, ACTOR_BORROW);
    }

    function _actor(uint256 seed) internal view returns (ListaCoreActor) {
        uint256 index = seed % 3;
        if (index == 0) return alice;
        if (index == 1) return bob;
        return carol;
    }

    function _amount(uint256 seed) internal pure returns (uint256) {
        return MIN_AMOUNT + (seed % (MAX_AMOUNT - MIN_AMOUNT + 1));
    }

    function _checkInvariants() internal view {
        assert(_invariantsHold());
    }

    function _invariantsHold() internal view returns (bool) {
        return
            _supplySharesSumOk() &&
            _borrowSharesSumOk() &&
            _cashBackedOk() &&
            liquidationRecorded;
    }

    function _supplySharesSumOk() internal view returns (bool) {
        Market memory market = moolah.market(marketId);
        uint256 sum;
        Position memory p = moolah.position(marketId, address(alice));
        sum += p.supplyShares;
        p = moolah.position(marketId, address(bob));
        sum += p.supplyShares;
        p = moolah.position(marketId, address(carol));
        sum += p.supplyShares;
        p = moolah.position(marketId, address(liquidator));
        sum += p.supplyShares;
        return sum == uint256(market.totalSupplyShares);
    }

    function _borrowSharesSumOk() internal view returns (bool) {
        Market memory market = moolah.market(marketId);
        uint256 sum;
        Position memory p = moolah.position(marketId, address(alice));
        sum += p.borrowShares;
        p = moolah.position(marketId, address(bob));
        sum += p.borrowShares;
        p = moolah.position(marketId, address(carol));
        sum += p.borrowShares;
        p = moolah.position(marketId, address(liquidator));
        sum += p.borrowShares;
        return sum == uint256(market.totalBorrowShares);
    }

    function _cashBackedOk() internal view returns (bool) {
        Market memory market = moolah.market(marketId);
        if (market.totalBorrowAssets > market.totalSupplyAssets) return false;
        uint256 expected = uint256(market.totalSupplyAssets) - uint256(market.totalBorrowAssets);
        // Every balance-changing path in Moolah moves exactly the amount it books,
        // so the loan-token balance must equal the unborrowed supply exactly.
        return loanToken.balanceOf(address(moolah)) == expected;
    }

    function _minLoanOk() internal view returns (bool) {
        uint256 minimum = moolah.minLoan(params);
        if (minimum == 0) return true;
        Market memory market = moolah.market(marketId);
        if (market.totalBorrowShares == 0) return true;
        return
            _debtOk(address(alice), market, minimum) &&
            _debtOk(address(bob), market, minimum) &&
            _debtOk(address(carol), market, minimum) &&
            _debtOk(address(liquidator), market, minimum);
    }

    function _debtOk(address account, Market memory market, uint256 minimum) internal view returns (bool) {
        Position memory p = moolah.position(marketId, account);
        if (p.borrowShares == 0) return true;
        uint256 debt = uint256(p.borrowShares).toAssetsDown(
            market.totalBorrowAssets,
            market.totalBorrowShares
        );
        return debt >= minimum;
    }

    /// @dev The seized amount may never be worth more than the repaid amount scaled
    ///      by the maximum liquidation incentive (plus two wei of share rounding).
    function _recordLiquidation(uint256 seized, uint256 repaid, uint256 price) internal {
        if (seized == 0) return;
        uint256 seizedQuoted = (seized * price + ORACLE_PRICE_SCALE - 1) / ORACLE_PRICE_SCALE;
        // Seized collateral value (loan-token units) may not exceed the repaid amount
        // scaled by the maximum liquidation incentive, modulo a two-wei rounding slack.
        assert(
            seizedQuoted * WAD <= repaid * MAX_LIQUIDATION_INCENTIVE_FACTOR + 2 * WAD
        );
        liquidationRecorded = true;
    }

    /// @dev When the borrower's collateral is fully seized, any remaining debt is
    ///      burnt as bad debt. The supply side must drop by exactly that bad debt,
    ///      so `borrowDrop == repaid + supplyDrop` up to two wei of rounding.
    function _checkBadDebt(Market memory marketBefore, uint256 repaid) internal view {
        Market memory marketAfter = moolah.market(marketId);
        uint256 supplyDrop = uint256(marketBefore.totalSupplyAssets) >
            uint256(marketAfter.totalSupplyAssets)
            ? uint256(marketBefore.totalSupplyAssets) - uint256(marketAfter.totalSupplyAssets)
            : 0;
        uint256 borrowDrop = uint256(marketBefore.totalBorrowAssets) >
            uint256(marketAfter.totalBorrowAssets)
            ? uint256(marketBefore.totalBorrowAssets) - uint256(marketAfter.totalBorrowAssets)
            : 0;
        assert(borrowDrop + 2 >= repaid + supplyDrop);
        assert(borrowDrop <= repaid + supplyDrop + 2);
    }
}
