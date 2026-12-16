// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";

import {Moolah} from "../../src/moolah/Moolah.sol";
import {IMoolah, MarketParams, Market, Position, Id} from "../../src/moolah/interfaces/IMoolah.sol";
import {IOracle, TokenConfig} from "../../src/moolah/interfaces/IOracle.sol";
import {IIrm} from "../../src/moolah/interfaces/IIrm.sol";
import {MarketParamsLib} from "../../src/moolah/libraries/MarketParamsLib.sol";
import {WAD} from "../../src/moolah/libraries/MathLib.sol";

import {PublicLiquidator} from "../../src/liquidator/PublicLiquidator.sol";
import {ISmartProvider} from "../../src/provider/interfaces/IProvider.sol";

/// @notice Minimal ERC20 used by the PublicLiquidator harness.
contract ListaPLToken {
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

/// @notice Fixed-price oracle: collateral and loan are both worth 1 USD, so the
///         liquidation pair can swap 1:1 without introducing price arithmetic.
contract ListaPLOracle is IOracle {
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

contract ListaPLIrm is IIrm {
    function borrowRate(MarketParams memory, Market memory) external pure returns (uint256) {
        return 0;
    }

    function borrowRateView(MarketParams memory, Market memory) external pure returns (uint256) {
        return 0;
    }
}

/// @notice Borrows and holds a single Moolah position.
contract ListaPLBorrower {
    IMoolah public immutable moolah;
    ListaPLToken public immutable loanToken;
    ListaPLToken public immutable collateralToken;

    constructor(IMoolah moolah_, ListaPLToken loan_, ListaPLToken collateral_) {
        moolah = moolah_;
        loanToken = loan_;
        collateralToken = collateral_;
        loan_.approve(address(moolah_), type(uint256).max);
        collateral_.approve(address(moolah_), type(uint256).max);
    }

    function supply(MarketParams calldata params, uint256 assets) external {
        moolah.supply(params, assets, 0, address(this), "");
    }

    function supplyCollateral(MarketParams calldata params, uint256 assets) external {
        moolah.supplyCollateral(params, assets, address(this), "");
    }

    function borrow(MarketParams calldata params, uint256 assets) external returns (uint256, uint256) {
        return moolah.borrow(params, assets, 0, address(this), address(this));
    }
}

/// @notice Whitelisted pair that swaps collateral to loan 1:1.
contract ListaPLPair {
    ListaPLToken public immutable loanToken;
    ListaPLToken public immutable collateralToken;

    constructor(ListaPLToken loan_, ListaPLToken collateral_) {
        loanToken = loan_;
        collateralToken = collateral_;
    }

    function swap(uint256 amountIn) external returns (uint256 amountOut) {
        collateralToken.transferFrom(msg.sender, address(this), amountIn);
        amountOut = amountIn;
        loanToken.transfer(msg.sender, amountOut);
    }
}

/// @notice Mock smart-collateral provider. The LP token is the collateral token
///         itself and redeeming LP returns loan tokens 1:1.
contract ListaPLSmartProvider is ISmartProvider {
    ListaPLToken public immutable loanToken;
    ListaPLToken public immutable collateralToken;

    constructor(ListaPLToken loan_, ListaPLToken collateral_) {
        loanToken = loan_;
        collateralToken = collateral_;
    }

    function TOKEN() external view returns (address) {
        return address(collateralToken);
    }

    function dexLP() external pure returns (address) {
        return address(0);
    }

    function token(uint256) external view returns (address) {
        return address(loanToken);
    }

    function redeemLpCollateral(uint256 lpAmount, uint256, uint256) external returns (uint256, uint256) {
        loanToken.mint(msg.sender, lpAmount);
        return (lpAmount, 0);
    }

    function liquidate(Id, address) external {}
}

/// @notice Medusa/Echidna harness for PublicLiquidator.
/// @dev The harness is the liquidator (msg.sender for every liquidator entry point).
///      Prices are fixed at 1:1 and the mock pair/smart provider swap/redeem 1:1.
contract ListaPublicLiquidatorHarness {
    using MarketParamsLib for MarketParams;

    uint256 internal constant PRICE = 1e8;

    IMoolah public moolah;
    ListaPLToken public loanToken;
    ListaPLToken public collateralToken;
    ListaPLOracle public oracle;
    ListaPLIrm public irm;
    Id public marketId;

    PublicLiquidator public liquidator;
    ListaPLPair public pair;
    ListaPLSmartProvider public smartProvider;
    ListaPLBorrower public borrower;

    MarketParams internal params;

    bool internal accountingOk = true;
    uint256 internal lastSeized;
    uint256 internal lastPaid;
    uint256 internal lastProfit;

    constructor() {
        loanToken = new ListaPLToken("Lista Loan", "lLOAN");
        collateralToken = new ListaPLToken("Lista Collateral", "lCOLL");
        oracle = new ListaPLOracle();
        irm = new ListaPLIrm();

        oracle.setPrice(address(loanToken), PRICE);
        oracle.setPrice(address(collateralToken), PRICE);

        Moolah implementation = new Moolah();
        ERC1967Proxy moolahProxy = new ERC1967Proxy(
            address(implementation),
            abi.encodeCall(Moolah.initialize, (address(this), address(this), address(this), 0))
        );
        moolah = IMoolah(address(moolahProxy));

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

        PublicLiquidator implementationPL = new PublicLiquidator(address(moolah));
        ERC1967Proxy liquidatorProxy = new ERC1967Proxy(
            address(implementationPL),
            abi.encodeCall(
                PublicLiquidator.initialize,
                (address(this), address(this), address(this))
            )
        );
        liquidator = PublicLiquidator(payable(address(liquidatorProxy)));

        pair = new ListaPLPair(loanToken, collateralToken);
        smartProvider = new ListaPLSmartProvider(loanToken, collateralToken);
        liquidator.setPairWhitelist(address(pair), true);

        address[] memory providers = new address[](1);
        providers[0] = address(smartProvider);
        liquidator.batchSetSmartProviders(providers, true);

        borrower = new ListaPLBorrower(moolah, loanToken, collateralToken);
        loanToken.mint(address(borrower), 1e30);
        collateralToken.mint(address(borrower), 1e30);

        // Initial position: 1000 collateral, 700 debt at 0.8 LLTV. The pair is
        // pre-funded with loan tokens so it can always pay for seized collateral.
        loanToken.mint(address(pair), 1e30);
        borrower.supply(params, 1e23);
        borrower.supplyCollateral(params, 1000e18);
        borrower.borrow(params, 700e18);

        // The harness pays for liquidations and receives seized collateral.
        loanToken.mint(address(this), 1e30);
        loanToken.approve(address(liquidator), type(uint256).max);

        _checkInvariants();
    }

    /* ------------------------------------------------------------------ */
    /*                               ACTIONS                              */
    /* ------------------------------------------------------------------ */

    function action_setPrice(uint256 priceSeed) external {
        // Keep the collateral at or below the 1:1 loan value so the fixed-rate pair
        // always has enough output to repay a seizure: profit is never negative.
        uint256 newPrice = 5e7 + (priceSeed % (PRICE - 5e7 + 1));
        oracle.setPrice(address(collateralToken), newPrice);
        _checkInvariants();
    }

    function action_supplyLiquidity(uint256 amountSeed) external {
        borrower.supply(params, 1e18 + (amountSeed % 1e23));
        _checkInvariants();
    }

    function action_setupPosition(uint256 collateralSeed, uint256 borrowSeed) external {
        borrower.supplyCollateral(params, 1e18 + (collateralSeed % 1e23));
        try borrower.borrow(params, 1e18 + (borrowSeed % 1e23)) {} catch {}
        _checkInvariants();
    }

    function action_liquidate(uint256 seizedSeed) external {
        uint256 collateral = _borrowerCollateral();
        if (collateral == 0) return;
        uint256 seized = 1 + (seizedSeed % collateral);

        moolah.accrueInterest(params);
        uint256 expected = liquidator.loanTokenAmountNeed(Id.unwrap(marketId), seized, 0);

        uint256 callerLoanBefore = loanToken.balanceOf(address(this));
        uint256 callerCollBefore = collateralToken.balanceOf(address(this));
        uint256 plLoanBefore = loanToken.balanceOf(address(liquidator));
        uint256 plCollBefore = collateralToken.balanceOf(address(liquidator));

        try liquidator.liquidate(Id.unwrap(marketId), address(borrower), seized, 0) {
            assert(collateralToken.balanceOf(address(this)) - callerCollBefore == seized);
            assert(callerLoanBefore - loanToken.balanceOf(address(this)) == expected);
            // The loan tokens that leave the liquidator are exactly the repayment
            // to Moolah, and the seized collateral is forwarded to the caller.
            assert(loanToken.balanceOf(address(liquidator)) == plLoanBefore);
            assert(collateralToken.balanceOf(address(liquidator)) == plCollBefore);
            _assertApprovals();
            _record(seized, expected, seized > expected ? seized - expected : 0);
        } catch {}
        _checkInvariants();
    }

    function action_liquidateOpt(uint256 seizedSeed, bool doTransferColl) external {
        uint256 collateral = _borrowerCollateral();
        if (collateral == 0) return;
        uint256 seized = 1 + (seizedSeed % collateral);

        moolah.accrueInterest(params);
        uint256 expected = liquidator.loanTokenAmountNeed(Id.unwrap(marketId), seized, 0);

        uint256 callerLoanBefore = loanToken.balanceOf(address(this));
        uint256 callerCollBefore = collateralToken.balanceOf(address(this));
        uint256 plLoanBefore = loanToken.balanceOf(address(liquidator));
        uint256 plCollBefore = collateralToken.balanceOf(address(liquidator));
        uint256 trackedBefore =
            liquidator.lpCollaterals(address(this), address(collateralToken));

        try
            liquidator.liquidateWithCollTransferOpt(
                Id.unwrap(marketId),
                address(borrower),
                seized,
                0,
                doTransferColl
            )
        {
            assert(callerLoanBefore - loanToken.balanceOf(address(this)) == expected);
            if (doTransferColl) {
                assert(collateralToken.balanceOf(address(this)) - callerCollBefore == seized);
                assert(collateralToken.balanceOf(address(liquidator)) == plCollBefore);
            } else {
                assert(collateralToken.balanceOf(address(liquidator)) == plCollBefore + seized);
                assert(
                    liquidator.lpCollaterals(address(this), address(collateralToken)) ==
                        trackedBefore + seized
                );
            }
            // Net loan movement through the liquidator is zero: the caller pays and
            // Moolah receives the same amount.
            assert(loanToken.balanceOf(address(liquidator)) == plLoanBefore);
            _assertApprovals();
            _record(seized, expected, seized > expected ? seized - expected : 0);
        } catch {}
        _checkInvariants();
    }

    function action_flashLiquidate(uint256 seizedSeed) external {
        uint256 collateral = _borrowerCollateral();
        if (collateral == 0) return;
        uint256 seized = 1 + (seizedSeed % collateral);

        moolah.accrueInterest(params);
        uint256 expected = liquidator.loanTokenAmountNeed(Id.unwrap(marketId), seized, 0);

        uint256 callerLoanBefore = loanToken.balanceOf(address(this));
        uint256 plLoanBefore = loanToken.balanceOf(address(liquidator));
        uint256 plCollBefore = collateralToken.balanceOf(address(liquidator));

        try
            liquidator.flashLiquidate(
                Id.unwrap(marketId),
                address(borrower),
                seized,
                address(pair),
                abi.encodeCall(ListaPLPair.swap, (seized))
            )
        {
            uint256 profit = loanToken.balanceOf(address(this)) - callerLoanBefore;
            uint256 profitExpected = seized > expected ? seized - expected : 0;
            // The 1:1 swap must return the seized amount, so the realized profit is
            // exactly the collateral surplus over the amount repaid to Moolah.
            assert(profit + 1 >= profitExpected);
            assert(profit <= profitExpected + 1);
            // The swap is settled inside the same transaction, so the liquidator
            // must not retain loan or collateral from a flash liquidation.
            assert(loanToken.balanceOf(address(liquidator)) == plLoanBefore);
            assert(collateralToken.balanceOf(address(liquidator)) == plCollBefore);
            _assertApprovals();
            _record(seized, expected, profitExpected);
        } catch {}
        _checkInvariants();
    }

    function action_redeemSmartCollateral(uint256 lpSeed) external {
        uint256 tracked = liquidator.lpCollaterals(address(this), address(collateralToken));
        if (tracked == 0) return;
        uint256 lpAmount = 1 + (lpSeed % tracked);

        uint256 callerLoanBefore = loanToken.balanceOf(address(this));
        uint256 plLoanBefore = loanToken.balanceOf(address(liquidator));
        uint256 plCollBefore = collateralToken.balanceOf(address(liquidator));

        try liquidator.redeemSmartCollateral(address(smartProvider), lpAmount, 0, 0) {
            assert(loanToken.balanceOf(address(this)) - callerLoanBefore == lpAmount);
            assert(loanToken.balanceOf(address(liquidator)) == plLoanBefore);
            assert(
                liquidator.lpCollaterals(address(this), address(collateralToken)) ==
                    tracked - lpAmount
            );
            assert(collateralToken.balanceOf(address(liquidator)) == plCollBefore);
            _assertApprovals();
        } catch {}
        _checkInvariants();
    }

    /* ------------------------------------------------------------------ */
    /*                              PROPERTIES                            */
    /* ------------------------------------------------------------------ */

    function property_lpCollateralBacked() external view returns (bool) {
        return
            liquidator.lpCollaterals(address(this), address(collateralToken)) <=
            collateralToken.balanceOf(address(liquidator));
    }

    function property_approvalsZero() external view returns (bool) {
        return _approvalsZero();
    }

    function property_liquidatorProfitIdentity() external view returns (bool) {
        return _profitIdentityOk();
    }

    function assert_invariants() external view {
        assert(_invariantsHold());
    }

    /* ------------------------------------------------------------------ */
    /*                               HELPERS                              */
    /* ------------------------------------------------------------------ */

    function _borrowerCollateral() internal view returns (uint256) {
        Position memory p = moolah.position(marketId, address(borrower));
        return p.collateral;
    }

    function _checkInvariants() internal view {
        assert(_invariantsHold());
    }

    function _invariantsHold() internal view returns (bool) {
        return
            liquidator.lpCollaterals(address(this), address(collateralToken)) <=
            collateralToken.balanceOf(address(liquidator)) &&
            _approvalsZero() &&
            _profitIdentityOk();
    }

    /// @dev The recorded seizure equals the loan tokens paid plus the collateral
    ///      surplus, up to two wei of share rounding in either direction.
    function _profitIdentityOk() internal view returns (bool) {
        if (!accountingOk) return false;
        uint256 paidPlusProfit = lastProfit + lastPaid;
        return paidPlusProfit + 2 >= lastSeized && lastSeized + 2 >= paidPlusProfit;
    }

    function _approvalsZero() internal view returns (bool) {
        return
            loanToken.allowance(address(liquidator), address(moolah)) == 0 &&
            loanToken.allowance(address(liquidator), address(pair)) == 0 &&
            collateralToken.allowance(address(liquidator), address(moolah)) == 0 &&
            collateralToken.allowance(address(liquidator), address(pair)) == 0;
    }

    function _assertApprovals() internal view {
        assert(_approvalsZero());
    }

    function _record(uint256 seized, uint256 paid, uint256 profit) internal {
        lastSeized = seized;
        lastPaid = paid;
        lastProfit = profit;
        accountingOk = true;
    }
}
