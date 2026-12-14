// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";

import {Moolah} from "../../src/moolah/Moolah.sol";
import {IMoolah, MarketParams, Market, Position, Id} from "../../src/moolah/interfaces/IMoolah.sol";
import {IOracle, TokenConfig} from "../../src/moolah/interfaces/IOracle.sol";
import {IIrm} from "../../src/moolah/interfaces/IIrm.sol";
import {MarketParamsLib} from "../../src/moolah/libraries/MarketParamsLib.sol";

import {SlisBNBProvider} from "../../src/provider/SlisBNBProvider.sol";
import {ILpToken} from "../../src/provider/interfaces/ILpToken.sol";
import {IStakeManager} from "../../src/oracle/interfaces/IStakeManager.sol";

/// @notice ERC20 used for the slisBNB collateral token and the two loan tokens.
contract ListaSLBToken {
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

    function burn(address from, uint256 amount) external {
        require(balanceOf[from] >= amount, "insufficient balance");
        balanceOf[from] -= amount;
        totalSupply -= amount;
        emit Transfer(from, address(0), amount);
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

/// @notice LP token mock. The provider mints/burns directly.
contract ListaSLBLpToken is ListaSLBToken {
    constructor() ListaSLBToken("Lista LP", "lLP") {}
}

/// @notice 1:1 stake manager mock.
contract ListaSLBStakeManager is IStakeManager {
    function convertBnbToSnBnb(uint256 amount) external pure returns (uint256) {
        return amount;
    }

    function convertSnBnbToBnb(uint256 amount) external pure returns (uint256) {
        return amount;
    }
}

contract ListaSLBOracle is IOracle {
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

contract ListaSLBIrm is IIrm {
    function borrowRate(MarketParams memory, Market memory) external pure returns (uint256) {
        return 0;
    }

    function borrowRateView(MarketParams memory, Market memory) external pure returns (uint256) {
        return 0;
    }
}

/// @notice User forwarder. The provider pulls collateral from msg.sender, so each
///         user needs a stable address that holds slisBNB and approves the provider.
contract ListaSLBActor {
    SlisBNBProvider public immutable provider;
    ListaSLBToken public immutable token;

    constructor(SlisBNBProvider provider_, ListaSLBToken token_) {
        provider = provider_;
        token = token_;
        token_.approve(address(provider_), type(uint256).max);
    }

    function supply(MarketParams calldata params, uint256 assets) external {
        provider.supplyCollateral(params, assets, address(this), "");
    }

    function withdraw(MarketParams calldata params, uint256 assets, address receiver) external {
        provider.withdrawCollateral(params, assets, address(this), receiver);
    }
}

/// @notice Medusa/Echidna harness for SlisBNBProvider.
/// @dev Two markets share the same collateral token (the slisBNB token) and the
///      same provider, so `userTotalDeposit` must be the sum over both markets.
contract ListaSlisBNBProviderHarness {
    using MarketParamsLib for MarketParams;

    ListaSLBToken public token;
    ListaSLBLpToken public lpToken;
    ListaSLBStakeManager public stakeManager;
    ListaSLBOracle public oracle;
    IMoolah public moolah;
    SlisBNBProvider public provider;

    Id public marketId1;
    Id public marketId2;
    MarketParams internal params1;
    MarketParams internal params2;

    ListaSLBActor[3] internal actors;

    bool internal syncOk = true;

    constructor() {
        token = new ListaSLBToken("Lista slisBNB", "slisBNB");
        lpToken = new ListaSLBLpToken();
        stakeManager = new ListaSLBStakeManager();
        oracle = new ListaSLBOracle();
        ListaSLBIrm irm = new ListaSLBIrm();

        ListaSLBToken loan1 = new ListaSLBToken("Lista Loan A", "lLOANA");
        ListaSLBToken loan2 = new ListaSLBToken("Lista Loan B", "lLOANB");
        oracle.setPrice(address(loan1), 1e8);
        oracle.setPrice(address(loan2), 1e8);
        oracle.setPrice(address(token), 1e8);

        Moolah implementation = new Moolah();
        ERC1967Proxy moolahProxy = new ERC1967Proxy(
            address(implementation),
            abi.encodeCall(Moolah.initialize, (address(this), address(this), address(this), 0))
        );
        moolah = IMoolah(address(moolahProxy));
        moolah.enableIrm(address(irm));
        moolah.enableLltv(0.8e18);

        params1 = MarketParams({
            loanToken: address(loan1),
            collateralToken: address(token),
            oracle: address(oracle),
            irm: address(irm),
            lltv: 0.8e18
        });
        params2 = MarketParams({
            loanToken: address(loan2),
            collateralToken: address(token),
            oracle: address(oracle),
            irm: address(irm),
            lltv: 0.8e18
        });
        marketId1 = params1.id();
        marketId2 = params2.id();
        moolah.createMarket(params1);
        moolah.createMarket(params2);

        SlisBNBProvider implementationProvider = new SlisBNBProvider(
            address(moolah),
            address(token),
            address(stakeManager),
            address(lpToken)
        );
        ERC1967Proxy providerProxy = new ERC1967Proxy(
            address(implementationProvider),
            abi.encodeCall(
                SlisBNBProvider.initialize,
                (address(this), address(this), uint128(0.8e18))
            )
        );
        provider = SlisBNBProvider(address(providerProxy));
        provider.addMPCWallet(address(0x3), 1e30);

        moolah.setProvider(marketId1, address(provider), true);
        moolah.setProvider(marketId2, address(provider), true);

        for (uint256 i; i < 3; ++i) {
            actors[i] = new ListaSLBActor(provider, token);
            token.mint(address(actors[i]), 1e30);
        }

        // Seed each actor with collateral in both markets.
        for (uint256 i; i < 3; ++i) {
            actors[i].supply(params1, 1e22);
            actors[i].supply(params2, 5e21);
        }

        assert(_invariantsHold());
    }

    /* ------------------------------------------------------------------ */
    /*                               ACTIONS                              */
    /* ------------------------------------------------------------------ */

    function action_supply(uint256 actorSeed, uint256 marketSeed, uint256 amountSeed) external {
        ListaSLBActor actor = _actor(actorSeed);
        MarketParams memory params = _params(marketSeed);
        uint256 assets = 1e18 + (amountSeed % 1e22);
        actor.supply(params, assets);
        _checkInvariants();
    }

    function action_withdraw(uint256 actorSeed, uint256 marketSeed, uint256 amountSeed) external {
        ListaSLBActor actor = _actor(actorSeed);
        Id id = _id(marketSeed);
        MarketParams memory params = _params(marketSeed);
        Position memory p = moolah.position(id, address(actor));
        if (p.collateral == 0) return;
        uint256 assets = 1 + (amountSeed % p.collateral);

        uint256 balanceBefore = token.balanceOf(address(actor));
        actor.withdraw(params, assets, address(actor));
        assert(token.balanceOf(address(actor)) - balanceBefore == assets);
        _checkInvariants();
    }

    /// @dev Change the LP rate and sync one user. Collateral must not move.
    function action_syncUserLp(uint256 actorSeed, uint256 marketSeed, uint256 rateSeed) external {
        ListaSLBActor actor = _actor(actorSeed);
        Id id = _id(marketSeed);
        _changeRate(rateSeed);

        uint256 collateralBefore = _collateral(id, address(actor));
        try provider.syncUserLp(id, address(actor)) {
            assert(_collateral(id, address(actor)) == collateralBefore);
            syncOk = true;
        } catch {}
        _checkInvariants();
    }

    /// @dev Bulk sync never changes any collateral either.
    function action_bulkSyncUserLp(uint256 rateSeed) external {
        _changeRate(rateSeed);

        uint256[3] memory market1Before;
        uint256[3] memory market2Before;
        for (uint256 i; i < 3; ++i) {
            market1Before[i] = _collateral(marketId1, address(actors[i]));
            market2Before[i] = _collateral(marketId2, address(actors[i]));
        }

        Id[] memory ids = new Id[](2);
        ids[0] = marketId1;
        ids[1] = marketId2;
        address[] memory accounts = new address[](3);
        accounts[0] = address(actors[0]);
        accounts[1] = address(actors[1]);
        accounts[2] = address(actors[2]);

        provider.bulkSyncUserLp(ids, accounts);

        for (uint256 i; i < 3; ++i) {
            assert(_collateral(marketId1, address(actors[i])) == market1Before[i]);
            assert(_collateral(marketId2, address(actors[i])) == market2Before[i]);
        }
        syncOk = true;
        _checkInvariants();
    }

    function action_setUserLpRate(uint256 rateSeed) external {
        _changeRate(rateSeed);
        _checkInvariants();
    }

    /* ------------------------------------------------------------------ */
    /*                              PROPERTIES                            */
    /* ------------------------------------------------------------------ */

    function property_marketDepositMatchesCollateral() external view returns (bool) {
        return
            _marketDepositOk(address(actors[0])) &&
            _marketDepositOk(address(actors[1])) &&
            _marketDepositOk(address(actors[2]));
    }

    function property_totalDepositIsSum() external view returns (bool) {
        return
            _totalDepositOk(address(actors[0])) &&
            _totalDepositOk(address(actors[1])) &&
            _totalDepositOk(address(actors[2]));
    }

    function property_syncKeepsCollateral() external view returns (bool) {
        return syncOk;
    }

    function assert_invariants() external view {
        assert(_invariantsHold());
    }

    /* ------------------------------------------------------------------ */
    /*                               HELPERS                              */
    /* ------------------------------------------------------------------ */

    function _actor(uint256 seed) internal view returns (ListaSLBActor) {
        return actors[seed % 3];
    }

    function _params(uint256 marketSeed) internal view returns (MarketParams memory) {
        if (marketSeed % 2 == 0) return params1;
        return params2;
    }

    function _id(uint256 marketSeed) internal view returns (Id) {
        if (marketSeed % 2 == 0) return marketId1;
        return marketId2;
    }

    function _changeRate(uint256 rateSeed) internal {
        uint128 current = provider.userLpRate();
        uint128 newRate = uint128(1e17 + (rateSeed % 9e17));
        if (newRate == current) {
            newRate = current == 1e18 ? uint128(1e17) : current + 1;
        }
        provider.setUserLpRate(newRate);
    }

    function _marketDepositOk(address account) internal view returns (bool) {
        if (moolah.providers(marketId1, address(token)) != address(provider)) return false;
        if (moolah.providers(marketId2, address(token)) != address(provider)) return false;
        return
            provider.userMarketDeposit(account, marketId1) == _collateral(marketId1, account) &&
            provider.userMarketDeposit(account, marketId2) == _collateral(marketId2, account);
    }

    function _collateral(Id id, address account) internal view returns (uint256) {
        Position memory p = moolah.position(id, account);
        return p.collateral;
    }

    function _totalDepositOk(address account) internal view returns (bool) {
        return
            provider.userTotalDeposit(account) ==
            provider.userMarketDeposit(account, marketId1) +
                provider.userMarketDeposit(account, marketId2);
    }

    function _checkInvariants() internal view {
        assert(_invariantsHold());
    }

    function _invariantsHold() internal view returns (bool) {
        return
            _marketDepositOk(address(actors[0])) &&
            _marketDepositOk(address(actors[1])) &&
            _marketDepositOk(address(actors[2])) &&
            _totalDepositOk(address(actors[0])) &&
            _totalDepositOk(address(actors[1])) &&
            _totalDepositOk(address(actors[2])) &&
            syncOk;
    }
}
