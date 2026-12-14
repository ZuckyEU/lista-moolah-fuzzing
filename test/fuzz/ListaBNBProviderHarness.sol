// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";

import {Moolah} from "../../src/moolah/Moolah.sol";
import {IMoolah, MarketParams, Market, Position, Id} from "../../src/moolah/interfaces/IMoolah.sol";
import {IOracle, TokenConfig} from "../../src/moolah/interfaces/IOracle.sol";
import {IIrm} from "../../src/moolah/interfaces/IIrm.sol";
import {MarketParamsLib} from "../../src/moolah/libraries/MarketParamsLib.sol";
import {SharesMathLib} from "../../src/moolah/libraries/SharesMathLib.sol";

import {BNBProvider} from "../../src/provider/BNBProvider.sol";

/// @notice Wrapped BNB mock with the minimal IWBNB surface used by BNBProvider.
contract ListaBNBWBNB {
    string public name = "Wrapped BNB";
    string public symbol = "WBNB";
    uint8 public constant decimals = 18;
    uint256 public totalSupply;
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner, address indexed spender, uint256 value);
    event Deposit(address indexed dst, uint256 wad);
    event Withdrawal(address indexed src, uint256 wad);

    receive() external payable {
        deposit();
    }

    function deposit() public payable {
        totalSupply += msg.value;
        balanceOf[msg.sender] += msg.value;
        emit Deposit(msg.sender, msg.value);
        emit Transfer(address(0), msg.sender, msg.value);
    }

    function withdraw(uint256 amount) external {
        require(balanceOf[msg.sender] >= amount, "insufficient balance");
        balanceOf[msg.sender] -= amount;
        totalSupply -= amount;
        emit Transfer(msg.sender, address(0), amount);
        emit Withdrawal(msg.sender, amount);
        (bool success, ) = payable(msg.sender).call{value: amount}("");
        require(success, "eth transfer failed");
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

/// @notice Minimal MoolahVault mock. Deposit/mint/withdraw/redeem are 1:1 and
///         `withdrawFor`/`redeemFor` enforce the ERC4626 allowance that the real
///         vault enforces for third-party withdrawals.
contract ListaBNBVault {
    address public immutable MOOLAH;
    ListaBNBWBNB public immutable wbnb;

    uint256 public totalSupply;
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner, address indexed spender, uint256 value);

    constructor(address moolah_, ListaBNBWBNB wbnb_) {
        MOOLAH = moolah_;
        wbnb = wbnb_;
    }

    function asset() external view returns (address) {
        return address(wbnb);
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        emit Approval(msg.sender, spender, amount);
        return true;
    }

    function deposit(uint256 assets, address receiver) external returns (uint256 shares) {
        wbnb.transferFrom(msg.sender, address(this), assets);
        shares = assets;
        balanceOf[receiver] += shares;
        totalSupply += shares;
        emit Transfer(address(0), receiver, shares);
    }

    function mint(uint256 shares, address receiver) external returns (uint256 assets) {
        assets = shares;
        wbnb.transferFrom(msg.sender, address(this), assets);
        balanceOf[receiver] += shares;
        totalSupply += shares;
        emit Transfer(address(0), receiver, shares);
    }

    function previewMint(uint256 shares) external pure returns (uint256) {
        return shares;
    }

    function withdrawFor(uint256 assets, address owner, address sender) external returns (uint256 shares) {
        shares = assets;
        _spendAllowance(owner, sender, shares);
        _burn(owner, shares);
        wbnb.transfer(msg.sender, assets);
    }

    function redeemFor(uint256 shares, address owner, address sender) external returns (uint256 assets) {
        assets = shares;
        _spendAllowance(owner, sender, shares);
        _burn(owner, shares);
        wbnb.transfer(msg.sender, assets);
    }

    function _spendAllowance(address owner, address sender, uint256 shares) internal {
        if (owner == sender) return;
        uint256 allowed = allowance[owner][sender];
        require(allowed >= shares, "insufficient allowance");
        if (allowed != type(uint256).max) allowance[owner][sender] = allowed - shares;
    }

    function _burn(address owner, uint256 shares) internal {
        require(balanceOf[owner] >= shares, "insufficient shares");
        balanceOf[owner] -= shares;
        totalSupply -= shares;
        emit Transfer(owner, address(0), shares);
    }
}

/// @notice Fixed-price oracle used by the provider harness.
contract ListaBNBOracle is IOracle {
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

contract ListaBNBIrm is IIrm {
    function borrowRate(MarketParams memory, Market memory) external pure returns (uint256) {
        return 0;
    }

    function borrowRateView(MarketParams memory, Market memory) external pure returns (uint256) {
        return 0;
    }
}

/// @notice Third-party caller used to attempt withdrawals/redeems on behalf of the
///         harness without an ERC4626 allowance.
contract ListaBNBActor {
    receive() external payable {}

    function tryWithdraw(
        BNBProvider provider,
        uint256 assets,
        address payable receiver,
        address owner
    ) external returns (bool) {
        try provider.withdraw(assets, receiver, owner) {
            return true;
        } catch {
            return false;
        }
    }

    function tryRedeem(
        BNBProvider provider,
        uint256 shares,
        address payable receiver,
        address owner
    ) external returns (bool) {
        try provider.redeem(shares, receiver, owner) {
            return true;
        } catch {
            return false;
        }
    }
}

/// @notice Medusa/Echidna harness for BNBProvider.
/// @dev Funded with native BNB by the fuzzer (`targetContractsBalances` for Medusa,
///      `balanceContract` for Echidna), so the payable constructor is intentional.
contract ListaBNBProviderHarness {
    using MarketParamsLib for MarketParams;
    using SharesMathLib for uint256;

    ListaBNBWBNB public wbnb;
    ListaBNBVault public vault;
    IMoolah public moolah;
    BNBProvider public provider;
    ListaBNBActor public other;
    Id public marketId;

    MarketParams internal params;

    bool internal lastTransferOk = true;
    bool internal lastRepayRefundOk = true;
    bool internal lastUnauthorizedOk = true;

    constructor() payable {
        wbnb = new ListaBNBWBNB();

        ListaBNBOracle oracle = new ListaBNBOracle();
        ListaBNBIrm irm = new ListaBNBIrm();
        oracle.setPrice(address(wbnb), 1e8);

        Moolah implementation = new Moolah();
        ERC1967Proxy moolahProxy = new ERC1967Proxy(
            address(implementation),
            abi.encodeCall(Moolah.initialize, (address(this), address(this), address(this), 0))
        );
        moolah = IMoolah(address(moolahProxy));
        moolah.enableIrm(address(irm));
        moolah.enableLltv(0.8e18);

        params = MarketParams({
            loanToken: address(wbnb),
            collateralToken: address(wbnb),
            oracle: address(oracle),
            irm: address(irm),
            lltv: 0.8e18
        });
        marketId = params.id();
        moolah.createMarket(params);

        vault = new ListaBNBVault(address(moolah), wbnb);

        BNBProvider implementationProvider =
            new BNBProvider(address(moolah), address(vault), address(wbnb));
        ERC1967Proxy providerProxy = new ERC1967Proxy(
            address(implementationProvider),
            abi.encodeCall(BNBProvider.initialize, (address(this), address(this)))
        );
        provider = BNBProvider(payable(address(providerProxy)));
        provider.addVault(address(vault));

        // Register the provider for the WBNB token. Supply/withdraw for this token
        // can then go through the provider while the harness deals with Moolah
        // directly only for liquidity provisioning.
        moolah.setProvider(marketId, address(provider), true);

        other = new ListaBNBActor();

        assert(_invariantsHold());
    }

    receive() external payable {}

    /* ------------------------------------------------------------------ */
    /*                               ACTIONS                              */
    /* ------------------------------------------------------------------ */

    function action_deposit(uint256 amountSeed) external {
        uint256 available = address(this).balance;
        if (available == 0) return;
        uint256 assets = 1 + (amountSeed % available);

        uint256 sharesBefore = vault.balanceOf(address(this));
        uint256 vaultBalanceBefore = wbnb.balanceOf(address(vault));
        uint256 balanceBefore = address(this).balance;

        provider.deposit{value: assets}(address(this));

        assert(vault.balanceOf(address(this)) - sharesBefore == assets);
        assert(wbnb.balanceOf(address(vault)) - vaultBalanceBefore == assets);
        assert(balanceBefore - address(this).balance == assets);
        lastTransferOk = true;
        _afterCall();
    }

    function action_mint(uint256 shareSeed, uint256 extraSeed) external {
        uint256 available = address(this).balance;
        if (available == 0) return;
        uint256 shares = 1 + (shareSeed % available);
        uint256 extra = extraSeed % (available - shares + 1);

        uint256 sharesBefore = vault.balanceOf(address(this));
        uint256 balanceBefore = address(this).balance;

        provider.mint{value: shares + extra}(shares, address(this));

        assert(vault.balanceOf(address(this)) - sharesBefore == shares);
        assert(balanceBefore - address(this).balance == shares);
        lastTransferOk = true;
        _afterCall();
    }

    function action_withdraw(uint256 amountSeed) external {
        uint256 owned = vault.balanceOf(address(this));
        if (owned == 0) return;
        uint256 assets = 1 + (amountSeed % owned);

        uint256 sharesBefore = vault.balanceOf(address(this));
        uint256 balanceBefore = address(this).balance;

        provider.withdraw(assets, payable(address(this)), address(this));

        assert(owned - vault.balanceOf(address(this)) == assets);
        assert(address(this).balance - balanceBefore == assets);
        assert(vault.balanceOf(address(this)) == sharesBefore - assets);
        lastTransferOk = true;
        _afterCall();
    }

    function action_redeem(uint256 shareSeed) external {
        uint256 owned = vault.balanceOf(address(this));
        if (owned == 0) return;
        uint256 shares = 1 + (shareSeed % owned);

        uint256 balanceBefore = address(this).balance;

        provider.redeem(shares, payable(address(this)), address(this));

        assert(vault.balanceOf(address(this)) == owned - shares);
        assert(address(this).balance - balanceBefore == shares);
        lastTransferOk = true;
        _afterCall();
    }

    function action_supplyLoan(uint256 amountSeed) external {
        uint256 available = address(this).balance;
        if (available == 0) return;
        uint256 assets = 1 + (amountSeed % available);

        wbnb.deposit{value: assets}();
        wbnb.approve(address(moolah), assets);
        uint256 moolahBalanceBefore = wbnb.balanceOf(address(moolah));
        moolah.supply(params, assets, 0, address(this), "");
        assert(wbnb.balanceOf(address(moolah)) - moolahBalanceBefore == assets);
        lastTransferOk = true;
        _afterCall();
    }

    function action_supplyCollateral(uint256 amountSeed) external {
        uint256 available = address(this).balance;
        if (available == 0) return;
        uint256 assets = 1 + (amountSeed % available);

        Position memory before = moolah.position(marketId, address(this));
        provider.supplyCollateral{value: assets}(params, address(this), "");
        Position memory afterPosition = moolah.position(marketId, address(this));
        assert(afterPosition.collateral - before.collateral == assets);
        lastTransferOk = true;
        _afterCall();
    }

    function action_borrow(uint256 amountSeed) external {
        uint256 available = address(this).balance;
        if (available == 0) return;
        uint256 assets = 1 + (amountSeed % available);

        uint256 balanceBefore = address(this).balance;
        (uint256 borrowed, ) = provider.borrow(
            params,
            assets,
            0,
            address(this),
            payable(address(this))
        );
        assert(borrowed == assets);
        assert(address(this).balance - balanceBefore == borrowed);
        lastTransferOk = true;
        _afterCall();
    }

    function action_repay(uint256 amountSeed, uint256 excessSeed) external {
        Position memory p = moolah.position(marketId, address(this));
        if (p.borrowShares == 0) return;

        moolah.accrueInterest(params);
        Market memory market = moolah.market(marketId);
        uint256 debt = uint256(p.borrowShares).toAssetsUp(
            market.totalBorrowAssets,
            market.totalBorrowShares
        );
        if (debt == 0) return;

        uint256 assets = 1 + (amountSeed % debt);
        uint256 available = address(this).balance;
        if (available < assets) return;
        uint256 excess = excessSeed % (available - assets + 1);

        uint256 balanceBefore = address(this).balance;
        (uint256 repaid, ) = provider.repay{value: assets + excess}(
            params,
            assets,
            0,
            address(this),
            ""
        );
        assert(repaid == assets);
        assert(balanceBefore - address(this).balance == assets);
        lastRepayRefundOk = true;
        _afterCall();
    }

    function action_repayShares(uint256 shareSeed, uint256 excessSeed) external {
        Position memory p = moolah.position(marketId, address(this));
        if (p.borrowShares == 0) return;

        moolah.accrueInterest(params);
        Market memory market = moolah.market(marketId);
        uint256 shares = 1 + (shareSeed % p.borrowShares);
        uint256 wrapAmount = uint256(shares).toAssetsUp(
            market.totalBorrowAssets,
            market.totalBorrowShares
        );
        uint256 available = address(this).balance;
        if (available < wrapAmount) return;
        uint256 excess = excessSeed % (available - wrapAmount + 1);

        uint256 balanceBefore = address(this).balance;
        provider.repay{value: wrapAmount + excess}(params, 0, shares, address(this), "");
        assert(balanceBefore - address(this).balance == wrapAmount);
        lastRepayRefundOk = true;
        _afterCall();
    }

    function action_withdrawCollateral(uint256 amountSeed) external {
        Position memory p = moolah.position(marketId, address(this));
        if (p.collateral == 0) return;
        uint256 assets = 1 + (amountSeed % p.collateral);

        uint256 balanceBefore = address(this).balance;
        provider.withdrawCollateral(params, assets, address(this), payable(address(this)));
        assert(address(this).balance - balanceBefore == assets);
        lastTransferOk = true;
        _afterCall();
    }

    /// @dev A third party without an ERC4626 allowance must not be able to withdraw
    ///      the harness's vault shares through the provider.
    function action_unauthorizedWithdraw(uint256 amountSeed) external {
        uint256 owned = vault.balanceOf(address(this));
        if (owned == 0) return;
        uint256 assets = 1 + (amountSeed % owned);

        uint256 otherBefore = address(other).balance;
        bool ok = other.tryWithdraw(provider, assets, payable(address(other)), address(this));
        assert(!ok);
        assert(address(other).balance == otherBefore);
        lastUnauthorizedOk = true;
        _afterCall();
    }

    function action_unauthorizedRedeem(uint256 shareSeed) external {
        uint256 owned = vault.balanceOf(address(this));
        if (owned == 0) return;
        uint256 shares = 1 + (shareSeed % owned);

        uint256 otherBefore = address(other).balance;
        bool ok = other.tryRedeem(provider, shares, payable(address(other)), address(this));
        assert(!ok);
        assert(address(other).balance == otherBefore);
        lastUnauthorizedOk = true;
        _afterCall();
    }

    /// @dev A third party with an allowance can withdraw, and the BNB sent to the
    ///      receiver must equal the assets credited by the vault.
    function action_delegateWithdraw(uint256 amountSeed) external {
        uint256 owned = vault.balanceOf(address(this));
        if (owned == 0) return;
        uint256 assets = 1 + (amountSeed % owned);

        vault.approve(address(other), assets);
        uint256 otherBefore = address(other).balance;
        bool ok = other.tryWithdraw(provider, assets, payable(address(other)), address(this));
        assert(ok);
        assert(address(other).balance - otherBefore == assets);
        assert(vault.allowance(address(this), address(other)) == 0);
        lastTransferOk = true;
        _afterCall();
    }

    /* ------------------------------------------------------------------ */
    /*                              PROPERTIES                            */
    /* ------------------------------------------------------------------ */

    function property_providerHoldsNothing() external view returns (bool) {
        return _providerEmpty();
    }

    function property_vaultSolvent() external view returns (bool) {
        return wbnb.balanceOf(address(vault)) == vault.totalSupply();
    }

    function property_transferExact() external view returns (bool) {
        return lastTransferOk;
    }

    function property_repayRefundExact() external view returns (bool) {
        return lastRepayRefundOk;
    }

    function property_unauthorizedReverts() external view returns (bool) {
        return lastUnauthorizedOk;
    }

    function assert_invariants() external view {
        assert(_invariantsHold());
    }

    /* ------------------------------------------------------------------ */
    /*                               HELPERS                              */
    /* ------------------------------------------------------------------ */

    function _afterCall() internal view {
        assert(_invariantsHold());
    }

    function _invariantsHold() internal view returns (bool) {
        return
            _providerEmpty() &&
            wbnb.balanceOf(address(vault)) == vault.totalSupply() &&
            lastTransferOk &&
            lastRepayRefundOk &&
            lastUnauthorizedOk;
    }

    function _providerEmpty() internal view returns (bool) {
        return address(provider).balance == 0 && wbnb.balanceOf(address(provider)) == 0;
    }
}
