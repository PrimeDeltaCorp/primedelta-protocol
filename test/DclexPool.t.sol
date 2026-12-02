// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.26;

import {Test, console} from "forge-std/Test.sol";
import {IStock} from "dclex-blockchain/contracts/interfaces/IStock.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Errors} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {InvalidDID} from "dclex-blockchain/contracts/libs/Model.sol";
import {DclexPool} from "../src/DclexPool.sol";
import {IPriceOracle} from "../src/IPriceOracle.sol";
import {Stock} from "dclex-blockchain/contracts/dclex/Stock.sol";
import {USDCMock} from "../test/USDCMock.sol";
import {Factory} from "dclex-blockchain/contracts/dclex/Factory.sol";
import {TokenBuilder} from "dclex-blockchain/contracts/dclex/TokenBuilder.sol";
import {
    DigitalIdentity
} from "dclex-blockchain/contracts/dclex/DigitalIdentity.sol";
import {
    SignatureUtils
} from "dclex-blockchain/contracts/dclex/SignatureUtils.sol";
import {DeployDclex} from "script/DeployDclex.s.sol";
import {MockPriceOracle} from "./MockPriceOracle.sol";
import {TestBalance} from "./TestBalance.sol";
import {DclexRouterMock} from "../test/DclexRouterMock.sol";
import {DeployDclexPool} from "script/DeployDclexPool.s.sol";
import {HelperConfig} from "script/HelperConfig.s.sol";

contract DclexPoolTest is Test, TestBalance {
    event LiquidityAdded(
        uint256 addedLiquidity,
        uint256 addedStockAmount,
        uint256 addedUsdcAmount
    );
    event LiquidityRemoved(
        uint256 removedLiquidity,
        uint256 removedStockAmount,
        uint256 removedUsdcAmount
    );
    event SwapExecuted(
        bool stablecoinInput,
        uint256 inputAmount,
        uint256 outputAmount,
        uint256 stockPrice,
        uint256 usdcPrice,
        address recipient
    );
    event ProtocolFeeRateChanged(uint256 feeRate);
    event FeeRecipientChanged(address feeRecipient);
    event ProtocolFeeWithdrawn(
        uint256 stocksWithdrawn,
        uint256 usdcWithdrawn,
        address recipient
    );

    bytes32 internal AAPL_PRICE_FEED_ID;
    bytes32 internal NVDA_PRICE_FEED_ID;
    bytes[] internal PRICE_DATA = new bytes[](0);
    address internal POOL_ADMIN;
    address internal FEE_RECIPIENT;
    address internal ADMIN = makeAddr("admin");
    address internal MASTER_ADMIN = makeAddr("master_admin");
    address internal USER_1 = makeAddr("user_1");
    address internal USER_2 = makeAddr("user_2");
    address internal RECEIVER_1 = makeAddr("receiver_1");
    address internal RECEIVER_2 = makeAddr("receiver_2");
    DclexPool internal aaplPool;
    DclexPool internal nvdaPool;
    DigitalIdentity internal digitalIdentity;
    TokenBuilder internal tokenBuilder;
    Factory internal stocksFactory;
    Stock internal aaplStock;
    Stock internal nvdaStock;
    USDCMock internal usdcMock;
    MockPriceOracle priceOracle;
    DclexRouterMock routerMock1;
    DclexRouterMock routerMock2;
    HelperConfig public helperConfig;

    receive() external payable {}

    function setUp() public virtual {
        DeployDclex deployer = new DeployDclex();
        DeployDclex.DclexContracts memory contracts = deployer.run(
            ADMIN,
            MASTER_ADMIN
        );
        digitalIdentity = contracts.digitalIdentity;
        stocksFactory = contracts.stocksFactory;

        helperConfig = new HelperConfig();
        HelperConfig.NetworkConfig memory config = helperConfig.getConfig();
        POOL_ADMIN = config.admin;
        FEE_RECIPIENT = config.feeRecipient;
        usdcMock = USDCMock(address(config.dusdToken));
        priceOracle = MockPriceOracle(address(config.oracle));
        vm.startPrank(ADMIN);
        string[] memory stockNames = new string[](2);
        string[] memory stockSymbols = new string[](2);
        stockNames[0] = "Apple";
        stockSymbols[0] = "AAPL";
        stockNames[1] = "NVIDIA";
        stockSymbols[1] = "NVDA";
        stocksFactory.createStocks(stockNames, stockSymbols);
        vm.stopPrank();
        aaplStock = Stock(stocksFactory.stocks("AAPL"));
        nvdaStock = Stock(stocksFactory.stocks("NVDA"));
        vm.prank(ADMIN);
        digitalIdentity.mintAdmin(FEE_RECIPIENT, 0, bytes32(0));
        DeployDclexPool poolDeployer = new DeployDclexPool();
        aaplPool = poolDeployer.run(aaplStock, helperConfig, 0, 0, 0, address(this));
        nvdaPool = poolDeployer.run(nvdaStock, helperConfig, 0, 0, 0, address(this));
        vm.prank(ADMIN);
        digitalIdentity.mintAdmin(address(aaplPool), 0, bytes32(0));
        vm.prank(ADMIN);
        digitalIdentity.mintAdmin(address(nvdaPool), 0, bytes32(0));
        AAPL_PRICE_FEED_ID = keccak256(abi.encodePacked(address(aaplStock)));
        NVDA_PRICE_FEED_ID = keccak256(abi.encodePacked(address(nvdaStock)));
        updatePrice(AAPL_PRICE_FEED_ID, 1 ether);
        updatePrice(NVDA_PRICE_FEED_ID, 1 ether);
        setupAccount(address(this));
        setupAccount(USER_1);
        setupAccount(USER_2);
        vm.startPrank(ADMIN);
        digitalIdentity.mintAdmin(RECEIVER_1, 0, bytes32(0));
        digitalIdentity.mintAdmin(RECEIVER_2, 0, bytes32(0));
        console.log(digitalIdentity.verifyTransfer(RECEIVER_1, RECEIVER_2));
        console.log(address(digitalIdentity));
        vm.stopPrank();
        routerMock1 = new DclexRouterMock();
        routerMock2 = new DclexRouterMock();
        setupAccount(address(routerMock1));
        setupAccount(address(routerMock2));
    }

    modifier liquidityMinted() {
        address liquidityProvider = makeAddr("liquidityProvider");
        vm.startPrank(POOL_ADMIN);
        aaplPool.grantRole(aaplPool.INITIALIZER_ROLE(), liquidityProvider);
        nvdaPool.grantRole(nvdaPool.INITIALIZER_ROLE(), liquidityProvider);
        vm.stopPrank();
        vm.startPrank(ADMIN);
        digitalIdentity.mintAdmin(liquidityProvider, 0, bytes32(0));
        vm.stopPrank();
        vm.startPrank(ADMIN);
        stocksFactory.forceMintStocks("AAPL", liquidityProvider, 5000 ether);
        stocksFactory.forceMintStocks("NVDA", liquidityProvider, 5000 ether);
        vm.stopPrank();
        usdcMock.mint(liquidityProvider, 10000e6);
        vm.startPrank(liquidityProvider);
        aaplStock.approve(address(aaplPool), 5000 ether);
        nvdaStock.approve(address(nvdaPool), 5000 ether);
        usdcMock.approve(address(aaplPool), 5000e6);
        usdcMock.approve(address(nvdaPool), 5000e6);
        aaplPool.initialize(5000 ether, 5000e6, liquidityProvider, PRICE_DATA);
        nvdaPool.initialize(5000 ether, 5000e6, liquidityProvider, PRICE_DATA);
        vm.stopPrank();
        _;
    }

    function setupAccount(address account) private {
        usdcMock.mint(account, 100000e6);
        vm.prank(ADMIN);
        digitalIdentity.mintAdmin(account, 0, bytes32(0));
        vm.startPrank(ADMIN);
        stocksFactory.forceMintStocks("AAPL", account, 100000 ether);
        stocksFactory.forceMintStocks("NVDA", account, 10000 ether);
        vm.startPrank(account);
        aaplStock.approve(address(aaplPool), 100000 ether);
        nvdaStock.approve(address(nvdaPool), 100000 ether);
        usdcMock.approve(address(aaplPool), 100000e6);
        usdcMock.approve(address(nvdaPool), 100000e6);
        vm.stopPrank();
    }

    function applySplit(
        string memory symbol,
        uint256 numerator,
        uint256 denominator,
        bytes32 priceFeedId,
        uint256 postSplitPrice
    ) private {
        string[] memory symbols = new string[](1);
        symbols[0] = symbol;
        vm.startPrank(ADMIN);
        stocksFactory.pauseStocks(symbols);
        stocksFactory.setStockMultiplier(symbol, numerator, denominator);
        vm.stopPrank();
        updatePrice(priceFeedId, postSplitPrice);
        vm.startPrank(ADMIN);
        stocksFactory.unpauseStocks(symbols);
        vm.stopPrank();
    }

    function updatePrice(bytes32 priceFeedId, uint256 price) private {
        skip(1);
        priceOracle.setPrice(priceFeedId, price);
    }

    function updateRawPrice(bytes32 priceFeedId, int64 price, int32 expo) private {
        skip(1);
        priceOracle.setRawPrice(priceFeedId, price, expo);
    }

    // Approves the redeployed pool for `account`, mirroring the approve
    // portion of `setupAccount`. Used by the redeploy helpers below — the
    // old pool's allowances point at the previous pool address and don't
    // carry across.
    function _approveAaplPool(address account) private {
        vm.startPrank(account);
        aaplStock.approve(address(aaplPool), 100000 ether);
        usdcMock.approve(address(aaplPool), 100000e6);
        vm.stopPrank();
    }

    function _approveNvdaPool(address account) private {
        vm.startPrank(account);
        nvdaStock.approve(address(nvdaPool), 100000 ether);
        usdcMock.approve(address(nvdaPool), 100000e6);
        vm.stopPrank();
    }

    // Fee curve is immutable on the pool contract (issue #311 — legal
    // requirement). Tests that need a non-default curve redeploy the
    // pool via these helpers and the `feeCurve` / `nvdaFeeCurve`
    // modifiers below. `deploy` (no broadcast) is used so the redeploy
    // composes with active pranks inside modifiers.
    function _redeployAaplPool(uint256 feeA, uint256 feeB, uint256 protocolFeeRate) private {
        DeployDclexPool poolDeployer = new DeployDclexPool();
        aaplPool = poolDeployer.deploy(aaplStock, helperConfig, feeA, feeB, protocolFeeRate, address(this));
        vm.prank(ADMIN);
        digitalIdentity.mintAdmin(address(aaplPool), 0, bytes32(0));
        _approveAaplPool(address(this));
        _approveAaplPool(USER_1);
        _approveAaplPool(USER_2);
        _approveAaplPool(address(routerMock1));
        _approveAaplPool(address(routerMock2));
    }

    function _redeployNvdaPool(uint256 feeA, uint256 feeB, uint256 protocolFeeRate) private {
        DeployDclexPool poolDeployer = new DeployDclexPool();
        nvdaPool = poolDeployer.deploy(nvdaStock, helperConfig, feeA, feeB, protocolFeeRate, address(this));
        vm.prank(ADMIN);
        digitalIdentity.mintAdmin(address(nvdaPool), 0, bytes32(0));
        _approveNvdaPool(address(this));
        _approveNvdaPool(USER_1);
        _approveNvdaPool(USER_2);
        _approveNvdaPool(address(routerMock1));
        _approveNvdaPool(address(routerMock2));
    }

    // Legacy (baseFee, sensitivity) ergonomics map to the raw
    // (feeCurveA, feeCurveB) constructor args:
    //   feeCurveA = sensitivity / 4
    //   feeCurveB = baseFeeRate - sensitivity
    // Place this modifier BEFORE liquidityMinted so the pool is
    // redeployed before liquidity gets minted into it.
    modifier feeCurve(uint256 baseFeeRate, uint256 sensitivity) {
        _redeployAaplPool(sensitivity / 4, baseFeeRate - sensitivity, 0);
        _;
    }

    modifier nvdaFeeCurve(uint256 baseFeeRate, uint256 sensitivity) {
        _redeployNvdaPool(sensitivity / 4, baseFeeRate - sensitivity, 0);
        _;
    }

    modifier feeCurveAndProtocolFee(
        uint256 baseFeeRate,
        uint256 sensitivity,
        uint256 protocolFeeRate
    ) {
        _redeployAaplPool(sensitivity / 4, baseFeeRate - sensitivity, protocolFeeRate);
        _;
    }

    modifier nvdaFeeCurveAndProtocolFee(
        uint256 baseFeeRate,
        uint256 sensitivity,
        uint256 protocolFeeRate
    ) {
        _redeployNvdaPool(sensitivity / 4, baseFeeRate - sensitivity, protocolFeeRate);
        _;
    }

    // For tests that change the fee curve mid-test — fee curve is
    // immutable on the pool, so this redeploys aaplPool/nvdaPool and
    // remints its 5000/5000 initial liquidity. Same legacy
    // (baseFee, sensitivity) ergonomics as the deleted setter helper.
    function _redeployAaplWithLiquidity(
        uint256 baseFeeRate,
        uint256 sensitivity
    ) private {
        _redeployAaplPool(sensitivity / 4, baseFeeRate - sensitivity, 0);
        address liquidityProvider = makeAddr("liquidityProvider");
        vm.startPrank(POOL_ADMIN);
        aaplPool.grantRole(aaplPool.INITIALIZER_ROLE(), liquidityProvider);
        nvdaPool.grantRole(nvdaPool.INITIALIZER_ROLE(), liquidityProvider);
        vm.stopPrank();
        if (
            !digitalIdentity.verifyTransfer(liquidityProvider, liquidityProvider)
        ) {
            vm.prank(ADMIN);
            digitalIdentity.mintAdmin(liquidityProvider, 0, bytes32(0));
        }
        vm.startPrank(ADMIN);
        stocksFactory.forceMintStocks("AAPL", liquidityProvider, 5000 ether);
        vm.stopPrank();
        usdcMock.mint(liquidityProvider, 5000e6);
        vm.startPrank(liquidityProvider);
        aaplStock.approve(address(aaplPool), 5000 ether);
        usdcMock.approve(address(aaplPool), 5000e6);
        aaplPool.initialize(5000 ether, 5000e6, liquidityProvider, PRICE_DATA);
        vm.stopPrank();
    }

    function _redeployNvdaWithLiquidity(
        uint256 baseFeeRate,
        uint256 sensitivity
    ) private {
        _redeployNvdaPool(sensitivity / 4, baseFeeRate - sensitivity, 0);
        address liquidityProvider = makeAddr("liquidityProvider");
        vm.startPrank(POOL_ADMIN);
        aaplPool.grantRole(aaplPool.INITIALIZER_ROLE(), liquidityProvider);
        nvdaPool.grantRole(nvdaPool.INITIALIZER_ROLE(), liquidityProvider);
        vm.stopPrank();
        if (
            !digitalIdentity.verifyTransfer(liquidityProvider, liquidityProvider)
        ) {
            vm.prank(ADMIN);
            digitalIdentity.mintAdmin(liquidityProvider, 0, bytes32(0));
        }
        vm.startPrank(ADMIN);
        stocksFactory.forceMintStocks("NVDA", liquidityProvider, 5000 ether);
        vm.stopPrank();
        usdcMock.mint(liquidityProvider, 5000e6);
        vm.startPrank(liquidityProvider);
        nvdaStock.approve(address(nvdaPool), 5000 ether);
        usdcMock.approve(address(nvdaPool), 5000e6);
        nvdaPool.initialize(5000 ether, 5000e6, liquidityProvider, PRICE_DATA);
        vm.stopPrank();
    }

    function setPoolStockBalance(
        DclexPool pool,
        uint256 desiredAmount
    ) private {
        IERC20 stockToken = pool.stockToken();
        uint256 poolBalance = stockToken.balanceOf(address(pool));
        if (desiredAmount < poolBalance) {
            vm.prank(address(pool));
            stockToken.transfer(address(this), poolBalance - desiredAmount);
        } else {
            stockToken.transfer(address(pool), desiredAmount - poolBalance);
        }
        assertEq(pool.stockToken().balanceOf(address(pool)), desiredAmount);
    }

    function setPoolUSDCBalance(DclexPool pool, uint256 desiredAmount) private {
        uint256 poolBalance = usdcMock.balanceOf(address(pool));
        if (desiredAmount < poolBalance) {
            vm.prank(address(pool));
            usdcMock.transfer(address(this), poolBalance - desiredAmount);
        } else {
            usdcMock.transfer(address(pool), desiredAmount - poolBalance);
        }
        assertEq(usdcMock.balanceOf(address(pool)), desiredAmount);
    }

    function setPoolStocksProportion(
        DclexPool pool,
        bytes32 stockPriceFeedId,
        uint256 desiredProportion
    ) private {
        if (desiredProportion == 1 ether) {
            setPoolUSDCBalance(pool, 0);
            return;
        }
        uint256 usdcBalance = usdcMock.balanceOf(address(pool));
        IPriceOracle.Price memory p = priceOracle.getPriceNoOlderThan(stockPriceFeedId, type(uint256).max);
        uint256 currentStockPrice = uint256(uint64(p.price)) * 1e10;
        uint256 desiredStockBalance = (usdcBalance * desiredProportion * 1e30) /
            (currentStockPrice * (1e18 - desiredProportion));
        setPoolStockBalance(pool, desiredStockBalance);
    }

    function assertOutputFeeRate(
        uint256 expectedFeeRate,
        uint256 outputReceived,
        uint256 netOutput
    ) public pure {
        uint256 feeRate = (1e18 * (netOutput - outputReceived)) / netOutput;
        assertApproxEqAbsDecimal(feeRate, expectedFeeRate, 0.001 ether, 18);
    }

    function assertInputFeeRateExact(
        uint256 expectedFeeRate,
        uint256 inputPaid,
        uint256 netInput
    ) public pure {
        uint256 feeRate = (1e18 * (inputPaid - netInput)) / inputPaid;
        assertApproxEqAbsDecimal(feeRate, expectedFeeRate, 1e9, 18);
    }

    function assertInputFeeRate(
        uint256 expectedFeeRate,
        uint256 inputPaid,
        uint256 netInput
    ) public pure {
        uint256 feeRate = (1e18 * (inputPaid - netInput)) / inputPaid;
        assertApproxEqAbsDecimal(feeRate, expectedFeeRate, 0.001 ether, 18);
    }

    function assertStockToUSDCExactInputFeeRate(
        DclexPool pool,
        uint256 expectedFeeRate
    ) public {
        recordBalance(address(usdcMock), address(this));
        pool.swapExactInput(false, 1 ether, address(this), "", PRICE_DATA);
        int256 balanceChange = getBalanceChange();
        int256 feeRate = (1e6 - balanceChange) * 1e12;
        assertApproxEqAbsDecimal(
            feeRate,
            int256(expectedFeeRate),
            0.001 ether,
            18
        );
    }

    function assertStockToUSDCExactOutputFeeRate(
        DclexPool pool,
        uint256 expectedFeeRate
    ) public {
        recordBalance(address(aaplStock), address(this));
        pool.swapExactOutput(false, 1e6, address(this), "", PRICE_DATA);
        int256 balanceChange = getBalanceChange();
        int256 grossPaid = -balanceChange;
        int256 feeRate = ((grossPaid - 1e18) * 1e18) / grossPaid;
        assertApproxEqAbsDecimal(
            feeRate,
            int256(expectedFeeRate),
            0.001 ether,
            18
        );
    }

    function assertUSDCToStockExactInputFeeRate(
        DclexPool pool,
        uint256 expectedFeeRate
    ) public {
        recordBalance(address(aaplStock), address(this));
        pool.swapExactInput(true, 1e6, address(this), "", PRICE_DATA);
        int256 balanceChange = getBalanceChange();
        int256 feeRate = 1e18 - balanceChange;
        assertApproxEqAbsDecimal(
            feeRate,
            int256(expectedFeeRate),
            0.001 ether,
            18
        );
    }

    function assertUSDCToStockExactOutputFeeRate(
        DclexPool pool,
        uint256 expectedFeeRate
    ) public {
        recordBalance(address(usdcMock), address(this));
        pool.swapExactOutput(true, 1 ether, address(this), "", PRICE_DATA);
        int256 balanceChange = getBalanceChange();
        int256 grossPaid = -balanceChange;
        int256 feeRate = ((grossPaid - 1e6) * 1e18) / grossPaid;
        assertApproxEqAbsDecimal(
            feeRate,
            int256(expectedFeeRate),
            0.001 ether,
            18
        );
    }

    function dclexSwapCallback(
        address token,
        uint256 amount,
        bytes calldata
    ) external {
        IERC20(token).transfer(msg.sender, amount);
    }

    function testSwapExactOutputSendsBackRequestedTokensAmount()
        public
        liquidityMinted
    {
        uint256 outputBalanceBefore = aaplStock.balanceOf(address(this));
        aaplPool.swapExactOutput(true, 1 ether, address(this), "", PRICE_DATA);
        uint256 outputBalanceAfter = aaplStock.balanceOf(address(this));
        assertEq(outputBalanceAfter - outputBalanceBefore, 1 ether);

        outputBalanceBefore = nvdaStock.balanceOf(address(this));
        nvdaPool.swapExactOutput(
            true,
            10.000001 ether,
            address(this),
            "",
            PRICE_DATA
        );
        outputBalanceAfter = nvdaStock.balanceOf(address(this));
        assertEq(outputBalanceAfter - outputBalanceBefore, 10.000001 ether);

        outputBalanceBefore = usdcMock.balanceOf(address(this));
        nvdaPool.swapExactOutput(false, 300e6, address(this), "", PRICE_DATA);
        outputBalanceAfter = usdcMock.balanceOf(address(this));
        assertEq(outputBalanceAfter - outputBalanceBefore, 300e6);
    }

    function testSwapExactOutputSendsTokensToRecipient()
        public
        liquidityMinted
    {
        uint256 outputBalanceBefore = aaplStock.balanceOf(address(routerMock1));
        vm.prank(address(routerMock2));
        aaplPool.swapExactOutput(
            true,
            1 ether,
            address(routerMock1),
            "",
            PRICE_DATA
        );
        uint256 outputBalanceAfter = aaplStock.balanceOf(address(routerMock1));
        assertEq(outputBalanceAfter - outputBalanceBefore, 1 ether);

        outputBalanceBefore = aaplStock.balanceOf(address(routerMock2));
        vm.prank(address(routerMock1));
        aaplPool.swapExactOutput(
            true,
            1 ether,
            address(routerMock2),
            "",
            PRICE_DATA
        );
        outputBalanceAfter = aaplStock.balanceOf(address(routerMock2));
        assertEq(outputBalanceAfter - outputBalanceBefore, 1 ether);
    }

    function testSwapExactOutputCallsBackIntoCaller() public liquidityMinted {
        vm.prank(address(routerMock1));
        aaplPool.swapExactOutput(true, 1 ether, USER_1, "", PRICE_DATA);
        assertTrue(routerMock1.dclexSwapCallbackCalled());
        assertFalse(routerMock2.dclexSwapCallbackCalled());

        routerMock1.reset();

        vm.prank(address(routerMock2));
        aaplPool.swapExactOutput(true, 1 ether, USER_1, "", PRICE_DATA);
        assertFalse(routerMock1.dclexSwapCallbackCalled());
        assertTrue(routerMock2.dclexSwapCallbackCalled());
    }

    function testSwapExactOutputCallsBackWithInputTokenAmountToBePaid()
        public
        liquidityMinted
    {
        vm.expectCall(
            address(routerMock1),
            abi.encodeCall(
                routerMock1.dclexSwapCallback,
                (address(usdcMock), 1e6, "")
            )
        );
        vm.prank(address(routerMock1));
        aaplPool.swapExactOutput(true, 1 ether, USER_1, "", PRICE_DATA);

        updatePrice(AAPL_PRICE_FEED_ID, 20 ether);

        vm.expectCall(
            address(routerMock1),
            abi.encodeCall(
                routerMock1.dclexSwapCallback,
                (address(usdcMock), 80e6, "")
            )
        );
        vm.prank(address(routerMock1));
        aaplPool.swapExactOutput(true, 4 ether, USER_1, "", PRICE_DATA);
    }

    function testSwapExactOutputCallsBackWithInputTokenAddress()
        public
        liquidityMinted
    {
        vm.expectCall(
            address(routerMock1),
            abi.encodeCall(
                routerMock1.dclexSwapCallback,
                (address(usdcMock), 1e6, "")
            )
        );
        vm.prank(address(routerMock1));
        aaplPool.swapExactOutput(true, 1 ether, USER_1, "", PRICE_DATA);

        vm.expectCall(
            address(routerMock1),
            abi.encodeCall(
                routerMock1.dclexSwapCallback,
                (address(aaplStock), 1 ether, "")
            )
        );
        vm.prank(address(routerMock1));
        aaplPool.swapExactOutput(false, 1e6, USER_1, "", PRICE_DATA);

        vm.expectCall(
            address(routerMock1),
            abi.encodeCall(
                routerMock1.dclexSwapCallback,
                (address(nvdaStock), 1 ether, "")
            )
        );
        vm.prank(address(routerMock1));
        nvdaPool.swapExactOutput(false, 1e6, USER_1, "", PRICE_DATA);
    }

    function testSwapExactOutputCallsBackWithDataPassedByCaller()
        public
        liquidityMinted
    {
        vm.expectCall(
            address(routerMock1),
            abi.encodeCall(
                routerMock1.dclexSwapCallback,
                (address(usdcMock), 1e6, hex"1234")
            )
        );
        vm.prank(address(routerMock1));
        aaplPool.swapExactOutput(true, 1 ether, USER_1, hex"1234", PRICE_DATA);

        vm.expectCall(
            address(routerMock1),
            abi.encodeCall(
                routerMock1.dclexSwapCallback,
                (address(usdcMock), 1e6, hex"ABCD")
            )
        );
        vm.prank(address(routerMock1));
        aaplPool.swapExactOutput(true, 1 ether, USER_1, hex"ABCD", PRICE_DATA);
    }

    function testSwapExactOutputRevertsIfCallerPaysInCallbackLessThanGivenAmount()
        public
        liquidityMinted
    {
        updatePrice(AAPL_PRICE_FEED_ID, 20 ether);

        routerMock1.setAmountToBePaid(0);
        vm.prank(address(routerMock1));
        vm.expectRevert(DclexPool.DclexPool__InsufficientInputAmount.selector);
        aaplPool.swapExactOutput(true, 1 ether, USER_1, "", PRICE_DATA);

        routerMock1.setAmountToBePaid(10e6);
        vm.prank(address(routerMock1));
        vm.expectRevert(DclexPool.DclexPool__InsufficientInputAmount.selector);
        aaplPool.swapExactOutput(true, 1 ether, USER_1, "", PRICE_DATA);

        routerMock1.setAmountToBePaid(20e6 - 1);
        vm.prank(address(routerMock1));
        vm.expectRevert(DclexPool.DclexPool__InsufficientInputAmount.selector);
        aaplPool.swapExactOutput(true, 1 ether, USER_1, "", PRICE_DATA);
    }

    function testSwapExactOutputDoesNotRevertIfCallerPaysInCallbackGivenAmountOrMore()
        public
        liquidityMinted
    {
        updatePrice(AAPL_PRICE_FEED_ID, 20 ether);

        routerMock1.setAmountToBePaid(20e6);
        vm.prank(address(routerMock1));
        aaplPool.swapExactOutput(true, 1 ether, USER_1, "", PRICE_DATA);

        routerMock1.setAmountToBePaid(20e6 + 1);
        vm.prank(address(routerMock1));
        aaplPool.swapExactOutput(true, 1 ether, USER_1, "", PRICE_DATA);

        routerMock1.setAmountToBePaid(30e6);
        vm.prank(address(routerMock1));
        aaplPool.swapExactOutput(true, 1 ether, USER_1, "", PRICE_DATA);
    }

    function testSwapExactOutputSendsOutputTokensBeforeCallingCallback()
        public
        liquidityMinted
    {
        DclexRouterMock.CallbackData memory data = DclexRouterMock.CallbackData(
            address(aaplStock)
        );
        uint256 outputBalanceBefore = aaplStock.balanceOf(address(this));
        vm.prank(address(routerMock1));
        aaplPool.swapExactOutput(
            true,
            1 ether,
            address(routerMock1),
            abi.encode(data),
            PRICE_DATA
        );
        uint256 balanceChangeOnCallback = routerMock1.recordedBalance() -
            outputBalanceBefore;
        assertEq(balanceChangeOnCallback, 1 ether);
    }

    function testBuySwapExactOutputTakesInputTokenAmountEqualInValueToRequestedOutput()
        public
        liquidityMinted
    {
        updatePrice(AAPL_PRICE_FEED_ID, 20 ether);

        recordBalance(address(usdcMock), address(this));
        aaplPool.swapExactOutput(
            true,
            5.05 ether,
            address(this),
            "",
            PRICE_DATA
        );
        assertBalanceDecreased(101e6);

        updatePrice(AAPL_PRICE_FEED_ID, 0.001 ether);

        recordBalance(address(usdcMock), address(this));
        aaplPool.swapExactOutput(
            true,
            0.01 ether,
            address(this),
            "",
            PRICE_DATA
        );
        assertBalanceDecreased(0.00001e6);
    }

    function testSellSwapExactOutputTakesInputTokenAmountEqualInValueToRequestedOutput()
        public
        liquidityMinted
    {
        updatePrice(AAPL_PRICE_FEED_ID, 20 ether);
        updatePrice(NVDA_PRICE_FEED_ID, 30 ether);

        recordBalance(address(nvdaStock), address(this));
        nvdaPool.swapExactOutput(false, 3, address(this), "", PRICE_DATA);
        assertBalanceDecreased(0.0000001 ether);

        recordBalance(address(aaplStock), address(this));
        aaplPool.swapExactOutput(false, 2, address(this), "", PRICE_DATA);
        assertBalanceDecreased(0.0000001 ether);

        updatePrice(NVDA_PRICE_FEED_ID, 0.0001 ether);

        recordBalance(address(nvdaStock), address(this));
        nvdaPool.swapExactOutput(false, 0.1e6, address(this), "", PRICE_DATA);
        assertBalanceDecreased(1000 ether);
    }

    function testBuySwapExactOutputReturnsFinalInputTokenAmount()
        public
        liquidityMinted
    {
        updatePrice(AAPL_PRICE_FEED_ID, 20 ether);

        uint256 result = aaplPool.swapExactOutput(
            true,
            5.05 ether,
            address(this),
            "",
            PRICE_DATA
        );
        assertEq(result, 101e6);
    }

    function testSellSwapExactOutputReturnsFinalInputTokenAmount()
        public
        liquidityMinted
    {
        updatePrice(AAPL_PRICE_FEED_ID, 20 ether);

        uint256 result = aaplPool.swapExactOutput(
            false,
            101e6,
            address(this),
            "",
            PRICE_DATA
        );
        assertEq(result, 5.05 ether);
    }

    function testBuyExactOutputRevertsIfItWouldDrainPoolOutOfStocks()
        public
        liquidityMinted
    {
        uint256 aaplPoolBalance = aaplStock.balanceOf(address(aaplPool));
        vm.expectRevert(DclexPool.DclexPool__NotEnoughPoolLiquidity.selector);
        aaplPool.swapExactOutput(
            true,
            aaplPoolBalance,
            address(this),
            "",
            PRICE_DATA
        );

        vm.expectRevert(DclexPool.DclexPool__NotEnoughPoolLiquidity.selector);
        aaplPool.swapExactOutput(
            true,
            aaplPoolBalance + 1 ether,
            address(this),
            "",
            PRICE_DATA
        );
    }

    function testSellExactOutputRevertsIfItWouldDrainPoolOutOfUsdc()
        public
        liquidityMinted
    {
        uint256 usdcPoolBalance = usdcMock.balanceOf(address(aaplPool));
        vm.expectRevert(DclexPool.DclexPool__NotEnoughPoolLiquidity.selector);
        aaplPool.swapExactOutput(
            false,
            usdcPoolBalance,
            address(this),
            "",
            PRICE_DATA
        );

        vm.expectRevert(DclexPool.DclexPool__NotEnoughPoolLiquidity.selector);
        aaplPool.swapExactOutput(
            false,
            usdcPoolBalance + 1e6,
            address(this),
            "",
            PRICE_DATA
        );
    }

    function testSellExactOutputTakesStockMultiplierIntoAccount()
        public
        liquidityMinted
    {
        recordBalance(address(aaplStock), address(this));
        aaplPool.swapExactOutput(false, 1e6, address(this), "", PRICE_DATA);
        assertBalanceDecreased(1 ether);

        applySplit("AAPL", 2, 1, AAPL_PRICE_FEED_ID, 0.5 ether);

        recordBalance(address(aaplStock), address(this));
        aaplPool.swapExactOutput(false, 1e6, address(this), "", PRICE_DATA); // 2 AAPL shares
        assertBalanceDecreased(1 ether);

        applySplit("AAPL", 1, 2, AAPL_PRICE_FEED_ID, 2 ether);

        recordBalance(address(aaplStock), address(this));
        aaplPool.swapExactOutput(false, 1e6, address(this), "", PRICE_DATA); // 0.5 AAPL shares
        assertBalanceDecreased(1 ether);

        applySplit("AAPL", 4, 5, AAPL_PRICE_FEED_ID, 1.25 ether);

        recordBalance(address(aaplStock), address(this));
        aaplPool.swapExactOutput(false, 1e6, address(this), "", PRICE_DATA); // 0.8 AAPL shares
        assertBalanceDecreased(1 ether);
    }

    function testBuyExactOutputTakesStockMultiplierIntoAccount()
        public
        liquidityMinted
    {
        recordBalance(address(usdcMock), address(this));
        aaplPool.swapExactOutput(true, 1 ether, address(this), "", PRICE_DATA);
        assertBalanceDecreased(1e6);

        applySplit("AAPL", 2, 1, AAPL_PRICE_FEED_ID, 0.5 ether);

        recordBalance(address(usdcMock), address(this));
        aaplPool.swapExactOutput(true, 1 ether, address(this), "", PRICE_DATA); // 2 AAPL shares
        assertBalanceDecreased(1e6);

        applySplit("AAPL", 1, 2, AAPL_PRICE_FEED_ID, 2 ether);

        recordBalance(address(usdcMock), address(this));
        aaplPool.swapExactOutput(true, 1 ether, address(this), "", PRICE_DATA); // 0.5 AAPL shares
        assertBalanceDecreased(1e6);

        applySplit("AAPL", 4, 5, AAPL_PRICE_FEED_ID, 1.25 ether);

        recordBalance(address(usdcMock), address(this));
        aaplPool.swapExactOutput(true, 1 ether, address(this), "", PRICE_DATA); // 0.8 AAPL shares
        assertBalanceDecreased(1e6);
    }

    function testSwapExactOutputRoundsTakenInputTokenAmountUp()
        public
        liquidityMinted
    {
        updatePrice(AAPL_PRICE_FEED_ID, 3 ether);
        uint256 inputBalanceBefore = aaplStock.balanceOf(address(this));
        aaplPool.swapExactOutput(false, 1e6, address(this), "", PRICE_DATA);
        uint256 inputBalanceAfter = aaplStock.balanceOf(address(this));
        assertEq(inputBalanceBefore - inputBalanceAfter, 333333333333333334);
    }

    function testSwapExactInputTakesRequestedTokensAmount()
        public
        liquidityMinted
    {
        uint256 inputBalanceBefore = aaplStock.balanceOf(address(this));
        aaplPool.swapExactInput(false, 1 ether, address(this), "", PRICE_DATA);
        uint256 inputBalanceAfter = aaplStock.balanceOf(address(this));
        assertEq(inputBalanceBefore - inputBalanceAfter, 1 ether);

        inputBalanceBefore = usdcMock.balanceOf(address(this));
        aaplPool.swapExactInput(true, 1, address(this), "", PRICE_DATA);
        inputBalanceAfter = usdcMock.balanceOf(address(this));
        assertEq(inputBalanceBefore - inputBalanceAfter, 1);

        inputBalanceBefore = usdcMock.balanceOf(address(this));
        nvdaPool.swapExactInput(true, 15e6, address(this), "", PRICE_DATA);
        inputBalanceAfter = usdcMock.balanceOf(address(this));
        assertEq(inputBalanceBefore - inputBalanceAfter, 15e6);

        inputBalanceBefore = nvdaStock.balanceOf(address(this));
        nvdaPool.swapExactInput(
            false,
            20.00001 ether,
            address(this),
            "",
            PRICE_DATA
        );
        inputBalanceAfter = nvdaStock.balanceOf(address(this));
        assertEq(inputBalanceBefore - inputBalanceAfter, 20.00001 ether);
    }

    function testSwapExactInputSendsOutputTokensToRecipient()
        public
        liquidityMinted
    {
        recordBalance(address(usdcMock), USER_1);
        vm.prank(address(routerMock2));
        aaplPool.swapExactInput(false, 1 ether, USER_1, "", PRICE_DATA);
        assertBalanceIncreased(1e6);

        recordBalance(address(usdcMock), USER_2);
        vm.prank(address(routerMock1));
        aaplPool.swapExactInput(false, 1 ether, USER_2, "", PRICE_DATA);
        assertBalanceIncreased(1e6);
    }

    function testSwapExactInputCallsBackIntoCaller() public liquidityMinted {
        vm.prank(address(routerMock1));
        aaplPool.swapExactInput(true, 1e6, USER_1, "", PRICE_DATA);
        assertTrue(routerMock1.dclexSwapCallbackCalled());
        assertFalse(routerMock2.dclexSwapCallbackCalled());

        routerMock1.reset();

        vm.prank(address(routerMock2));
        aaplPool.swapExactInput(true, 1e6, USER_1, "", PRICE_DATA);
        assertFalse(routerMock1.dclexSwapCallbackCalled());
        assertTrue(routerMock2.dclexSwapCallbackCalled());
    }

    function testSwapExactInputCallsBackWithInputTokenAmountToBePaid()
        public
        liquidityMinted
    {
        vm.expectCall(
            address(routerMock1),
            abi.encodeCall(
                routerMock1.dclexSwapCallback,
                (address(aaplStock), 1 ether, "")
            )
        );
        vm.prank(address(routerMock1));
        aaplPool.swapExactInput(false, 1 ether, USER_1, "", PRICE_DATA);

        vm.expectCall(
            address(routerMock1),
            abi.encodeCall(
                routerMock1.dclexSwapCallback,
                (address(usdcMock), 5e6, "")
            )
        );
        vm.prank(address(routerMock1));
        aaplPool.swapExactInput(true, 5e6, USER_1, "", PRICE_DATA);
    }

    function testSwapExactInputCallsBackWithInputTokenAddress()
        public
        liquidityMinted
    {
        vm.expectCall(
            address(routerMock1),
            abi.encodeCall(
                routerMock1.dclexSwapCallback,
                (address(usdcMock), 1e6, "")
            )
        );
        vm.prank(address(routerMock1));
        aaplPool.swapExactInput(true, 1e6, USER_1, "", PRICE_DATA);

        vm.expectCall(
            address(routerMock1),
            abi.encodeCall(
                routerMock1.dclexSwapCallback,
                (address(aaplStock), 1 ether, "")
            )
        );
        vm.prank(address(routerMock1));
        aaplPool.swapExactInput(false, 1 ether, USER_1, "", PRICE_DATA);

        vm.expectCall(
            address(routerMock1),
            abi.encodeCall(
                routerMock1.dclexSwapCallback,
                (address(nvdaStock), 1 ether, "")
            )
        );
        vm.prank(address(routerMock1));
        nvdaPool.swapExactInput(false, 1 ether, USER_1, "", PRICE_DATA);
    }

    function testSwapExactInputCallsBackWithDataPassedByCaller()
        public
        liquidityMinted
    {
        vm.expectCall(
            address(routerMock1),
            abi.encodeCall(
                routerMock1.dclexSwapCallback,
                (address(aaplStock), 1 ether, hex"1234")
            )
        );
        vm.prank(address(routerMock1));
        aaplPool.swapExactInput(false, 1 ether, USER_1, hex"1234", PRICE_DATA);

        vm.expectCall(
            address(routerMock1),
            abi.encodeCall(
                routerMock1.dclexSwapCallback,
                (address(aaplStock), 1 ether, hex"ABCD")
            )
        );
        vm.prank(address(routerMock1));
        aaplPool.swapExactInput(false, 1 ether, USER_1, hex"ABCD", PRICE_DATA);
    }

    function testSwapExactInputRevertsIfCallerPaysInCallbackLessThanGivenAmount()
        public
        liquidityMinted
    {
        routerMock1.setAmountToBePaid(0);
        vm.prank(address(routerMock1));
        vm.expectRevert(DclexPool.DclexPool__InsufficientInputAmount.selector);
        aaplPool.swapExactInput(false, 20 ether, USER_1, "", PRICE_DATA);

        routerMock1.setAmountToBePaid(10 ether);
        vm.prank(address(routerMock1));
        vm.expectRevert(DclexPool.DclexPool__InsufficientInputAmount.selector);
        aaplPool.swapExactInput(false, 20 ether, USER_1, "", PRICE_DATA);

        routerMock1.setAmountToBePaid(20 ether - 1);
        vm.prank(address(routerMock1));
        vm.expectRevert(DclexPool.DclexPool__InsufficientInputAmount.selector);
        aaplPool.swapExactInput(false, 20 ether, USER_1, "", PRICE_DATA);
    }

    function testSwapExactInputDoesNotRevertIfCallerPaysInCallbackGivenAmountOrMore()
        public
        liquidityMinted
    {
        routerMock1.setAmountToBePaid(20 ether);
        vm.prank(address(routerMock1));
        aaplPool.swapExactInput(false, 20 ether, USER_1, "", PRICE_DATA);

        routerMock1.setAmountToBePaid(20 ether + 1);
        vm.prank(address(routerMock1));
        aaplPool.swapExactInput(false, 20 ether, USER_1, "", PRICE_DATA);

        routerMock1.setAmountToBePaid(30 ether);
        vm.prank(address(routerMock1));
        aaplPool.swapExactInput(false, 20 ether, USER_1, "", PRICE_DATA);
    }

    function testSwapExactInputSendsOutputTokensBeforeCallingCallback()
        public
        liquidityMinted
    {
        DclexRouterMock.CallbackData memory data = DclexRouterMock.CallbackData(
            address(aaplStock)
        );
        uint256 outputBalanceBefore = aaplStock.balanceOf(address(this));
        vm.prank(address(routerMock1));
        aaplPool.swapExactInput(
            true,
            1e6,
            address(routerMock1),
            abi.encode(data),
            PRICE_DATA
        );
        uint256 balanceChangeOnCallback = routerMock1.recordedBalance() -
            outputBalanceBefore;
        assertEq(balanceChangeOnCallback, 1 ether);
    }

    function testBuySwapExactInputSendsOutputTokenAmountEqualInValueToSentInputTokens()
        public
        liquidityMinted
    {
        updatePrice(AAPL_PRICE_FEED_ID, 20 ether);
        updatePrice(NVDA_PRICE_FEED_ID, 30 ether);

        recordBalance(address(aaplStock), address(this));
        aaplPool.swapExactInput(true, 2, address(this), "", PRICE_DATA);
        assertBalanceIncreased(0.0000001 ether);

        recordBalance(address(nvdaStock), address(this));
        nvdaPool.swapExactInput(true, 3, address(this), "", PRICE_DATA);
        assertBalanceIncreased(0.0000001 ether);

        updatePrice(AAPL_PRICE_FEED_ID, 0.001 ether);

        recordBalance(address(aaplStock), address(this));
        aaplPool.swapExactInput(true, 1.0001e6, address(this), "", PRICE_DATA);
        assertBalanceIncreased(1000.1 ether);
    }

    function testSellSwapExactInputSendsOutputTokenAmountEqualInValueToSentInputTokens()
        public
        liquidityMinted
    {
        updatePrice(AAPL_PRICE_FEED_ID, 20 ether);
        updatePrice(NVDA_PRICE_FEED_ID, 30 ether);

        recordBalance(address(usdcMock), address(this));
        aaplPool.swapExactInput(
            false,
            5.05 ether,
            address(this),
            "",
            PRICE_DATA
        );
        assertBalanceIncreased(101e6);

        recordBalance(address(usdcMock), address(this));
        nvdaPool.swapExactInput(false, 10 ether, address(this), "", PRICE_DATA);
        assertBalanceIncreased(300e6);

        updatePrice(AAPL_PRICE_FEED_ID, 0.001 ether);

        recordBalance(address(usdcMock), address(this));
        aaplPool.swapExactInput(false, 0.1 ether, address(this), "", PRICE_DATA);
        assertBalanceIncreased(0.0001e6);
    }

    function testBuySwapExactInputReturnsFinalInputTokenAmount()
        public
        liquidityMinted
    {
        updatePrice(AAPL_PRICE_FEED_ID, 20 ether);
        uint256 result = aaplPool.swapExactInput(
            true,
            101e6,
            address(this),
            "",
            PRICE_DATA
        );
        assertEq(result, 5.05 ether);
    }

    function testSellSwapExactInputReturnsFinalInputTokenAmount()
        public
        liquidityMinted
    {
        updatePrice(AAPL_PRICE_FEED_ID, 20 ether);
        uint256 result = aaplPool.swapExactInput(
            false,
            5.05 ether,
            address(this),
            "",
            PRICE_DATA
        );
        assertEq(result, 101e6);
    }

    function testSwapExactInputRoundsGivenOutputTokenAmountDown()
        public
        liquidityMinted
    {
        updatePrice(AAPL_PRICE_FEED_ID, 3 ether);
        uint256 outputBalanceBefore = aaplStock.balanceOf(address(this));
        aaplPool.swapExactInput(true, 1e6, address(this), "", PRICE_DATA);
        uint256 outputBalanceAfter = aaplStock.balanceOf(address(this));
        assertEq(outputBalanceAfter - outputBalanceBefore, 333333333333333333);
    }

    function testSellExactInputTakesStockMultiplierIntoAccount()
        public
        liquidityMinted
    {
        recordBalance(address(usdcMock), address(this));
        aaplPool.swapExactInput(false, 1 ether, address(this), "", PRICE_DATA);
        assertBalanceIncreased(1e6);

        applySplit("AAPL", 2, 1, AAPL_PRICE_FEED_ID, 0.5 ether);

        recordBalance(address(usdcMock), address(this));
        aaplPool.swapExactInput(false, 1 ether, address(this), "", PRICE_DATA); // 2 AAPL shares
        assertBalanceIncreased(1e6);

        applySplit("AAPL", 1, 2, AAPL_PRICE_FEED_ID, 2 ether);

        recordBalance(address(usdcMock), address(this));
        aaplPool.swapExactInput(false, 1 ether, address(this), "", PRICE_DATA); // 0.5 AAPL shares
        assertBalanceIncreased(1e6);

        applySplit("AAPL", 4, 5, AAPL_PRICE_FEED_ID, 1.25 ether);

        recordBalance(address(usdcMock), address(this));
        aaplPool.swapExactInput(false, 1 ether, address(this), "", PRICE_DATA); // 0.8 AAPL shares
        assertBalanceIncreased(1e6);
    }

    function testBuyExactInputTakesStockMultiplierIntoAccount()
        public
        liquidityMinted
    {
        recordBalance(address(aaplStock), address(this));
        aaplPool.swapExactInput(true, 1e6, address(this), "", PRICE_DATA);
        assertBalanceIncreased(1 ether);

        applySplit("AAPL", 2, 1, AAPL_PRICE_FEED_ID, 0.5 ether);

        recordBalance(address(aaplStock), address(this));
        aaplPool.swapExactInput(true, 1e6, address(this), "", PRICE_DATA); // 2 AAPL shares
        assertBalanceIncreased(1 ether);

        applySplit("AAPL", 1, 2, AAPL_PRICE_FEED_ID, 2 ether);

        recordBalance(address(aaplStock), address(this));
        aaplPool.swapExactInput(true, 1e6, address(this), "", PRICE_DATA); // 0.5 AAPL shares
        assertBalanceIncreased(1 ether);

        applySplit("AAPL", 4, 5, AAPL_PRICE_FEED_ID, 1.25 ether);

        recordBalance(address(aaplStock), address(this));
        aaplPool.swapExactInput(true, 1e6, address(this), "", PRICE_DATA); // 0.8 AAPL shares
        assertBalanceIncreased(1 ether);
    }

    function testBuyExactInputRevertsIfItWouldDrainPoolOutOfStocks()
        public
        liquidityMinted
    {
        uint256 aaplPoolBalance = aaplStock.balanceOf(address(aaplPool));
        uint256 stablecoinInputToTakeAllStocks = aaplPoolBalance / 1e12;
        vm.expectRevert(DclexPool.DclexPool__NotEnoughPoolLiquidity.selector);
        aaplPool.swapExactInput(
            true,
            stablecoinInputToTakeAllStocks,
            address(this),
            "",
            PRICE_DATA
        );

        vm.expectRevert(DclexPool.DclexPool__NotEnoughPoolLiquidity.selector);
        aaplPool.swapExactInput(
            true,
            stablecoinInputToTakeAllStocks + 1e6,
            address(this),
            "",
            PRICE_DATA
        );
    }

    function testSellExactInputRevertsIfItWouldDrainPoolOutOfUsdc()
        public
        liquidityMinted
    {
        uint256 usdcPoolBalance = usdcMock.balanceOf(address(aaplPool));
        uint256 aaplInputToTakeAllUsdc = usdcPoolBalance * 1e12;
        vm.expectRevert(DclexPool.DclexPool__NotEnoughPoolLiquidity.selector);
        aaplPool.swapExactInput(
            false,
            aaplInputToTakeAllUsdc,
            address(this),
            "",
            PRICE_DATA
        );

        vm.expectRevert(DclexPool.DclexPool__NotEnoughPoolLiquidity.selector);
        aaplPool.swapExactInput(
            false,
            aaplInputToTakeAllUsdc + 1 ether,
            address(this),
            "",
            PRICE_DATA
        );
    }

    function testInitializeMintsLPTokensAmountEqualToDepositedTokensUsdValue()
        public
    {
        updatePrice(AAPL_PRICE_FEED_ID, 20 ether);
        recordBalance(address(aaplPool), address(this));
        aaplPool.initialize(1 ether, 1e6, address(this), PRICE_DATA);
        assertBalanceIncreased(21 ether);

        updatePrice(NVDA_PRICE_FEED_ID, 30 ether);
        recordBalance(address(nvdaPool), address(this));
        nvdaPool.initialize(3 ether, 20e6, address(this), PRICE_DATA);
        assertBalanceIncreased(3 * 30 ether + 20 ether);
    }

    function testInitializeMintsTokensToTheNamedRecipient() public {
        uint256 balanceBefore = aaplPool.balanceOf(USER_1);
        _allowSeed(aaplPool, USER_1);
        vm.prank(USER_1);
        aaplPool.initialize(0.5 ether, 0.5e6, USER_1, PRICE_DATA);
        uint256 balanceAfter = aaplPool.balanceOf(USER_1);
        assertEq(balanceAfter - balanceBefore, 1 ether);

        balanceBefore = nvdaPool.balanceOf(USER_2);
        _allowSeed(nvdaPool, USER_2);
        vm.prank(USER_2);
        nvdaPool.initialize(0.5 ether, 0.5e6, USER_2, PRICE_DATA);
        balanceAfter = nvdaPool.balanceOf(USER_2);
        assertEq(balanceAfter - balanceBefore, 1 ether);
    }

    function testInitializeTakesTakesPassedUsdcAmount() public {
        recordBalance(address(usdcMock), address(this));
        aaplPool.initialize(1 ether, 1, address(this), PRICE_DATA);
        assertBalanceDecreased(1);

        recordBalance(address(usdcMock), address(this));
        nvdaPool.initialize(2 ether, 5e6, address(this), PRICE_DATA);
        assertBalanceDecreased(5e6);
    }

    function testInitializeTakesPassedStocksAmount() public {
        recordBalance(address(aaplStock), address(this));
        aaplPool.initialize(1, 1e6, address(this), PRICE_DATA);
        assertBalanceDecreased(1);

        recordBalance(address(nvdaStock), address(this));
        nvdaPool.initialize(5 ether, 2e6, address(this), PRICE_DATA);
        assertBalanceDecreased(5 ether);
    }

    /// Grants the seeding role the way an operator would: the pool admin hands
    /// it out, and `initialize` revokes it again on success.
    function _allowSeed(DclexPool pool, address who) private {
        bytes32 role = pool.INITIALIZER_ROLE();
        vm.prank(POOL_ADMIN);
        pool.grantRole(role, who);
    }

    function testInitializeCannotBeCalledAgain() public {
        aaplPool.initialize(1 ether, 1e6, address(this), PRICE_DATA);
        _allowSeed(aaplPool, address(this));
        vm.expectRevert(DclexPool.DclexPool__AlreadyInitialized.selector);
        aaplPool.initialize(1 ether, 1e6, address(this), PRICE_DATA);

        nvdaPool.initialize(1 ether, 1e6, address(this), PRICE_DATA);
        _allowSeed(nvdaPool, address(this));
        vm.expectRevert(DclexPool.DclexPool__AlreadyInitialized.selector);
        nvdaPool.initialize(1 ether, 1e6, address(this), PRICE_DATA);
    }

    function testAddLiquidityRevertsWhenNotInitialized() public {
        vm.expectRevert(DclexPool.DclexPool__NotInitialized.selector);
        aaplPool.addLiquidity(1, type(uint256).max, type(uint256).max, block.timestamp);
    }

    function testAddLiquidityMintsGivenAmountOfLiquidityTokens() public {
        aaplPool.initialize(1 ether, 1e6, address(this), PRICE_DATA);

        uint256 totalBalanceBefore = aaplPool.totalSupply();
        uint256 balanceBefore = aaplPool.balanceOf(address(this));
        aaplPool.addLiquidity(1, type(uint256).max, type(uint256).max, block.timestamp);
        uint256 totalBalanceAfter = aaplPool.totalSupply();
        uint256 balanceAfter = aaplPool.balanceOf(address(this));
        assertEq(totalBalanceAfter - totalBalanceBefore, 1);
        assertEq(balanceAfter - balanceBefore, 1);

        totalBalanceBefore = aaplPool.totalSupply();
        balanceBefore = aaplPool.balanceOf(address(this));
        aaplPool.addLiquidity(5000, type(uint256).max, type(uint256).max, block.timestamp);
        totalBalanceAfter = aaplPool.totalSupply();
        balanceAfter = aaplPool.balanceOf(address(this));
        assertEq(totalBalanceAfter - totalBalanceBefore, 5000);
        assertEq(balanceAfter - balanceBefore, 5000);
    }

    function testAddLiquidityMintsTokensToCaller() public {
        aaplPool.initialize(1 ether, 1e6, address(this), PRICE_DATA);

        uint256 balanceBefore = aaplPool.balanceOf(USER_1);
        vm.prank(USER_1);
        aaplPool.addLiquidity(1, type(uint256).max, type(uint256).max, block.timestamp);
        uint256 balanceAfter = aaplPool.balanceOf(USER_1);
        assertEq(balanceAfter - balanceBefore, 1);

        balanceBefore = aaplPool.balanceOf(USER_2);
        vm.prank(USER_2);
        aaplPool.addLiquidity(1, type(uint256).max, type(uint256).max, block.timestamp);
        balanceAfter = aaplPool.balanceOf(USER_2);
        assertEq(balanceAfter - balanceBefore, 1);
    }

    function testAddLiquidityTakesStockTokensProportionallyToRequestedLiquidityTokensShare()
        public
    {
        aaplPool.initialize(50 ether, 50e6, address(this), PRICE_DATA);

        assertEq(aaplStock.balanceOf(address(aaplPool)), 50 ether);
        uint256 balanceBefore = aaplStock.balanceOf(address(this));
        aaplPool.addLiquidity(1 ether, type(uint256).max, type(uint256).max, block.timestamp); // total share requested: 1%
        uint256 stocksTaken1 = balanceBefore -
            aaplStock.balanceOf(address(this));

        aaplPool.addLiquidity(99 ether, type(uint256).max, type(uint256).max, block.timestamp);
        setPoolStockBalance(aaplPool, 50 ether);

        balanceBefore = aaplStock.balanceOf(address(this));
        aaplPool.addLiquidity(100 ether, type(uint256).max, type(uint256).max, block.timestamp); // total share requested: 50%
        uint256 stocksTaken2 = balanceBefore -
            aaplStock.balanceOf(address(this));

        setPoolStockBalance(aaplPool, 50 ether);

        assertEq(aaplStock.balanceOf(address(aaplPool)), 50 ether);
        balanceBefore = aaplStock.balanceOf(address(this));
        aaplPool.addLiquidity(240 ether, type(uint256).max, type(uint256).max, block.timestamp); // total share requested: 80%
        uint256 stocksTaken3 = balanceBefore -
            aaplStock.balanceOf(address(this));

        assertNotEq(stocksTaken1, 0);
        assertEq(stocksTaken2, 50 * stocksTaken1);
        assertEq(stocksTaken3, 80 * stocksTaken1);
    }

    function testAddLiquidityTakesStocksTokensProportionallyToStocksAmountHeldByPool()
        public
    {
        updatePrice(AAPL_PRICE_FEED_ID, 20 ether);
        aaplPool.initialize(0.05 ether, 1e6, address(this), PRICE_DATA);

        assertEq(aaplStock.balanceOf(address(aaplPool)), 0.05 ether);
        uint256 balanceBefore = aaplStock.balanceOf(address(this));
        aaplPool.addLiquidity(2 ether, type(uint256).max, type(uint256).max, block.timestamp); // total share requested: 100%
        uint256 balanceAfter = aaplStock.balanceOf(address(this));
        assertEq(balanceBefore - balanceAfter, 0.05 ether);

        assertEq(aaplStock.balanceOf(address(aaplPool)), 0.1 ether);
        balanceBefore = aaplStock.balanceOf(address(this));
        aaplPool.addLiquidity(4 ether, type(uint256).max, type(uint256).max, block.timestamp); // total share requested: 100%
        balanceAfter = aaplStock.balanceOf(address(this));
        assertEq(balanceBefore - balanceAfter, 0.1 ether);

        aaplPool.addLiquidity(16 ether, type(uint256).max, type(uint256).max, block.timestamp);

        assertEq(aaplStock.balanceOf(address(aaplPool)), 0.6 ether);
        balanceBefore = aaplStock.balanceOf(address(this));
        aaplPool.addLiquidity(24 ether, type(uint256).max, type(uint256).max, block.timestamp); // total share requested: 100%
        balanceAfter = aaplStock.balanceOf(address(this));
        assertEq(balanceBefore - balanceAfter, 0.6 ether);

        setPoolStockBalance(aaplPool, 1);

        /* TODO: fix this test
        assertEq(aaplStock.balanceOf(address(aaplPool)), 1);
        balanceBefore = aaplStock.balanceOf(address(this));
        aaplPool.addLiquidity(48, type(uint256).max, type(uint256).max, block.timestamp); // total share requested: 100%
        balanceAfter = aaplStock.balanceOf(address(this));
        assertEq(balanceBefore - balanceAfter, 1); */
    }

    function testAddLiquidityTakesUSDCTokensProportionallyToRequestedLiquidityTokensShare()
        public
    {
        aaplPool.initialize(50 ether, 50e6, address(this), PRICE_DATA);
        assertEq(aaplPool.totalSupply(), 100 ether);

        uint256 balanceBefore = usdcMock.balanceOf(address(this));
        aaplPool.addLiquidity(1 ether, type(uint256).max, type(uint256).max, block.timestamp); // total share requested: 1%
        uint256 usdcTaken1 = balanceBefore - usdcMock.balanceOf(address(this));

        aaplPool.addLiquidity(99 ether, type(uint256).max, type(uint256).max, block.timestamp);
        setPoolUSDCBalance(aaplPool, 50e6);

        balanceBefore = usdcMock.balanceOf(address(this));
        aaplPool.addLiquidity(100 ether, type(uint256).max, type(uint256).max, block.timestamp); // total share requested: 50%
        uint256 usdcTaken2 = balanceBefore - usdcMock.balanceOf(address(this));

        setPoolUSDCBalance(aaplPool, 50e6);

        balanceBefore = usdcMock.balanceOf(address(this));
        aaplPool.addLiquidity(240 ether, type(uint256).max, type(uint256).max, block.timestamp); // total share requested: 80%
        uint256 usdcTaken3 = balanceBefore - usdcMock.balanceOf(address(this));

        assertNotEq(usdcTaken1, 0);
        assertEq(usdcTaken2, 50 * usdcTaken1);
        assertEq(usdcTaken3, 80 * usdcTaken1);
    }

    function testAddLiquidityTakesUSDCTokensProportionallyToStocksAmountHeldByPool()
        public
    {
        updatePrice(AAPL_PRICE_FEED_ID, 20 ether);
        aaplPool.initialize(0.05 ether, 1e6, address(this), PRICE_DATA);

        assertEq(usdcMock.balanceOf(address(aaplPool)), 1e6);
        uint256 balanceBefore = usdcMock.balanceOf(address(this));
        aaplPool.addLiquidity(2 ether, type(uint256).max, type(uint256).max, block.timestamp); // total share requested: 100%
        uint256 balanceAfter = usdcMock.balanceOf(address(this));
        assertEq(balanceBefore - balanceAfter, 1e6);

        assertEq(usdcMock.balanceOf(address(aaplPool)), 2e6);
        balanceBefore = usdcMock.balanceOf(address(this));
        aaplPool.addLiquidity(4 ether, type(uint256).max, type(uint256).max, block.timestamp); // total share requested: 100%
        balanceAfter = usdcMock.balanceOf(address(this));
        assertEq(balanceBefore - balanceAfter, 2e6);

        aaplPool.addLiquidity(16 ether, type(uint256).max, type(uint256).max, block.timestamp);

        assertEq(usdcMock.balanceOf(address(aaplPool)), 12e6);
        balanceBefore = usdcMock.balanceOf(address(this));
        aaplPool.addLiquidity(24 ether, type(uint256).max, type(uint256).max, block.timestamp); // total share requested: 100%
        balanceAfter = usdcMock.balanceOf(address(this));
        assertEq(balanceBefore - balanceAfter, 12e6);

        setPoolUSDCBalance(aaplPool, 1);

        assertEq(usdcMock.balanceOf(address(aaplPool)), 1);
        balanceBefore = usdcMock.balanceOf(address(this));
        aaplPool.addLiquidity(48 ether, type(uint256).max, type(uint256).max, block.timestamp); // total share requested: 100%
        balanceAfter = usdcMock.balanceOf(address(this));
        assertEq(balanceBefore - balanceAfter, 1);
    }

    function testRemoveLiquidityBurnsGivenAmountOfLiquidityTokens() public {
        aaplPool.initialize(6000 ether, 6000e6, address(this), PRICE_DATA);

        uint256 totalBalanceBefore = aaplPool.totalSupply();
        uint256 balanceBefore = aaplPool.balanceOf(address(this));
        aaplPool.removeLiquidity(1, 0, 0, block.timestamp);
        uint256 totalBalanceAfter = aaplPool.totalSupply();
        uint256 balanceAfter = aaplPool.balanceOf(address(this));
        assertEq(totalBalanceBefore - totalBalanceAfter, 1);
        assertEq(balanceBefore - balanceAfter, 1);

        totalBalanceBefore = aaplPool.totalSupply();
        balanceBefore = aaplPool.balanceOf(address(this));
        aaplPool.removeLiquidity(5000, 0, 0, block.timestamp);
        totalBalanceAfter = aaplPool.totalSupply();
        balanceAfter = aaplPool.balanceOf(address(this));
        assertEq(totalBalanceBefore - totalBalanceAfter, 5000);
        assertEq(balanceBefore - balanceAfter, 5000);
    }

    function testRemoveLiquidityRevertsWhenCallerHasNotEnoughLiquidityTokens()
        public
    {
        aaplPool.initialize(100 ether, 100e6, address(this), PRICE_DATA);

        vm.expectPartialRevert(IERC20Errors.ERC20InsufficientBalance.selector);
        aaplPool.removeLiquidity(200 ether + 1, 0, 0, block.timestamp);

        vm.expectPartialRevert(IERC20Errors.ERC20InsufficientBalance.selector);
        aaplPool.removeLiquidity(201 ether, 0, 0, block.timestamp);

        aaplPool.removeLiquidity(200 ether, 0, 0, block.timestamp);
        assertEq(aaplPool.balanceOf(address(this)), 0);
    }

    function testAddLiquidityMintsTokensFromCaller() public {
        _allowSeed(aaplPool, USER_1);
        vm.prank(USER_1);
        aaplPool.initialize(1 ether, 1e6, USER_1, PRICE_DATA);
        vm.prank(USER_2);
        aaplPool.addLiquidity(1, type(uint256).max, type(uint256).max, block.timestamp);

        uint256 balanceBefore = aaplPool.balanceOf(USER_1);
        vm.prank(USER_1);
        aaplPool.removeLiquidity(1, 0, 0, block.timestamp);
        uint256 balanceAfter = aaplPool.balanceOf(USER_1);
        assertEq(balanceBefore - balanceAfter, 1);

        balanceBefore = aaplPool.balanceOf(USER_2);
        vm.prank(USER_2);
        aaplPool.removeLiquidity(1, 0, 0, block.timestamp);
        balanceAfter = aaplPool.balanceOf(USER_2);
        assertEq(balanceBefore - balanceAfter, 1);
    }

    function testRemoveLiquidityGivesStockTokensProportionallyToBurnedLiquidityTokensShare()
        public
    {
        aaplPool.initialize(100 ether, 100e6, address(this), PRICE_DATA);

        uint256 balanceBefore = aaplStock.balanceOf(address(this));
        aaplPool.removeLiquidity(2 ether, 0, 0, block.timestamp); // total share burned: 1%
        uint256 stocksReceived = aaplStock.balanceOf(address(this)) -
            balanceBefore;
        assertEq(stocksReceived, 1 ether);

        aaplPool.addLiquidity(2 ether, type(uint256).max, type(uint256).max, block.timestamp);
        setPoolStockBalance(aaplPool, 100 ether);

        balanceBefore = aaplStock.balanceOf(address(this));
        aaplPool.removeLiquidity(100 ether, 0, 0, block.timestamp); // total share burned: 50%
        stocksReceived = aaplStock.balanceOf(address(this)) - balanceBefore;
        assertEq(stocksReceived, 50 ether);

        setPoolStockBalance(aaplPool, 100 ether);

        balanceBefore = aaplStock.balanceOf(address(this));
        aaplPool.removeLiquidity(80 ether, 0, 0, block.timestamp); // total share burned: 80%
        stocksReceived = aaplStock.balanceOf(address(this)) - balanceBefore;
        assertEq(stocksReceived, 80 ether);
    }

    function testRemoveLiquidityGivesStocksTokensProportionallyToStocksAmountHeldByPool()
        public
    {
        updatePrice(AAPL_PRICE_FEED_ID, 20 ether);
        aaplPool.initialize(5 ether, 100e6, address(this), PRICE_DATA);

        assertEq(aaplStock.balanceOf(address(aaplPool)), 5 ether);
        uint256 balanceBefore = aaplStock.balanceOf(address(this));
        aaplPool.removeLiquidity(20 ether, 0, 0, block.timestamp); // total share requested: 10%
        uint256 balanceAfter = aaplStock.balanceOf(address(this));
        assertEq(balanceAfter - balanceBefore, 0.5 ether);

        assertEq(aaplStock.balanceOf(address(aaplPool)), 4.5 ether);
        balanceBefore = aaplStock.balanceOf(address(this));
        aaplPool.removeLiquidity(18 ether, 0, 0, block.timestamp); // total share requested: 10%
        balanceAfter = aaplStock.balanceOf(address(this));
        assertEq(balanceAfter - balanceBefore, 0.45 ether);

        aaplPool.removeLiquidity(2 ether, 0, 0, block.timestamp);

        assertEq(aaplStock.balanceOf(address(aaplPool)), 4 ether);
        balanceBefore = aaplStock.balanceOf(address(this));
        aaplPool.removeLiquidity(16 ether, 0, 0, block.timestamp); // total share requested: 10%
        balanceAfter = aaplStock.balanceOf(address(this));
        assertEq(balanceAfter - balanceBefore, 0.4 ether);
    }

    function testRemoveLiquidityGivesUSDCTokensProportionallyToBurnedLiquidityTokensShare()
        public
    {
        aaplPool.initialize(100 ether, 100e6, address(this), PRICE_DATA);

        assertEq(usdcMock.balanceOf(address(aaplPool)), 100e6);
        uint256 balanceBefore = usdcMock.balanceOf(address(this));
        aaplPool.removeLiquidity(4 ether, 0, 0, block.timestamp); // total share burned: 2%
        uint256 usdcReceived = usdcMock.balanceOf(address(this)) -
            balanceBefore;
        assertEq(usdcReceived, 2e6);

        setPoolUSDCBalance(aaplPool, 100e6);

        balanceBefore = usdcMock.balanceOf(address(this));
        aaplPool.removeLiquidity(98 ether, 0, 0, block.timestamp); // total share requested: 50%
        usdcReceived = usdcMock.balanceOf(address(this)) - balanceBefore;
        assertEq(usdcReceived, 50e6);

        aaplPool.addLiquidity(102 ether, type(uint256).max, type(uint256).max, block.timestamp);
        setPoolUSDCBalance(aaplPool, 100e6);

        balanceBefore = usdcMock.balanceOf(address(this));
        aaplPool.removeLiquidity(160 ether, 0, 0, block.timestamp); // total share requested: 80%
        usdcReceived = usdcMock.balanceOf(address(this)) - balanceBefore;
        assertEq(usdcReceived, 80e6);
    }

    function testRemoveLiquidityGivesUSDCTokensProportionallyToUSDCAmountHeldByPool()
        public
    {
        updatePrice(AAPL_PRICE_FEED_ID, 20 ether);
        aaplPool.initialize(5 ether, 100e6, address(this), PRICE_DATA);

        uint256 balanceBefore = usdcMock.balanceOf(address(this));
        aaplPool.removeLiquidity(20 ether, 0, 0, block.timestamp); // total share requested: 10%
        uint256 balanceAfter = usdcMock.balanceOf(address(this));
        assertEq(balanceAfter - balanceBefore, 10e6);

        assertEq(usdcMock.balanceOf(address(aaplPool)), 90e6);
        balanceBefore = usdcMock.balanceOf(address(this));
        aaplPool.removeLiquidity(18 ether, 0, 0, block.timestamp); // total share requested: 10%
        balanceAfter = usdcMock.balanceOf(address(this));
        assertEq(balanceAfter - balanceBefore, 9e6);

        aaplPool.removeLiquidity(2 ether, 0, 0, block.timestamp);
        setPoolUSDCBalance(aaplPool, 80e6);

        balanceBefore = usdcMock.balanceOf(address(this));
        aaplPool.removeLiquidity(16 ether, 0, 0, block.timestamp); // total share requested: 10%
        balanceAfter = usdcMock.balanceOf(address(this));
        assertEq(balanceAfter - balanceBefore, 8e6);
    }

    function testLPTokensCannotBeTransferredToNonDclexVerifiedContracts()
        public
    {
        aaplPool.initialize(1000 ether, 1000e6, address(this), PRICE_DATA);
        address nonVerifiedContract = address(new USDCMock("", ""));

        vm.expectRevert(InvalidDID.selector);
        aaplPool.transfer(nonVerifiedContract, 1);

        aaplPool.approve(address(this), 1);
        vm.expectRevert(InvalidDID.selector);
        aaplPool.transferFrom(address(this), nonVerifiedContract, 1);
    }

    function testLPTokensCannotBeTransferredToBlockedContracts() public {
        aaplPool.initialize(1000 ether, 1000e6, address(this), PRICE_DATA);

        address blockedAddress = address(new USDCMock("", ""));
        vm.prank(ADMIN);
        digitalIdentity.mintAdmin(blockedAddress, 0, bytes32(0));
        uint256[] memory ids = new uint256[](1);
        ids[0] = digitalIdentity.getId(blockedAddress);
        uint256[] memory valids = new uint256[](1);
        valids[0] = 2;
        vm.prank(ADMIN);
        digitalIdentity.setValids(ids, valids);

        vm.expectRevert(InvalidDID.selector);
        aaplPool.transfer(blockedAddress, 1);

        aaplPool.approve(address(this), 1);
        vm.expectRevert(InvalidDID.selector);
        aaplPool.transferFrom(address(this), blockedAddress, 1);
    }

    function testLPTokenCanBeTransferredToDclexVerifiedContracts() public {
        aaplPool.initialize(1000 ether, 1000e6, address(this), PRICE_DATA);

        address verifiedAddress = address(new USDCMock("", ""));
        vm.prank(ADMIN);
        digitalIdentity.mintAdmin(verifiedAddress, 0, bytes32(0));
        aaplPool.transfer(verifiedAddress, 1);

        aaplPool.approve(address(this), 1);
        aaplPool.transferFrom(address(this), verifiedAddress, 1);
    }

    function testLPTokensCannotBeTransferredToNonDclexVerifiedAccounts()
        public
    {
        aaplPool.initialize(1000 ether, 1000e6, address(this), PRICE_DATA);
        address nonVerifiedAddress = makeAddr("non-verified");

        vm.expectRevert(InvalidDID.selector);
        aaplPool.transfer(nonVerifiedAddress, 1);

        aaplPool.approve(address(this), 1);
        vm.expectRevert(InvalidDID.selector);
        aaplPool.transferFrom(address(this), nonVerifiedAddress, 1);
    }

    function testLPTokensCannotBeTransferredToBlockedAccounts() public {
        aaplPool.initialize(1000 ether, 1000e6, address(this), PRICE_DATA);

        address blockedAddress = makeAddr("blocked");
        vm.prank(ADMIN);
        digitalIdentity.mintAdmin(blockedAddress, 0, bytes32(0));
        uint256[] memory ids = new uint256[](1);
        ids[0] = digitalIdentity.getId(blockedAddress);
        uint256[] memory valids = new uint256[](1);
        valids[0] = 2;
        vm.prank(ADMIN);
        digitalIdentity.setValids(ids, valids);

        vm.expectRevert(InvalidDID.selector);
        aaplPool.transfer(blockedAddress, 1);

        aaplPool.approve(address(this), 1);
        vm.expectRevert(InvalidDID.selector);
        aaplPool.transferFrom(address(this), blockedAddress, 1);
    }

    function testLPTokenCanBeTransferredToDclexVerifiedAccounts() public {
        aaplPool.initialize(1000 ether, 1000e6, address(this), PRICE_DATA);

        address verifiedAddress = makeAddr("verified");
        vm.prank(ADMIN);
        digitalIdentity.mintAdmin(verifiedAddress, 0, bytes32(0));
        aaplPool.transfer(verifiedAddress, 1);

        aaplPool.approve(address(this), 1);
        aaplPool.transferFrom(address(this), verifiedAddress, 1);
    }

    function testGetFeeCurveReturnsZeroByDefault() public view {
        (uint256 a, uint256 b) = aaplPool.getFeeCurve();
        assertEq(a, 0);
        assertEq(b, 0);
    }

    function testGetFeeCurveReturnsSetValues() public
        feeCurve(0.03 ether, 0.001 ether)
    {
        (uint256 a, uint256 b) = aaplPool.getFeeCurve();
        // feeCurveA = sensitivity / 4 = 0.001 / 4 = 0.00025
        assertEq(a, 0.00025 ether);
        // feeCurveB = baseFeeRate - sensitivity = 0.03 - 0.001 = 0.029
        assertEq(b, 0.029 ether);
    }

    // Removed: testGetFeeCurveUpdatesAfterSubsequentSet — fee curve is
    // now immutable post-construction (issue #311).

    function testSwapExactOutputFeesDoNotChangeOutputAmount()
        public
        feeCurve(0.03 ether, 0.001 ether)
        liquidityMinted
    {

        recordBalance(address(aaplStock), address(this));
        aaplPool.swapExactOutput(true, 1 ether, address(this), "", PRICE_DATA);
        assertBalanceIncreasedApprox(1 ether);

        recordBalance(address(usdcMock), address(this));
        aaplPool.swapExactOutput(false, 1e6, address(this), "", PRICE_DATA);
        assertBalanceIncreasedApprox(1e6);
    }

    function testSwapExactOutputFeeIsProportionalToNetSwapAmount()
        public
        feeCurve(0.03 ether, 0.001 ether)
        liquidityMinted
    {

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.5 ether);
        recordBalance(address(usdcMock), address(this));
        aaplPool.swapExactOutput(true, 1 ether, address(this), "", PRICE_DATA);
        assertBalanceDecreasedApprox(1030928);

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.5 ether);
        recordBalance(address(aaplStock), address(this));
        aaplPool.swapExactOutput(false, 1e6, address(this), "", PRICE_DATA);
        assertBalanceDecreasedApprox(1030927835051546392);

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.5 ether);
        recordBalance(address(usdcMock), address(this));
        aaplPool.swapExactOutput(true, 5 ether, address(this), "", PRICE_DATA);
        assertBalanceDecreasedApprox(5.15e6);

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.5 ether);
        recordBalance(address(aaplStock), address(this));
        aaplPool.swapExactOutput(false, 5e6, address(this), "", PRICE_DATA);
        assertBalanceDecreasedApprox(5.15 ether);

        updatePrice(AAPL_PRICE_FEED_ID, 20 ether);

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.5 ether);
        recordBalance(address(usdcMock), address(this));
        aaplPool.swapExactOutput(true, 5 ether, address(this), "", PRICE_DATA);
        assertBalanceDecreasedApprox(103e6);

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.5 ether);
        recordBalance(address(aaplStock), address(this));
        aaplPool.swapExactOutput(false, 100e6, address(this), "", PRICE_DATA);
        assertBalanceDecreasedApprox(5.15 ether);
    }

    function testSwapExactOutputFeeIsProportionalToFeeRate()
        public
        feeCurve(0.03 ether, 0.001 ether)
        liquidityMinted
    {

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.5 ether);
        recordBalance(address(usdcMock), address(this));
        aaplPool.swapExactOutput(true, 1 ether, address(this), "", PRICE_DATA);
        assertBalanceDecreasedApprox(1030928);

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.5 ether);
        recordBalance(address(aaplStock), address(this));
        aaplPool.swapExactOutput(false, 1e6, address(this), "", PRICE_DATA);
        assertBalanceDecreasedApprox(1030927835051546392);
        _redeployAaplWithLiquidity(0.05 ether, 0.001 ether);

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.5 ether);
        recordBalance(address(usdcMock), address(this));
        aaplPool.swapExactOutput(true, 1 ether, address(this), "", PRICE_DATA);
        assertBalanceDecreasedApprox(1052632);

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.5 ether);
        recordBalance(address(aaplStock), address(this));
        aaplPool.swapExactOutput(false, 1e6, address(this), "", PRICE_DATA);
        assertBalanceDecreasedApprox(1052631578947368422);
        _redeployAaplWithLiquidity(0, 0);

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.5 ether);
        recordBalance(address(usdcMock), address(this));
        aaplPool.swapExactOutput(true, 1 ether, address(this), "", PRICE_DATA);
        assertBalanceDecreasedApprox(1e6);

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.5 ether);
        recordBalance(address(aaplStock), address(this));
        aaplPool.swapExactOutput(false, 1e6, address(this), "", PRICE_DATA);
        assertBalanceDecreasedApprox(1 ether);
    }

    function testSwapExactInputFeesDoNotChangeInputAmount()
        public
        feeCurve(0.03 ether, 0.001 ether)
        liquidityMinted
    {

        recordBalance(address(aaplStock), address(this));
        aaplPool.swapExactInput(false, 1 ether, address(this), "", PRICE_DATA);
        assertBalanceDecreasedApprox(1 ether);

        recordBalance(address(usdcMock), address(this));
        aaplPool.swapExactInput(true, 1e6, address(this), "", PRICE_DATA);
        assertBalanceDecreasedApprox(1e6);
    }

    function testSwapExactInputFeeIsProportionalToGrossSwapAmount()
        public
        feeCurve(0.03 ether, 0.001 ether)
        liquidityMinted
    {

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.5 ether);
        recordBalance(address(usdcMock), address(this));
        aaplPool.swapExactInput(false, 1 ether, address(this), "", PRICE_DATA);
        assertBalanceIncreasedApprox(0.97e6);

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.5 ether);
        recordBalance(address(aaplStock), address(this));
        aaplPool.swapExactInput(true, 1e6, address(this), "", PRICE_DATA);
        assertBalanceIncreasedApprox(0.97 ether);
        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.5 ether);
        recordBalance(address(usdcMock), address(this));
        aaplPool.swapExactInput(false, 5 ether, address(this), "", PRICE_DATA);
        assertBalanceIncreasedApprox(4.85e6);
        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.5 ether);
        recordBalance(address(aaplStock), address(this));
        aaplPool.swapExactInput(true, 5e6, address(this), "", PRICE_DATA);
        assertBalanceIncreasedApprox(4.85 ether);

        updatePrice(AAPL_PRICE_FEED_ID, 20 ether);

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.5 ether);
        recordBalance(address(usdcMock), address(this));
        aaplPool.swapExactInput(false, 5 ether, address(this), "", PRICE_DATA);
        assertBalanceIncreasedApprox(97e6);

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.5 ether);
        recordBalance(address(aaplStock), address(this));
        aaplPool.swapExactInput(true, 100e6, address(this), "", PRICE_DATA);
        assertBalanceIncreasedApprox(4.85 ether);
    }

    function testSwapExactInputFeeIsProportionalToFeeRate()
        public
        feeCurve(0.03 ether, 0.001 ether)
        liquidityMinted
    {

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.5 ether);
        recordBalance(address(usdcMock), address(this));
        aaplPool.swapExactInput(false, 1 ether, address(this), "", PRICE_DATA);
        assertBalanceIncreasedApprox(0.97e6);

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.5 ether);
        recordBalance(address(aaplStock), address(this));
        aaplPool.swapExactInput(true, 1e6, address(this), "", PRICE_DATA);
        assertBalanceIncreasedApprox(0.97 ether);
        _redeployAaplWithLiquidity(0.05 ether, 0.001 ether);

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.5 ether);
        recordBalance(address(usdcMock), address(this));
        aaplPool.swapExactInput(false, 1 ether, address(this), "", PRICE_DATA);
        assertBalanceIncreasedApprox(0.95e6);

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.5 ether);
        recordBalance(address(aaplStock), address(this));
        aaplPool.swapExactInput(true, 1e6, address(this), "", PRICE_DATA);
        assertBalanceIncreasedApprox(0.95 ether);
        _redeployAaplWithLiquidity(0, 0);

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.5 ether);
        recordBalance(address(usdcMock), address(this));
        aaplPool.swapExactInput(false, 1 ether, address(this), "", PRICE_DATA);
        assertBalanceIncreasedApprox(1e6);

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.5 ether);
        recordBalance(address(aaplStock), address(this));
        aaplPool.swapExactInput(true, 1e6, address(this), "", PRICE_DATA);
        assertBalanceIncreasedApprox(1 ether);
    }

    function testFeeRateisBaseFeeRateWhenPoolIsBalancedInValue()
        public
        feeCurve(0.03 ether, 0.001 ether)
        liquidityMinted
    {

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.5 ether);
        assertStockToUSDCExactInputFeeRate(aaplPool, 0.03 ether);

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.5 ether);
        assertStockToUSDCExactOutputFeeRate(aaplPool, 0.03 ether);

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.5 ether);
        assertUSDCToStockExactInputFeeRate(aaplPool, 0.03 ether);

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.5 ether);
        assertUSDCToStockExactOutputFeeRate(aaplPool, 0.03 ether);
    }

    function testStockToUSDCSwapExactInputHigherSensitivityCauseQuickerFeeRateRaise()
        public
        liquidityMinted
    {
        uint256 baseFeeRate = 0.05 ether;
        uint256 poolProportion = 0.75 ether;

        _redeployAaplWithLiquidity(baseFeeRate, 0.0000000001 ether);
        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, poolProportion);
        assertStockToUSDCExactInputFeeRate(aaplPool, baseFeeRate);

        _redeployAaplWithLiquidity(baseFeeRate, 0.001 ether);
        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, poolProportion);
        assertStockToUSDCExactInputFeeRate(aaplPool, 0.053 ether);

        _redeployAaplWithLiquidity(baseFeeRate, 0.005 ether);
        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, poolProportion);
        assertStockToUSDCExactInputFeeRate(aaplPool, 0.065 ether);

        _redeployAaplWithLiquidity(baseFeeRate, 0.05 ether);
        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, poolProportion);
        assertStockToUSDCExactInputFeeRate(aaplPool, 0.2 ether);
    }

    function testStockToUSDCSwapExactOutputHigherSensitivityCauseQuickerFeeRateRaise()
        public
        liquidityMinted
    {
        uint256 baseFeeRate = 0.05 ether;
        uint256 poolProportion = 0.75 ether;

        _redeployAaplWithLiquidity(baseFeeRate, 0.0000000001 ether);
        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, poolProportion);
        assertStockToUSDCExactOutputFeeRate(aaplPool, baseFeeRate);

        _redeployAaplWithLiquidity(baseFeeRate, 0.001 ether);
        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, poolProportion);
        assertStockToUSDCExactOutputFeeRate(aaplPool, 0.053 ether);

        _redeployAaplWithLiquidity(baseFeeRate, 0.005 ether);
        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, poolProportion);
        assertStockToUSDCExactOutputFeeRate(aaplPool, 0.065 ether);

        _redeployAaplWithLiquidity(baseFeeRate, 0.05 ether);
        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, poolProportion);
        assertStockToUSDCExactOutputFeeRate(aaplPool, 0.2 ether);
    }

    function testUSDCToStockSwapExactInputHigherSensitivityCauseQuickerFeeRateRaise()
        public
        liquidityMinted
    {
        uint256 baseFeeRate = 0.05 ether;
        uint256 poolProportion = 0.25 ether;

        _redeployAaplWithLiquidity(baseFeeRate, 0.0000000001 ether);
        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, poolProportion);
        assertUSDCToStockExactInputFeeRate(aaplPool, baseFeeRate);

        _redeployAaplWithLiquidity(baseFeeRate, 0.001 ether);
        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, poolProportion);
        assertUSDCToStockExactInputFeeRate(aaplPool, 0.053 ether);

        _redeployAaplWithLiquidity(baseFeeRate, 0.005 ether);
        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, poolProportion);
        assertUSDCToStockExactInputFeeRate(aaplPool, 0.065 ether);

        _redeployAaplWithLiquidity(baseFeeRate, 0.05 ether);
        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, poolProportion);
        assertUSDCToStockExactInputFeeRate(aaplPool, 0.2 ether);
    }

    function testUSDCToStockSwapExactOutputHigherSensitivityCauseQuickerFeeRateRaise()
        public
        liquidityMinted
    {
        uint256 baseFeeRate = 0.05 ether;
        uint256 poolProportion = 0.25 ether;

        _redeployAaplWithLiquidity(baseFeeRate, 0.0000000001 ether);
        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, poolProportion);
        assertUSDCToStockExactOutputFeeRate(aaplPool, baseFeeRate);

        _redeployAaplWithLiquidity(baseFeeRate, 0.001 ether);
        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, poolProportion);
        assertUSDCToStockExactOutputFeeRate(aaplPool, 0.053 ether);

        _redeployAaplWithLiquidity(baseFeeRate, 0.005 ether);
        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, poolProportion);
        assertUSDCToStockExactOutputFeeRate(aaplPool, 0.065 ether);

        _redeployAaplWithLiquidity(baseFeeRate, 0.05 ether);
        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, poolProportion);
        assertUSDCToStockExactOutputFeeRate(aaplPool, 0.2 ether);
    }

    function testUSDCToStockFeeRateIsGettingLowerWithIncreasingStockProportionInPool()
        public
        feeCurve(0.016 ether, 0.016 ether)
        liquidityMinted
    {

        // TODO: sell fee rate cannot be more than 100%
        //setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.05 ether);
        //assertUSDCToStockExactInputFeeRate(aaplPool, 1.6 ether);

        //setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.05 ether);
        //assertUSDCToStockExactOutputFeeRate(aaplPool, 1.6 ether);

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.1 ether);
        assertUSDCToStockExactInputFeeRate(aaplPool, 0.4 ether);

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.1 ether);
        assertUSDCToStockExactOutputFeeRate(aaplPool, 0.4 ether);

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.2 ether);
        assertUSDCToStockExactInputFeeRate(aaplPool, 0.1 ether);

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.2 ether);
        assertUSDCToStockExactOutputFeeRate(aaplPool, 0.1 ether);

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.4 ether);
        assertUSDCToStockExactInputFeeRate(aaplPool, 0.025 ether);

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.4 ether);
        assertUSDCToStockExactOutputFeeRate(aaplPool, 0.025 ether);

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.5 ether);
        assertUSDCToStockExactInputFeeRate(aaplPool, 0.016 ether);

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.5 ether);
        assertUSDCToStockExactOutputFeeRate(aaplPool, 0.016 ether);

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.8 ether);
        assertUSDCToStockExactInputFeeRate(aaplPool, 0.00625 ether);

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.8 ether);
        assertUSDCToStockExactOutputFeeRate(aaplPool, 0.00625 ether);

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 1 ether);
        assertUSDCToStockExactInputFeeRate(aaplPool, 0.004 ether);

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 1 ether);
        assertUSDCToStockExactOutputFeeRate(aaplPool, 0.004 ether);
    }

    function testStockToUSDCFeeRateIsGettingHigherWithIncreasingStockProportionInPool()
        public
        feeCurve(0.016 ether, 0.016 ether)
        liquidityMinted
    {

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.2 ether);
        assertStockToUSDCExactInputFeeRate(aaplPool, 0.00625 ether);

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.2 ether);
        assertStockToUSDCExactOutputFeeRate(aaplPool, 0.00625 ether);

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.5 ether);
        assertStockToUSDCExactInputFeeRate(aaplPool, 0.016 ether);

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.5 ether);
        assertStockToUSDCExactOutputFeeRate(aaplPool, 0.016 ether);

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.6 ether);
        assertStockToUSDCExactInputFeeRate(aaplPool, 0.025 ether);

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.6 ether);
        assertStockToUSDCExactOutputFeeRate(aaplPool, 0.025 ether);

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.8 ether);
        assertStockToUSDCExactInputFeeRate(aaplPool, 0.1 ether);

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.8 ether);
        assertStockToUSDCExactOutputFeeRate(aaplPool, 0.1 ether);

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.9 ether);
        assertStockToUSDCExactInputFeeRate(aaplPool, 0.4 ether);

        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.9 ether);
        assertStockToUSDCExactOutputFeeRate(aaplPool, 0.4 ether);

        // TODO: fee rate cannot be more than 100%
        //setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.95 ether);
        //assertStockToUSDCExactInputFeeRate(aaplPool, 1.6 ether);

        //setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.95 ether);
        //assertStockToUSDCExactOutputFeeRate(aaplPool, 1.6 ether);
    }

    function testStockToUSDCSwapExactInputTheMoreUnbalancedPoolBecomesTheHigherFee()
        public
        feeCurve(0.03 ether, 0.01 ether)
        liquidityMinted
    {

        uint256 sellProportionOfPoolStocks = 0.5 ether;
        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.5 ether);
        uint256 swapSizeInStocks = (sellProportionOfPoolStocks *
            aaplStock.balanceOf(address(aaplPool))) / 1e18;
        recordBalance(address(usdcMock), address(this));
        aaplPool.swapExactInput(
            false,
            swapSizeInStocks,
            address(this),
            "",
            PRICE_DATA
        );
        assertOutputFeeRate(
            0.04 ether,
            uint256(getBalanceChange()),
            swapSizeInStocks / 1e12
        );

        sellProportionOfPoolStocks = 0.6 ether;
        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.5 ether);
        swapSizeInStocks =
            (sellProportionOfPoolStocks *
                aaplStock.balanceOf(address(aaplPool))) /
            1e18;
        recordBalance(address(usdcMock), address(this));
        aaplPool.swapExactInput(
            false,
            swapSizeInStocks,
            address(this),
            "",
            PRICE_DATA
        );
        assertOutputFeeRate(
            0.045 ether,
            uint256(getBalanceChange()),
            swapSizeInStocks / 1e12
        );

        sellProportionOfPoolStocks = 0.75 ether;
        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.5 ether);
        swapSizeInStocks =
            (sellProportionOfPoolStocks *
                aaplStock.balanceOf(address(aaplPool))) /
            1e18;
        recordBalance(address(usdcMock), address(this));
        aaplPool.swapExactInput(
            false,
            swapSizeInStocks,
            address(this),
            "",
            PRICE_DATA
        );
        assertOutputFeeRate(
            0.06 ether,
            uint256(getBalanceChange()),
            swapSizeInStocks / 1e12
        );
    }

    function testStockToUSDCSwapExactOutputTheMoreUnbalancedPoolBecomesTheHigherFee()
        public
        feeCurve(0.03 ether, 0.01 ether)
        liquidityMinted
    {

        uint256 sellProportionOfPoolStocks = 0.5 ether;
        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.5 ether);
        uint256 swapSizeInStocks = (sellProportionOfPoolStocks *
            aaplStock.balanceOf(address(aaplPool))) / 1e18;
        recordBalance(address(aaplStock), address(this));
        aaplPool.swapExactOutput(
            false,
            swapSizeInStocks / 1e12,
            address(this),
            "",
            PRICE_DATA
        );
        assertInputFeeRateExact(
            0.040890651689850296 ether,
            uint256(-getBalanceChange()),
            swapSizeInStocks
        );

        sellProportionOfPoolStocks = 0.6 ether;
        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.5 ether);
        swapSizeInStocks =
            (sellProportionOfPoolStocks *
                aaplStock.balanceOf(address(aaplPool))) /
            1e18;
        recordBalance(address(aaplStock), address(this));
        aaplPool.swapExactOutput(
            false,
            swapSizeInStocks / 1e12,
            address(this),
            "",
            PRICE_DATA
        );
        assertInputFeeRateExact(
            0.046997023835885574 ether,
            uint256(-getBalanceChange()),
            swapSizeInStocks
        );

        sellProportionOfPoolStocks = 0.75 ether;
        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.5 ether);
        swapSizeInStocks =
            (sellProportionOfPoolStocks *
                aaplStock.balanceOf(address(aaplPool))) /
            1e18;
        recordBalance(address(aaplStock), address(this));
        aaplPool.swapExactOutput(
            false,
            swapSizeInStocks / 1e12,
            address(this),
            "",
            PRICE_DATA
        );
        assertInputFeeRateExact(
            0.072176700168747318 ether,
            uint256(-getBalanceChange()),
            swapSizeInStocks
        );
    }

    function testUSDCToStockSwapExactInputTheMoreUnbalancedPoolBecomesTheHigherFee()
        public
        feeCurve(0.03 ether, 0.01 ether)
        liquidityMinted
    {

        uint256 buyProportionOfPoolStocks = 0.5 ether;
        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.5 ether);
        uint256 swapSizeInStocks = (buyProportionOfPoolStocks *
            aaplStock.balanceOf(address(aaplPool))) / 1e18;
        recordBalance(address(aaplStock), address(this));
        aaplPool.swapExactInput(
            true,
            swapSizeInStocks / 1e12,
            address(this),
            "",
            PRICE_DATA
        );
        assertOutputFeeRate(
            0.039230769230769230 ether,
            uint256(getBalanceChange()),
            swapSizeInStocks
        );

        buyProportionOfPoolStocks = 0.6 ether;
        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.5 ether);
        swapSizeInStocks =
            (buyProportionOfPoolStocks *
                aaplStock.balanceOf(address(aaplPool))) /
            1e18;
        recordBalance(address(aaplStock), address(this));
        aaplPool.swapExactInput(
            true,
            swapSizeInStocks / 1e12,
            address(this),
            "",
            PRICE_DATA
        );
        assertOutputFeeRate(
            0.043419203747072599 ether,
            uint256(getBalanceChange()),
            swapSizeInStocks
        );

        buyProportionOfPoolStocks = 0.75 ether;
        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.5 ether);
        swapSizeInStocks =
            (buyProportionOfPoolStocks *
                aaplStock.balanceOf(address(aaplPool))) /
            1e18;
        recordBalance(address(aaplStock), address(this));
        aaplPool.swapExactInput(
            true,
            swapSizeInStocks / 1e12,
            address(this),
            "",
            PRICE_DATA
        );
        assertOutputFeeRate(
            0.053898305084745762 ether,
            uint256(getBalanceChange()),
            swapSizeInStocks
        );
    }

    function testUSDCToStockSwapExactOutputTheMoreUnbalancedPoolBecomesTheHigherFee()
        public
        feeCurve(0.03 ether, 0.01 ether)
        liquidityMinted
    {

        uint256 buyProportionOfPoolStocks = 0.5 ether;
        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.5 ether);
        uint256 swapSize = (buyProportionOfPoolStocks *
            aaplStock.balanceOf(address(aaplPool))) / 1e18;
        recordBalance(address(usdcMock), address(this));
        aaplPool.swapExactOutput(true, swapSize, address(this), "", PRICE_DATA);
        assertInputFeeRate(
            0.04 ether,
            uint256(-getBalanceChange() * 1e12),
            swapSize
        );

        buyProportionOfPoolStocks = 0.6 ether;
        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.5 ether);
        swapSize =
            (buyProportionOfPoolStocks *
                aaplStock.balanceOf(address(aaplPool))) /
            1e18;
        recordBalance(address(usdcMock), address(this));
        aaplPool.swapExactOutput(true, swapSize, address(this), "", PRICE_DATA);
        assertInputFeeRate(
            0.045 ether,
            uint256(-getBalanceChange() * 1e12),
            swapSize
        );

        buyProportionOfPoolStocks = 0.75 ether;
        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.5 ether);
        swapSize =
            (buyProportionOfPoolStocks *
                aaplStock.balanceOf(address(aaplPool))) /
            1e18;
        recordBalance(address(usdcMock), address(this));
        aaplPool.swapExactOutput(true, swapSize, address(this), "", PRICE_DATA);
        assertInputFeeRate(
            0.06 ether,
            uint256(-getBalanceChange() * 1e12),
            swapSize
        );
    }

    function testSellExactInputUsdcProtocolFeeIsProportionalToProtocolFeeRate()
        public
        feeCurveAndProtocolFee(0.1 ether, 0, 0.1 ether)
        nvdaFeeCurveAndProtocolFee(0.1 ether, 0, 0.15 ether)
        liquidityMinted
    {
        (uint256 aaplFees, uint256 usdcFees) = aaplPool.collectedProtocolFees();
        assertEq(usdcFees, 0);
        assertEq(aaplFees, 0);

        aaplPool.swapExactInput(false, 1 ether, address(this), "", PRICE_DATA); // 0.01 USDC fee
        (aaplFees, usdcFees) = aaplPool.collectedProtocolFees();
        assertEq(usdcFees, 0.01 ether);
        assertEq(aaplFees, 0);

        nvdaPool.swapExactInput(false, 1 ether, address(this), "", PRICE_DATA); // 0.015 USDC fee
        (uint256 nvdaFees, uint256 nvdaUsdcFees) = nvdaPool.collectedProtocolFees();
        assertEq(nvdaUsdcFees, 0.015 ether);
        assertEq(nvdaFees, 0);

        nvdaPool.swapExactInput(false, 1 ether, address(this), "", PRICE_DATA);
        (nvdaFees, nvdaUsdcFees) = nvdaPool.collectedProtocolFees();
        assertEq(nvdaUsdcFees, 0.015 ether + 0.015 ether);
        assertEq(nvdaFees, 0);
    }

    // Each fee curve now requires a fresh pool deploy (immutable
    // feeCurve), so what was one test with accumulated fees becomes
    // three independent tests, one per (curve, swap amount) tuple. The
    // protocol fee charged still equals swap_fee × protocol_rate; that
    // invariant is what's being tested.
    function testSellExactInputUsdcProtocolFeeIsProportionalToSwapFee_005Fee_1ether()
        public
        feeCurveAndProtocolFee(0.05 ether, 0, 0.1 ether)
        liquidityMinted
    {
        aaplPool.swapExactInput(false, 1 ether, address(this), "", PRICE_DATA); // 0.05 USDC fee
        (uint256 aaplFees, uint256 usdcFees) = aaplPool.collectedProtocolFees();
        assertEq(usdcFees, 0.005 ether);
        assertEq(aaplFees, 0);
    }

    function testSellExactInputUsdcProtocolFeeIsProportionalToSwapFee_008Fee_1ether()
        public
        feeCurveAndProtocolFee(0.08 ether, 0, 0.1 ether)
        liquidityMinted
    {
        aaplPool.swapExactInput(false, 1 ether, address(this), "", PRICE_DATA); // 0.08 USDC fee
        (uint256 aaplFees, uint256 usdcFees) = aaplPool.collectedProtocolFees();
        assertEq(usdcFees, 0.008 ether);
        assertEq(aaplFees, 0);
    }

    function testSellExactInputUsdcProtocolFeeIsProportionalToSwapFee_005Fee_2ether()
        public
        feeCurveAndProtocolFee(0.05 ether, 0, 0.1 ether)
        liquidityMinted
    {
        aaplPool.swapExactInput(false, 2 ether, address(this), "", PRICE_DATA); // 0.1 USDC fee
        (uint256 aaplFees, uint256 usdcFees) = aaplPool.collectedProtocolFees();
        assertEq(usdcFees, 0.01 ether);
        assertEq(aaplFees, 0);
    }

    function testBuyExactInputUsdcProtocolFeeIsProportionalToProtocolFeeRate()
        public
        feeCurveAndProtocolFee(0.1 ether, 0, 0.1 ether)
        nvdaFeeCurveAndProtocolFee(0.1 ether, 0, 0.15 ether)
        liquidityMinted
    {
        (uint256 aaplFees, uint256 usdcFees) = aaplPool.collectedProtocolFees();
        assertEq(usdcFees, 0);
        assertEq(aaplFees, 0);

        aaplPool.swapExactInput(true, 1e6, address(this), "", PRICE_DATA); // 0.01 AAPL fee
        (aaplFees, usdcFees) = aaplPool.collectedProtocolFees();
        assertEq(usdcFees, 0);
        assertEq(aaplFees, 0.01 ether);

        nvdaPool.swapExactInput(true, 1e6, address(this), "", PRICE_DATA); // 0.015 NVDA fee
        (uint256 nvdaFees, uint256 nvdaUsdcFees) = nvdaPool.collectedProtocolFees();
        assertEq(nvdaUsdcFees, 0);
        assertEq(nvdaFees, 0.015 ether);

        nvdaPool.swapExactInput(true, 1e6, address(this), "", PRICE_DATA);
        (nvdaFees, nvdaUsdcFees) = nvdaPool.collectedProtocolFees();
        assertEq(nvdaUsdcFees, 0);
        assertEq(nvdaFees, 0.015 ether + 0.015 ether);
    }

    function testBuyExactInputCollectedUsdcProtocolFeeIsProportionalToSwapFee_005Fee_1e6()
        public
        feeCurveAndProtocolFee(0.05 ether, 0, 0.1 ether)
        liquidityMinted
    {
        aaplPool.swapExactInput(true, 1e6, address(this), "", PRICE_DATA); // 0.05 AAPL fee
        (uint256 aaplFees, uint256 usdcFees) = aaplPool.collectedProtocolFees();
        assertEq(usdcFees, 0);
        assertEq(aaplFees, 0.005 ether);
    }

    function testBuyExactInputCollectedUsdcProtocolFeeIsProportionalToSwapFee_008Fee_1e6()
        public
        feeCurveAndProtocolFee(0.08 ether, 0, 0.1 ether)
        liquidityMinted
    {
        aaplPool.swapExactInput(true, 1e6, address(this), "", PRICE_DATA); // 0.08 AAPL fee
        (uint256 aaplFees, uint256 usdcFees) = aaplPool.collectedProtocolFees();
        assertEq(usdcFees, 0);
        assertEq(aaplFees, 0.008 ether);
    }

    function testBuyExactInputCollectedUsdcProtocolFeeIsProportionalToSwapFee_005Fee_2e6()
        public
        feeCurveAndProtocolFee(0.05 ether, 0, 0.1 ether)
        liquidityMinted
    {
        aaplPool.swapExactInput(true, 2e6, address(this), "", PRICE_DATA); // 0.1 AAPL fee
        (uint256 aaplFees, uint256 usdcFees) = aaplPool.collectedProtocolFees();
        assertEq(usdcFees, 0);
        assertEq(aaplFees, 0.01 ether);
    }

    function testSellExactOutputUsdcProtocolFeeIsProportionalToProtocolFeeRate()
        public
        feeCurveAndProtocolFee(0.1 ether, 0, 0.1 ether)
        nvdaFeeCurveAndProtocolFee(0.1 ether, 0, 0.15 ether)
        liquidityMinted
    {
        (uint256 aaplFees, uint256 usdcFees) = aaplPool.collectedProtocolFees();
        assertEq(aaplFees, 0);
        assertEq(usdcFees, 0);

        aaplPool.swapExactOutput(false, 1e6, address(this), "", PRICE_DATA);
        (aaplFees, usdcFees) = aaplPool.collectedProtocolFees();
        assertEq(aaplFees, 11111111111111111);
        assertEq(usdcFees, 0);

        nvdaPool.swapExactOutput(false, 1e6, address(this), "", PRICE_DATA);
        (uint256 nvdaFees, uint256 nvdaUsdcFees) = nvdaPool.collectedProtocolFees();
        assertEq(nvdaFees, 16666666666666666);
        assertEq(nvdaUsdcFees, 0);

        nvdaPool.swapExactOutput(false, 1e6, address(this), "", PRICE_DATA);
        (nvdaFees, nvdaUsdcFees) = nvdaPool.collectedProtocolFees();
        assertEq(nvdaFees, 16666666666666666 + 16666666666666666);
        assertEq(nvdaUsdcFees, 0);
    }

    function testSellExactOutputCollectedUsdcProtocolFeeIsProportionalToSwapFee_005Fee_1e6()
        public
        feeCurveAndProtocolFee(0.05 ether, 0, 0.1 ether)
        liquidityMinted
    {
        aaplPool.swapExactOutput(false, 1e6, address(this), "", PRICE_DATA);
        (uint256 aaplFees, uint256 usdcFees) = aaplPool.collectedProtocolFees();
        assertEq(aaplFees, 5263157894736842);
        assertEq(usdcFees, 0);
    }

    function testSellExactOutputCollectedUsdcProtocolFeeIsProportionalToSwapFee_008Fee_1e6()
        public
        feeCurveAndProtocolFee(0.08 ether, 0, 0.1 ether)
        liquidityMinted
    {
        aaplPool.swapExactOutput(false, 1e6, address(this), "", PRICE_DATA);
        (uint256 aaplFees, uint256 usdcFees) = aaplPool.collectedProtocolFees();
        assertEq(aaplFees, 8695652173913043);
        assertEq(usdcFees, 0);
    }

    function testSellExactOutputCollectedUsdcProtocolFeeIsProportionalToSwapFee_005Fee_2e6()
        public
        feeCurveAndProtocolFee(0.05 ether, 0, 0.1 ether)
        liquidityMinted
    {
        aaplPool.swapExactOutput(false, 2e6, address(this), "", PRICE_DATA);
        (uint256 aaplFees, uint256 usdcFees) = aaplPool.collectedProtocolFees();
        assertEq(aaplFees, 10526315789473684);
        assertEq(usdcFees, 0);
    }

    function testBuyExactOutputUsdcProtocolFeeIsProportionalToProtocolFeeRate()
        public
        feeCurveAndProtocolFee(0.1 ether, 0, 0.1 ether)
        nvdaFeeCurveAndProtocolFee(0.1 ether, 0, 0.15 ether)
        liquidityMinted
    {
        (uint256 aaplFees, uint256 usdcFees) = aaplPool.collectedProtocolFees();
        assertEq(aaplFees, 0);
        assertEq(usdcFees, 0);

        aaplPool.swapExactOutput(true, 1 ether, address(this), "", PRICE_DATA);
        (aaplFees, usdcFees) = aaplPool.collectedProtocolFees();
        assertEq(aaplFees, 0);
        assertEq(usdcFees, 11111111111111111);

        nvdaPool.swapExactOutput(true, 1 ether, address(this), "", PRICE_DATA);
        (uint256 nvdaFees, uint256 nvdaUsdcFees) = nvdaPool.collectedProtocolFees();
        assertEq(nvdaFees, 0);
        assertEq(nvdaUsdcFees, 16666666666666666);

        nvdaPool.swapExactOutput(true, 1 ether, address(this), "", PRICE_DATA);
        (nvdaFees, nvdaUsdcFees) = nvdaPool.collectedProtocolFees();
        assertEq(nvdaFees, 0);
        assertEq(nvdaUsdcFees, 16666666666666666 + 16666666666666666);
    }

    function testBuyExactOutputCollectedUsdcProtocolFeeIsProportionalToSwapFee_005Fee_1ether()
        public
        feeCurveAndProtocolFee(0.05 ether, 0, 0.1 ether)
        liquidityMinted
    {
        aaplPool.swapExactOutput(true, 1 ether, address(this), "", PRICE_DATA);
        (uint256 aaplFees, uint256 usdcFees) = aaplPool.collectedProtocolFees();
        assertEq(aaplFees, 0);
        assertEq(usdcFees, 5263157894736842);
    }

    function testBuyExactOutputCollectedUsdcProtocolFeeIsProportionalToSwapFee_008Fee_1ether()
        public
        feeCurveAndProtocolFee(0.08 ether, 0, 0.1 ether)
        liquidityMinted
    {
        aaplPool.swapExactOutput(true, 1 ether, address(this), "", PRICE_DATA);
        (uint256 aaplFees, uint256 usdcFees) = aaplPool.collectedProtocolFees();
        assertEq(aaplFees, 0);
        assertEq(usdcFees, 8695652173913043);
    }

    function testBuyExactOutputCollectedUsdcProtocolFeeIsProportionalToSwapFee_005Fee_2ether()
        public
        feeCurveAndProtocolFee(0.05 ether, 0, 0.1 ether)
        liquidityMinted
    {
        aaplPool.swapExactOutput(true, 2 ether, address(this), "", PRICE_DATA);
        (uint256 aaplFees, uint256 usdcFees) = aaplPool.collectedProtocolFees();
        assertEq(aaplFees, 0);
        assertEq(usdcFees, 10526315789473684);
    }

    function testWithdrawCollectedProtocolFeesSendsCollectedStockProtocolFees()
        public
        feeCurveAndProtocolFee(0.1 ether, 0, 0.1 ether)
        liquidityMinted
    {
        aaplPool.swapExactOutput(false, 300e6, address(this), "", PRICE_DATA);
        (uint256 aaplFees, ) = aaplPool.collectedProtocolFees();
        assertEq(aaplFees, 3333333333333333333);

        recordBalance(address(aaplStock), FEE_RECIPIENT);
        vm.prank(POOL_ADMIN);
        aaplPool.withdrawCollectedProtocolFees();
        assertBalanceIncreased(3333333333333333333);

        aaplPool.swapExactOutput(false, 500e6, address(this), "", PRICE_DATA); // 5 AAPL protocol fee
        aaplPool.swapExactOutput(false, 100e6, address(this), "", PRICE_DATA); // 1 AAPL protocol fee
        recordBalance(address(aaplStock), FEE_RECIPIENT);
        vm.prank(POOL_ADMIN);
        aaplPool.withdrawCollectedProtocolFees();
        assertBalanceIncreased(6666666666666666666);
    }

    function testWithdrawCollectedProtocolFeesSendsCollectedUsdcProtocolFees()
        public
        feeCurveAndProtocolFee(0.1 ether, 0, 0.1 ether)
        liquidityMinted
    {
        aaplPool.swapExactOutput(true, 300 ether, address(this), "", PRICE_DATA);
        (, uint256 usdcFees) = aaplPool.collectedProtocolFees();
        assertEq(usdcFees, 3333333333333333333);

        recordBalance(address(usdcMock), FEE_RECIPIENT);
        vm.prank(POOL_ADMIN);
        aaplPool.withdrawCollectedProtocolFees();
        assertBalanceIncreased(3333333);

        aaplPool.swapExactOutput(true, 500 ether, address(this), "", PRICE_DATA);
        aaplPool.swapExactOutput(true, 100 ether, address(this), "", PRICE_DATA);
        recordBalance(address(usdcMock), FEE_RECIPIENT);
        vm.prank(POOL_ADMIN);
        aaplPool.withdrawCollectedProtocolFees();
        assertBalanceIncreased(6666666);
    }

    function testWithdrawCollectedProtocolFeesResetsCollectedProtocolFees()
        public
        feeCurveAndProtocolFee(0.1 ether, 0, 0.1 ether)
        liquidityMinted
    {
        aaplPool.swapExactOutput(false, 300e6, address(this), "", PRICE_DATA);
        aaplPool.swapExactOutput(true, 500 ether, address(this), "", PRICE_DATA);
        (uint256 aaplFees, uint256 usdcFees) = aaplPool.collectedProtocolFees();
        assertEq(aaplFees, 3333333333333333333);
        assertEq(usdcFees, 5555555555555555555);

        vm.prank(POOL_ADMIN);
        aaplPool.withdrawCollectedProtocolFees();

        (aaplFees, usdcFees) = aaplPool.collectedProtocolFees();
        assertEq(aaplFees, 0);
        assertEq(usdcFees, 0);
    }

    function testAddingLiquidityDoesNotTakeCollectedStocksProtocolFeesIntoAccount()
        public
        feeCurveAndProtocolFee(0.1 ether, 0, 0.1 ether)
    {
        aaplPool.initialize(100 ether, 100e6, address(this), PRICE_DATA);
        aaplPool.swapExactOutput(false, 20e6, address(this), "", PRICE_DATA);

        recordBalance(address(aaplStock), address(this));
        aaplPool.addLiquidity(200 ether, type(uint256).max, type(uint256).max, block.timestamp);
        assertBalanceDecreased(122000000000000000001);

        vm.prank(POOL_ADMIN);
        aaplPool.withdrawCollectedProtocolFees();
        aaplPool.removeLiquidity(400 ether, 0, 0, block.timestamp);
        assertEq(aaplStock.balanceOf(address(aaplPool)), 0);
        assertEq(usdcMock.balanceOf(address(aaplPool)), 0);
    }

    function testAddingLiquidityDoesNotTakeCollectedUsdcProtocolFeesIntoAccount()
        public
        feeCurveAndProtocolFee(0.1 ether, 0, 0.1 ether)
    {
        aaplPool.initialize(100 ether, 100e6, address(this), PRICE_DATA);
        aaplPool.swapExactOutput(true, 20 ether, address(this), "", PRICE_DATA); // 0.2 USDC protocol fee

        recordBalance(address(usdcMock), address(this));
        aaplPool.addLiquidity(200 ether, type(uint256).max, type(uint256).max, block.timestamp); // pool has 121.8 USDC of reserves and 0.2 USDC collected protocol fee
        assertBalanceDecreased(122000001);

        vm.prank(POOL_ADMIN);
        aaplPool.withdrawCollectedProtocolFees();
        aaplPool.removeLiquidity(400 ether, 0, 0, block.timestamp);
        assertEq(aaplStock.balanceOf(address(aaplPool)), 0);
        assertEq(usdcMock.balanceOf(address(aaplPool)), 0);
    }

    function testWithdrawingAllLiquidityLeavesCollectedProtocolFee() public
        feeCurveAndProtocolFee(0.1 ether, 0, 0.1 ether)
    {
        aaplPool.initialize(100 ether, 100e6, address(this), PRICE_DATA);
        aaplPool.swapExactOutput(false, 30e6, address(this), "", PRICE_DATA);
        aaplPool.swapExactOutput(true, 50 ether, address(this), "", PRICE_DATA);

        aaplPool.removeLiquidity(200 ether, 0, 0, block.timestamp);

        assertEq(aaplStock.balanceOf(address(aaplPool)), 333333333333333333);
        assertEq(usdcMock.balanceOf(address(aaplPool)), 555556);
        vm.prank(POOL_ADMIN);
        aaplPool.withdrawCollectedProtocolFees();
    }

    // Removed: testCollectedStock/UsdcProtocolFeeDoesNotImpactFeeCalculations.
    // Both tests relied on changing the fee curve AFTER collecting protocol
    // fees, which is no longer possible — fee curve is immutable post-#311.
    // The underlying invariant (collected protocol fees don't pollute the
    // swap-fee math) is still valid and should be re-tested via a
    // fresh-pool setup that manipulates reserves to match the original
    // 1600/400 + 30-fee scenario; that needs a deeper test rewrite and
    // is tracked as follow-up to the #311 refactor.

    // Removed: testSetFeeCurveRevertsAboveMaxFeeRate (constructor revert
    // covered by testConstructorRevertsOnFeeCurveOutOfBounds),
    // testOnlyAdminCanCallSetFeeCurve, testSetFeeCurveEmitsFeeCurveUpdatedEvent.
    // setFeeCurve setter and FeeCurveUpdated event no longer exist (#311).

    function testInitializeEmitsLiquidityAddedEvent() external {
        vm.expectEmit(address(aaplPool));
        emit LiquidityAdded(200 ether, 100 ether, 100e6);
        aaplPool.initialize(100 ether, 100e6, address(this), PRICE_DATA);

        vm.expectEmit(address(nvdaPool));
        emit LiquidityAdded(230 ether, 110 ether, 120e6);
        nvdaPool.initialize(110 ether, 120e6, address(this), PRICE_DATA);
    }

    function testAddLiquidityEmitsLiquidityAddedEvent() external {
        aaplPool.initialize(100 ether, 100e6, address(this), PRICE_DATA);
        nvdaPool.initialize(100 ether, 100e6, address(this), PRICE_DATA);

        vm.expectEmit(address(aaplPool));
        emit LiquidityAdded(10 ether, 5 ether, 5e6);
        aaplPool.addLiquidity(10 ether, type(uint256).max, type(uint256).max, block.timestamp);

        vm.expectEmit(address(nvdaPool));
        emit LiquidityAdded(20 ether, 10 ether, 10e6);
        nvdaPool.addLiquidity(20 ether, type(uint256).max, type(uint256).max, block.timestamp);
    }

    function testRemoveLiquidityEmitsLiquidityRemovedEvent() external {
        aaplPool.initialize(100 ether, 100e6, address(this), PRICE_DATA);
        nvdaPool.initialize(100 ether, 100e6, address(this), PRICE_DATA);

        vm.expectEmit(address(aaplPool));
        emit LiquidityRemoved(10 ether, 5 ether, 5e6);
        aaplPool.removeLiquidity(10 ether, 0, 0, block.timestamp);

        vm.expectEmit(address(nvdaPool));
        emit LiquidityRemoved(20 ether, 10 ether, 10e6);
        nvdaPool.removeLiquidity(20 ether, 0, 0, block.timestamp);
    }

    function testSwapExactInputEmitsSwapExecutedEvent()
        external
        liquidityMinted
    {
        updatePrice(AAPL_PRICE_FEED_ID, 20 ether);

        vm.expectEmit(address(aaplPool));
        emit SwapExecuted(true, 100e6, 5 ether, 20 ether, 1 ether, USER_1);
        aaplPool.swapExactInput(true, 100e6, USER_1, "", PRICE_DATA);

        updatePrice(NVDA_PRICE_FEED_ID, 30 ether);
        vm.expectEmit(address(nvdaPool));
        emit SwapExecuted(false, 2 ether, 60e6, 30 ether, 1 ether, USER_2);
        nvdaPool.swapExactInput(false, 2 ether, USER_2, "", PRICE_DATA);
    }

    function testSwapExactOutputEmitsSwapExecutedEvent()
        external
        liquidityMinted
    {
        updatePrice(AAPL_PRICE_FEED_ID, 20 ether);

        vm.expectEmit(address(aaplPool));
        emit SwapExecuted(true, 20e6, 1 ether, 20 ether, 1 ether, USER_1);
        aaplPool.swapExactOutput(true, 1 ether, USER_1, "", PRICE_DATA);

        updatePrice(NVDA_PRICE_FEED_ID, 30 ether);
        vm.expectEmit(address(nvdaPool));
        emit SwapExecuted(false, 10 ether, 300e6, 30 ether, 1 ether, USER_2);
        nvdaPool.swapExactOutput(false, 300e6, USER_2, "", PRICE_DATA);
    }

    function testWithdrawCollectedProtocolFeesEmitsProtocolFeeWithdrawn()
        external
        feeCurveAndProtocolFee(0.1 ether, 0, 0.1 ether)
        nvdaFeeCurveAndProtocolFee(0.1 ether, 0, 0.1 ether)
        liquidityMinted
    {
        aaplPool.swapExactInput(true, 1e6, address(this), "", PRICE_DATA); // 0.01 AAPL protocol fee
        vm.expectEmit(address(aaplPool));
        emit ProtocolFeeWithdrawn(0.01 ether, 0, FEE_RECIPIENT);
        vm.prank(POOL_ADMIN);
        aaplPool.withdrawCollectedProtocolFees();

        nvdaPool.swapExactInput(false, 1 ether, address(this), "", PRICE_DATA); // 0.01 USDC protocol fee
        vm.expectEmit(address(nvdaPool));
        emit ProtocolFeeWithdrawn(0, 0.01e6, FEE_RECIPIENT);
        vm.prank(POOL_ADMIN);
        nvdaPool.withdrawCollectedProtocolFees();
    }

    function testUpdatePriceFeedsUpdatesPriceFeed()
        external
        liquidityMinted
    {
        bytes[] memory priceData = new bytes[](1);
        priceData[0] = priceOracle.getUpdatePriceData(AAPL_PRICE_FEED_ID, 20 ether);
        uint256 expectedFee = priceOracle.getUpdateFee(priceData);

        aaplPool.updatePriceFeeds{value: expectedFee}(priceData);

        vm.expectEmit(address(aaplPool));
        emit SwapExecuted(
            true,
            20e6,
            1 ether,
            20 ether,
            1 ether,
            address(this)
        );
        aaplPool.swapExactInput{value: 1 ether}(
            true,
            20e6,
            address(this),
            "",
            PRICE_DATA
        );
    }

    function testUpdatePriceFeedsRefundsLeftoverEther()
        external
        liquidityMinted
    {
        bytes[] memory priceData = new bytes[](1);
        priceData[0] = priceOracle.getUpdatePriceData(AAPL_PRICE_FEED_ID, 20 ether);
        uint256 expectedFee = priceOracle.getUpdateFee(priceData);

        uint256 ethBalanceBefore = address(this).balance;
        aaplPool.updatePriceFeeds{value: expectedFee}(priceData);
        uint256 ethBalanceAfter = address(this).balance;
        assertEq(ethBalanceBefore - ethBalanceAfter, expectedFee);
    }

    function testInitializeUpdatesPriceFeed() external {
        bytes[] memory priceData = new bytes[](1);
        priceData[0] = priceOracle.getUpdatePriceData(AAPL_PRICE_FEED_ID, 20 ether);
        uint256 expectedFee = priceOracle.getUpdateFee(priceData);

        vm.expectEmit(address(aaplPool));
        emit LiquidityAdded(21 ether, 1 ether, 1e6);
        aaplPool.initialize{value: expectedFee}(1 ether, 1e6, address(this), priceData);
    }

    function testInitializeRefundsLeftoverEther() external {
        bytes[] memory priceData = new bytes[](1);
        priceData[0] = priceOracle.getUpdatePriceData(AAPL_PRICE_FEED_ID, 20 ether);
        uint256 expectedFee = priceOracle.getUpdateFee(priceData);

        uint256 ethBalanceBefore = address(this).balance;
        aaplPool.initialize{value: 1 ether}(1 ether, 1e6, address(this), priceData);
        uint256 ethBalanceAfter = address(this).balance;
        assertEq(ethBalanceBefore - ethBalanceAfter, expectedFee);
    }

    function testSwapExactInputUpdatesPriceFeed() external liquidityMinted {
        bytes[] memory priceData = new bytes[](1);
        priceData[0] = priceOracle.getUpdatePriceData(AAPL_PRICE_FEED_ID, 20 ether);
        vm.expectEmit(address(aaplPool));
        emit SwapExecuted(
            true,
            20e6,
            1 ether,
            20 ether,
            1 ether,
            address(this)
        );
        aaplPool.swapExactInput{value: 1 ether}(
            true,
            20e6,
            address(this),
            "",
            priceData
        );
    }

    function testSwapExactInputRefundsLeftoverEther() external liquidityMinted {
        bytes[] memory priceData = new bytes[](1);
        priceData[0] = priceOracle.getUpdatePriceData(AAPL_PRICE_FEED_ID, 20 ether);
        uint256 expectedFee = priceOracle.getUpdateFee(priceData);
        uint256 ethBalanceBefore = address(this).balance;
        aaplPool.swapExactInput{value: 1 ether}(
            true,
            20e6,
            address(this),
            "",
            priceData
        );
        uint256 ethBalanceAfter = address(this).balance;
        assertEq(ethBalanceBefore - ethBalanceAfter, expectedFee);
    }

    function testSwapExactOutputUpdatesPriceFeed() external liquidityMinted {
        bytes[] memory priceData = new bytes[](1);
        priceData[0] = priceOracle.getUpdatePriceData(AAPL_PRICE_FEED_ID, 20 ether);
        vm.expectEmit(address(aaplPool));
        emit SwapExecuted(
            true,
            20e6,
            1 ether,
            20 ether,
            1 ether,
            address(this)
        );
        aaplPool.swapExactOutput{value: 1 ether}(
            true,
            1 ether,
            address(this),
            "",
            priceData
        );
    }

    function testSwapExactOutputRefundsLeftoverEther()
        external
        liquidityMinted
    {
        bytes[] memory priceData = new bytes[](1);
        priceData[0] = priceOracle.getUpdatePriceData(AAPL_PRICE_FEED_ID, 20 ether);
        uint256 expectedFee = priceOracle.getUpdateFee(priceData);
        uint256 ethBalanceBefore = address(this).balance;
        aaplPool.swapExactOutput{value: 1 ether}(
            true,
            1 ether,
            address(this),
            "",
            priceData
        );
        uint256 ethBalanceAfter = address(this).balance;
        assertEq(ethBalanceBefore - ethBalanceAfter, expectedFee);
    }

    function testProtocolFeeRateCannotBeChangedAfterDeployment()
        external
        feeCurveAndProtocolFee(0.1 ether, 0, 0.15 ether)
        liquidityMinted
    {
        vm.prank(POOL_ADMIN);
        (bool ok, ) = address(aaplPool).call(
            abi.encodeWithSignature("setProtocolFeeRate(uint256)", 0)
        );
        assertFalse(ok);
        assertEq(aaplPool.getProtocolFeeRate(), 0.15 ether);
    }

    function testGetProtocolFeeRateIsZeroWhenDeployedAtZero() public view {
        assertEq(aaplPool.getProtocolFeeRate(), 0);
    }

    function testGetProtocolFeeRateReflectsConstructor()
        public
        feeCurveAndProtocolFee(0, 0, 0.05 ether)
    {
        assertEq(aaplPool.getProtocolFeeRate(), 0.05 ether);
    }

    function testGetProtocolFeeRateAtMaxBound()
        public
        feeCurveAndProtocolFee(0, 0, 0.15 ether)
    {
        assertEq(aaplPool.getProtocolFeeRate(), 0.15 ether);
    }

    // ============ New-API direct passthrough + constructor validation ============

    // Removed: testSetFeeCurveStoresRawValues — setter no longer exists.
    // Raw-value storage is covered by the constructor path through
    // testGetFeeCurveReturnsSetValues + testConstructorRevertsOnFeeCurveOutOfBounds.

    function testConstructorRevertsOnNon6DecimalStablecoin() public {
        IPriceOracle oracle = helperConfig.getConfig().oracle;
        // aaplStock is 18-dec ERC20 → fails the 6-dec invariant.
        vm.expectRevert(DclexPool.DclexPool__InvalidStablecoinDecimals.selector);
        new DclexPool(
            aaplStock,
            IERC20(address(aaplStock)),
            oracle,
            0,
            0,
            0,
            POOL_ADMIN,
            FEE_RECIPIENT,
            POOL_ADMIN
        );
    }

    function testConstructorRevertsOnFeeCurveOutOfBounds() public {
        IPriceOracle oracle = helperConfig.getConfig().oracle;
        vm.expectRevert(DclexPool.DclexPool__FeeCurveOutOfBounds.selector);
        new DclexPool(
            aaplStock,
            IERC20(address(usdcMock)),
            oracle,
            1 ether + 1,
            0,
            0,
            POOL_ADMIN,
            FEE_RECIPIENT,
            POOL_ADMIN
        );

        vm.expectRevert(DclexPool.DclexPool__FeeCurveOutOfBounds.selector);
        new DclexPool(
            aaplStock,
            IERC20(address(usdcMock)),
            oracle,
            0,
            1 ether + 1,
            0,
            POOL_ADMIN,
            FEE_RECIPIENT,
            POOL_ADMIN
        );
    }

    function testConstructorRevertsOnProtocolFeeRateTooHigh() public {
        IPriceOracle oracle = helperConfig.getConfig().oracle;
        // MAX_PROTOCOL_FEE_RATE = 0.15 ether — anything above reverts.
        vm.expectRevert(DclexPool.DclexPool__ProtocolFeeRateTooHigh.selector);
        new DclexPool(
            aaplStock,
            IERC20(address(usdcMock)),
            oracle,
            0,
            0,
            0.15 ether + 1,
            POOL_ADMIN,
            FEE_RECIPIENT,
            POOL_ADMIN
        );
    }

    function testConstructorSetsInitialProtocolFeeRateAndEmits() public {
        IPriceOracle oracle = helperConfig.getConfig().oracle;
        vm.expectEmit(false, false, false, true);
        emit DclexPool.ProtocolFeeRateChanged(0.15 ether);
        DclexPool pool = new DclexPool(
            aaplStock,
            IERC20(address(usdcMock)),
            oracle,
            0,
            0,
            0.15 ether,
            POOL_ADMIN,
            FEE_RECIPIENT,
            POOL_ADMIN
        );
        assertEq(pool.getProtocolFeeRate(), 0.15 ether);
    }

    function testConstructorRevertsOnZeroOracle() public {
        vm.expectRevert(DclexPool.DclexPool__ZeroAddress.selector);
        new DclexPool(
            aaplStock,
            IERC20(address(usdcMock)),
            IPriceOracle(address(0)),
            0,
            0,
            0,
            POOL_ADMIN,
            FEE_RECIPIENT,
            POOL_ADMIN
        );
    }

    function testConstructorRevertsOnZeroAdmin() public {
        IPriceOracle oracle = helperConfig.getConfig().oracle;
        vm.expectRevert(DclexPool.DclexPool__ZeroAddress.selector);
        new DclexPool(
            aaplStock,
            IERC20(address(usdcMock)),
            oracle,
            0,
            0,
            0,
            address(0),
            FEE_RECIPIENT,
            POOL_ADMIN
        );
    }

    function testConstructorRevertsOnZeroInitializer() public {
        IPriceOracle oracle = helperConfig.getConfig().oracle;
        vm.expectRevert(DclexPool.DclexPool__ZeroAddress.selector);
        new DclexPool(
            aaplStock,
            IERC20(address(usdcMock)),
            oracle,
            0,
            0,
            0,
            POOL_ADMIN,
            FEE_RECIPIENT,
            address(0)
        );
    }

    function testConstructorRevertsOnZeroFeeRecipient() public {
        IPriceOracle oracle = helperConfig.getConfig().oracle;
        vm.expectRevert(DclexPool.DclexPool__ZeroAddress.selector);
        new DclexPool(
            aaplStock,
            IERC20(address(usdcMock)),
            oracle,
            0,
            0,
            0,
            POOL_ADMIN,
            address(0),
            POOL_ADMIN
        );
    }

    function testConstructorSetsFeeRecipient() public view {
        assertEq(aaplPool.feeRecipient(), FEE_RECIPIENT);
        assertEq(nvdaPool.feeRecipient(), FEE_RECIPIENT);
        assertTrue(FEE_RECIPIENT != POOL_ADMIN);
    }

    function testConstructorEmitsFeeRecipientChanged() public {
        IPriceOracle oracle = helperConfig.getConfig().oracle;
        vm.expectEmit(vm.computeCreateAddress(address(this), vm.getNonce(address(this))));
        emit FeeRecipientChanged(RECEIVER_1);
        new DclexPool(
            aaplStock,
            IERC20(address(usdcMock)),
            oracle,
            0,
            0,
            0,
            POOL_ADMIN,
            RECEIVER_1,
            POOL_ADMIN
        );
    }

    function testConstructorRevertsWhenFeeRecipientHasNoDid() public {
        IPriceOracle oracle = helperConfig.getConfig().oracle;
        vm.expectRevert(InvalidDID.selector);
        new DclexPool(
            aaplStock,
            IERC20(address(usdcMock)),
            oracle,
            0,
            0,
            0,
            POOL_ADMIN,
            makeAddr("recipient_without_did"),
            POOL_ADMIN
        );
    }

    function testSetFeeRecipientRevertsWhenRecipientHasNoDid() public {
        address noDid = makeAddr("recipient_without_did");
        vm.expectRevert(InvalidDID.selector);
        vm.prank(POOL_ADMIN);
        aaplPool.setFeeRecipient(noDid);
        assertEq(aaplPool.feeRecipient(), FEE_RECIPIENT);
    }

    function testSetFeeRecipientRevertsOnThePoolItself() public {
        vm.expectRevert(DclexPool.DclexPool__InvalidFeeRecipient.selector);
        vm.prank(POOL_ADMIN);
        aaplPool.setFeeRecipient(address(aaplPool));
        assertEq(aaplPool.feeRecipient(), FEE_RECIPIENT);
    }

    function testWithdrawRevertsWhileTheRecipientDidIsInvalidUntilTheAdminMovesIt()
        public
        feeCurveAndProtocolFee(0.1 ether, 0, 0.1 ether)
        liquidityMinted
    {
        aaplPool.swapExactOutput(false, 300e6, address(this), "", PRICE_DATA);
        uint256[] memory ids = new uint256[](1);
        uint256[] memory valids = new uint256[](1);
        ids[0] = digitalIdentity.getId(FEE_RECIPIENT);
        valids[0] = 2;
        vm.prank(ADMIN);
        digitalIdentity.setValids(ids, valids);

        vm.expectRevert(InvalidDID.selector);
        vm.prank(POOL_ADMIN);
        aaplPool.withdrawCollectedProtocolFees();

        vm.prank(POOL_ADMIN);
        aaplPool.setFeeRecipient(RECEIVER_1);
        uint256 before = aaplStock.balanceOf(RECEIVER_1);
        vm.prank(POOL_ADMIN);
        aaplPool.withdrawCollectedProtocolFees();
        assertEq(aaplStock.balanceOf(RECEIVER_1) - before, 3333333333333333333);
    }

    function testSetFeeRecipientChangesWithdrawDestination()
        public
        feeCurveAndProtocolFee(0.1 ether, 0, 0.1 ether)
        liquidityMinted
    {
        aaplPool.swapExactOutput(false, 300e6, address(this), "", PRICE_DATA);
        aaplPool.swapExactOutput(true, 500 ether, address(this), "", PRICE_DATA);

        vm.prank(POOL_ADMIN);
        aaplPool.setFeeRecipient(RECEIVER_1);
        assertEq(aaplPool.feeRecipient(), RECEIVER_1);

        uint256 oldRecipientStock = aaplStock.balanceOf(FEE_RECIPIENT);
        uint256 oldRecipientUsdc = usdcMock.balanceOf(FEE_RECIPIENT);
        uint256 newRecipientStock = aaplStock.balanceOf(RECEIVER_1);
        uint256 newRecipientUsdc = usdcMock.balanceOf(RECEIVER_1);

        vm.prank(POOL_ADMIN);
        aaplPool.withdrawCollectedProtocolFees();

        assertEq(aaplStock.balanceOf(RECEIVER_1) - newRecipientStock, 3333333333333333333);
        assertEq(usdcMock.balanceOf(RECEIVER_1) - newRecipientUsdc, 5555555);
        assertEq(aaplStock.balanceOf(FEE_RECIPIENT), oldRecipientStock);
        assertEq(usdcMock.balanceOf(FEE_RECIPIENT), oldRecipientUsdc);
    }

    function testSetFeeRecipientEmitsFeeRecipientChanged() public {
        vm.expectEmit(address(aaplPool));
        emit FeeRecipientChanged(RECEIVER_1);
        vm.prank(POOL_ADMIN);
        aaplPool.setFeeRecipient(RECEIVER_1);
    }

    function testSetFeeRecipientRevertsOnZeroAddress() public {
        vm.expectRevert(DclexPool.DclexPool__ZeroAddress.selector);
        vm.prank(POOL_ADMIN);
        aaplPool.setFeeRecipient(address(0));
        assertEq(aaplPool.feeRecipient(), FEE_RECIPIENT);
    }

    function testSetFeeRecipientRevertsForNonAdmin() public {
        vm.expectRevert(
            abi.encodeWithSignature(
                "AccessControlUnauthorizedAccount(address,bytes32)",
                FEE_RECIPIENT,
                aaplPool.DEFAULT_ADMIN_ROLE()
            )
        );
        vm.prank(FEE_RECIPIENT);
        aaplPool.setFeeRecipient(RECEIVER_1);
        assertEq(aaplPool.feeRecipient(), FEE_RECIPIENT);
    }

    function testWithdrawCollectedProtocolFeesRevertsForNonAdmin()
        public
        feeCurveAndProtocolFee(0.1 ether, 0, 0.1 ether)
        liquidityMinted
    {
        aaplPool.swapExactOutput(false, 300e6, address(this), "", PRICE_DATA);
        vm.expectRevert(
            abi.encodeWithSignature(
                "AccessControlUnauthorizedAccount(address,bytes32)",
                FEE_RECIPIENT,
                aaplPool.DEFAULT_ADMIN_ROLE()
            )
        );
        vm.prank(FEE_RECIPIENT);
        aaplPool.withdrawCollectedProtocolFees();
        (uint256 aaplFees, ) = aaplPool.collectedProtocolFees();
        assertEq(aaplFees, 3333333333333333333);
    }

    function testSwapExactInputRevertsBeforeInitialize() public {
        vm.expectRevert(DclexPool.DclexPool__NotInitialized.selector);
        aaplPool.swapExactInput(true, 1e6, address(this), "", PRICE_DATA);
    }

    function testSwapExactOutputRevertsBeforeInitialize() public {
        vm.expectRevert(DclexPool.DclexPool__NotInitialized.selector);
        aaplPool.swapExactOutput(true, 1 ether, address(this), "", PRICE_DATA);
    }

    function testRemoveLiquidityRevertsBeforeInitialize() public {
        vm.expectRevert(DclexPool.DclexPool__NotInitialized.selector);
        aaplPool.removeLiquidity(1, 0, 0, block.timestamp);
    }

    function testInitializeRevertsOnZeroAmounts() public {
        vm.expectRevert(DclexPool.DclexPool__ZeroLiquidityDeposit.selector);
        aaplPool.initialize(0, 1000e6, address(this), PRICE_DATA);

        vm.expectRevert(DclexPool.DclexPool__ZeroLiquidityDeposit.selector);
        aaplPool.initialize(1000 ether, 0, address(this), PRICE_DATA);
    }

    function testAddLiquidityRevertsOnZeroDeposit() public {
        aaplPool.initialize(1000 ether, 1000e6, address(this), PRICE_DATA);
        // liquidityAmount=0 → both legs round to 0; the guard prevents
        // minting LP for nothing.
        vm.expectRevert(DclexPool.DclexPool__ZeroLiquidityDeposit.selector);
        aaplPool.addLiquidity(0, type(uint256).max, type(uint256).max, block.timestamp);
    }

    function testGetReservesReturnsZeroForFreshPool() public view {
        (uint256 stockReserve, uint256 stablecoinReserve) = aaplPool.getReserves();
        assertEq(stockReserve, 0);
        assertEq(stablecoinReserve, 0);
    }

    function testGetReservesMatchesBalanceOfWhenNoProtocolFeeAccrued()
        public
        liquidityMinted
    {
        // No protocol fee set → collectedProtocolFees stays 0 even after swaps.
        aaplPool.swapExactInput(false, 1 ether, address(this), "", PRICE_DATA);
        aaplPool.swapExactInput(true, 100e6, address(this), "", PRICE_DATA);

        (uint256 aaplFees, uint256 usdcFees) = aaplPool.collectedProtocolFees();
        assertEq(aaplFees, 0);
        assertEq(usdcFees, 0);

        (uint256 stockReserve, uint256 stablecoinReserve) = aaplPool.getReserves();
        assertEq(stockReserve, aaplStock.balanceOf(address(aaplPool)));
        assertEq(
            stablecoinReserve,
            usdcMock.balanceOf(address(aaplPool)) * 1e12
        );
    }

    function testGetReservesSubtractsCollectedProtocolFees()
        public
        feeCurveAndProtocolFee(0.1 ether, 0, 0.1 ether)
        liquidityMinted
    {
        // Buy: takes USDC, collects USDC protocol fee.
        aaplPool.swapExactOutput(true, 300 ether, address(this), "", PRICE_DATA);
        // Sell: takes AAPL, collects AAPL protocol fee.
        aaplPool.swapExactOutput(false, 300e6, address(this), "", PRICE_DATA);

        (uint256 aaplFees, uint256 usdcFees) = aaplPool.collectedProtocolFees();
        assertGt(aaplFees, 0, "AAPL fee should have accrued");
        assertGt(usdcFees, 0, "USDC fee should have accrued");

        (uint256 stockReserve, uint256 stablecoinReserve) = aaplPool.getReserves();

        // The customer-reported invariant: external getReserves() must exclude
        // accumulated protocol fees so that off-chain LP price calculations
        // don't credit fees to LPs.
        assertEq(
            stockReserve,
            aaplStock.balanceOf(address(aaplPool)) - aaplFees,
            "stockReserve must equal balanceOf - collectedFeeStock"
        );
        assertEq(
            stablecoinReserve,
            usdcMock.balanceOf(address(aaplPool)) * 1e12 - usdcFees,
            "stablecoinReserve must equal balanceOf*1e12 - collectedFeeStablecoin"
        );
    }

    function testGetReservesIsConsistentAcrossLpMintAndBurn()
        public
        feeCurveAndProtocolFee(0.1 ether, 0, 0.1 ether)
        liquidityMinted
    {
        // Generate some protocol fees first.
        aaplPool.swapExactOutput(true, 200 ether, address(this), "", PRICE_DATA);

        // Snapshot reserves and total LP supply pre-mint.
        (uint256 r0Stock, uint256 r0Usdc) = aaplPool.getReserves();
        uint256 supply0 = aaplPool.totalSupply();

        // Mint additional LP; getReserves should grow by the deposited amounts
        // (NOT by the previously collected fee — those stay credited to the
        // protocol regardless of LP minting).
        uint256 lpToMint = supply0 / 10;
        aaplPool.addLiquidity(lpToMint, type(uint256).max, type(uint256).max, block.timestamp);
        (uint256 r1Stock, uint256 r1Usdc) = aaplPool.getReserves();
        assertGt(r1Stock, r0Stock);
        assertGt(r1Usdc, r0Usdc);

        // Burn the freshly minted LP. Reserves should drop close to r0.
        // addLiquidity ceil-rounds the stablecoin leg to whole 6-decimal units
        // while removeLiquidity floors it, so a mint+burn round trip can leave
        // one 6-decimal unit (1e12 in 18-decimal reserve terms) behind. That
        // dust always accrues to the pool, never to the departing LP.
        aaplPool.removeLiquidity(lpToMint, 0, 0, block.timestamp);
        (uint256 r2Stock, uint256 r2Usdc) = aaplPool.getReserves();
        assertApproxEqAbs(r2Stock, r0Stock, 1);
        assertGe(r2Usdc, r0Usdc);
        assertApproxEqAbs(r2Usdc, r0Usdc, 1e12);
    }

    function testGetMaxPriceStalenessReturnsHardcoded60() public view {
        // Hard-coded constant — every pool reports exactly 60 seconds.
        assertEq(aaplPool.getMaxPriceStaleness(), 60);
    }

    // ─── Re-init after full LP burn (dclex-infrastructure#336) ─────────────

    function testRemoveLiquidityResetsInitializedWhenLastLPExits() public {
        aaplPool.initialize(100 ether, 100e6, address(this), PRICE_DATA);
        uint256 lp = aaplPool.totalSupply();
        aaplPool.removeLiquidity(lp, 0, 0, block.timestamp);
        assertEq(aaplPool.totalSupply(), 0);
        // Initialize must succeed now — pool was de-initialized on last burn.
        _allowSeed(aaplPool, address(this));
        aaplPool.initialize(50 ether, 50e6, address(this), PRICE_DATA);
        assertGt(aaplPool.totalSupply(), 0);
    }

    function testInitializeStillRevertsWhenSupplyNonZero() public {
        aaplPool.initialize(100 ether, 100e6, address(this), PRICE_DATA);
        // Some LP supply still held — initialize must keep reverting, and the
        // role is back so it is the flag doing the work, not the gate.
        _allowSeed(aaplPool, address(this));
        vm.expectRevert(DclexPool.DclexPool__AlreadyInitialized.selector);
        aaplPool.initialize(50 ether, 50e6, address(this), PRICE_DATA);
    }

    function testAddLiquidityRevertsAfterFullBurnUntilReinit() public {
        aaplPool.initialize(100 ether, 100e6, address(this), PRICE_DATA);
        uint256 lp = aaplPool.totalSupply();
        aaplPool.removeLiquidity(lp, 0, 0, block.timestamp);
        // Pool is now uninitialized — addLiquidity routes through the same
        // !initialized branch and reverts.
        vm.expectRevert(DclexPool.DclexPool__NotInitialized.selector);
        aaplPool.addLiquidity(1 ether, type(uint256).max, type(uint256).max, block.timestamp);

        // After re-init, addLiquidity works again. The role was revoked by the
        // first initialize, so the admin has to hand it back.
        _allowSeed(aaplPool, address(this));
        aaplPool.initialize(50 ether, 50e6, address(this), PRICE_DATA);
        aaplPool.addLiquidity(10 ether, type(uint256).max, type(uint256).max, block.timestamp);
    }

    function testSwapRevertsAfterFullBurnUntilReinit() public {
        aaplPool.initialize(100 ether, 100e6, address(this), PRICE_DATA);
        uint256 lp = aaplPool.totalSupply();
        aaplPool.removeLiquidity(lp, 0, 0, block.timestamp);
        vm.expectRevert(DclexPool.DclexPool__NotInitialized.selector);
        aaplPool.swapExactInput(true, 1e6, address(this), "", PRICE_DATA);
        vm.expectRevert(DclexPool.DclexPool__NotInitialized.selector);
        aaplPool.swapExactOutput(true, 1 ether, address(this), "", PRICE_DATA);
    }

    function testProtocolFeesSurviveAcrossReinit()
        public
        feeCurveAndProtocolFee(0.1 ether, 0, 0.1 ether)
    {
        aaplPool.initialize(100 ether, 100e6, address(this), PRICE_DATA);

        // Generate protocol fees in both tokens.
        aaplPool.swapExactOutput(false, 30e6, address(this), "", PRICE_DATA);
        aaplPool.swapExactOutput(true, 50 ether, address(this), "", PRICE_DATA);
        (uint256 aaplFeesBefore, uint256 usdcFeesBefore) = aaplPool.collectedProtocolFees();
        assertGt(aaplFeesBefore, 0);
        assertGt(usdcFeesBefore, 0);

        // Burn all LP — pool de-initializes but protocol fees remain accounted.
        aaplPool.removeLiquidity(aaplPool.totalSupply(), 0, 0, block.timestamp);
        _allowSeed(aaplPool, address(this));
        (uint256 aaplFeesMid, uint256 usdcFeesMid) = aaplPool.collectedProtocolFees();
        assertEq(aaplFeesMid, aaplFeesBefore);
        assertEq(usdcFeesMid, usdcFeesBefore);

        // Re-init and confirm fees still claimable by admin afterwards.
        aaplPool.initialize(50 ether, 50e6, address(this), PRICE_DATA);
        vm.prank(POOL_ADMIN);
        aaplPool.withdrawCollectedProtocolFees();
        (uint256 aaplFeesAfter, uint256 usdcFeesAfter) = aaplPool.collectedProtocolFees();
        assertEq(aaplFeesAfter, 0);
        assertEq(usdcFeesAfter, 0);
        assertEq(aaplStock.balanceOf(FEE_RECIPIENT), aaplFeesBefore);
        assertEq(usdcMock.balanceOf(FEE_RECIPIENT), usdcFeesBefore / 1e12);
    }

    function testSetStockMultiplierRequiresPausedStock() public {
        vm.prank(ADMIN);
        vm.expectRevert(abi.encodeWithSignature("ExpectedPause()"));
        stocksFactory.setStockMultiplier("AAPL", 2, 1);

        (uint256 numerator, uint256 denominator) = aaplStock.multiplier();
        assertEq(numerator, 1);
        assertEq(denominator, 1);

        applySplit("AAPL", 2, 1, AAPL_PRICE_FEED_ID, 0.5 ether);
        (numerator, denominator) = aaplStock.multiplier();
        assertEq(numerator, 2);
        assertEq(denominator, 1);
    }

    function testExactOutputCostsTheSameAsExactInputForAnEquivalentTrade()
        public
        feeCurve(0.1 ether, 0)
        liquidityMinted
    {
        uint256 stockOut = 5 ether;

        uint256 snap = vm.snapshotState();
        uint256 paid = aaplPool.swapExactOutput(
            true, stockOut, address(this), "", PRICE_DATA
        );
        vm.revertToState(snap);

        uint256 received = aaplPool.swapExactInput(
            true, paid, address(this), "", PRICE_DATA
        );

        assertGe(
            received,
            stockOut,
            "exact-output overcharged relative to exact-input"
        );
        assertApproxEqAbs(
            received,
            stockOut,
            2e12,
            "the two paths must price an identical trade identically"
        );
    }

    function testSwapExactOutputRevertsWhenFeeRateReachesOneHundredPercent()
        public
        feeCurve(1 ether, 0)
        liquidityMinted
    {
        vm.expectRevert(DclexPool.DclexPool__FeeRateTooHigh.selector);
        aaplPool.swapExactOutput(true, 1 ether, address(this), "", PRICE_DATA);
    }

    function _assertPathParity(uint256 stockOut) private {
        uint256 snap = vm.snapshotState();
        uint256 paid = aaplPool.swapExactOutput(
            true, stockOut, address(this), "", PRICE_DATA
        );
        vm.revertToState(snap);

        uint256 received = aaplPool.swapExactInput(
            true, paid, address(this), "", PRICE_DATA
        );

        assertGe(
            received,
            stockOut,
            "exact-output overcharged relative to exact-input"
        );
        assertApproxEqRel(
            received,
            stockOut,
            0.00002e18,
            "the two paths must price an identical trade identically"
        );
    }

    function testPathParityOnMildlySensitiveCurve()
        public
        feeCurve(0.03 ether, 0.01 ether)
        liquidityMinted
    {
        _assertPathParity(5 ether);
    }

    function testPathParityOnSteepCurve()
        public
        feeCurve(0.05 ether, 0.04 ether)
        liquidityMinted
    {
        _assertPathParity(20 ether);
    }

    function testPathParityOnImbalancedPoolSteepCurve()
        public
        feeCurve(0.05 ether, 0.04 ether)
        liquidityMinted
    {
        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.25 ether);
        _assertPathParity(5 ether);
    }

    function testAddLiquidityRevertsWhenCompositionExceedsBounds()
        public
        liquidityMinted
    {
        (uint256 stockReserve, uint256 stablecoinReserve) = aaplPool.getReserves();
        uint256 supply = aaplPool.totalSupply();
        uint256 lp = supply / 10;
        uint256 expectedStock = Math.mulDiv(lp, stockReserve, supply, Math.Rounding.Ceil);
        uint256 expectedStable = Math.ceilDiv(
            Math.mulDiv(lp, stablecoinReserve, supply, Math.Rounding.Ceil), 1e12
        );

        vm.expectRevert(DclexPool.DclexPool__ExcessiveInputAmount.selector);
        aaplPool.addLiquidity(lp, expectedStock - 1, type(uint256).max, block.timestamp);

        vm.expectRevert(DclexPool.DclexPool__ExcessiveInputAmount.selector);
        aaplPool.addLiquidity(lp, type(uint256).max, expectedStable - 1, block.timestamp);

        aaplPool.addLiquidity(lp, expectedStock, expectedStable, block.timestamp);
    }

    function testRemoveLiquidityRevertsWhenOutputBelowBounds()
        public
        liquidityMinted
    {
        uint256 lp = aaplPool.balanceOf(address(this)) / 10;
        (uint256 stockReserve, uint256 stablecoinReserve) = aaplPool.getReserves();
        uint256 supply = aaplPool.totalSupply();
        uint256 expectedStock = Math.mulDiv(lp, stockReserve, supply);
        uint256 expectedStable = Math.mulDiv(lp, stablecoinReserve, supply) / 1e12;

        vm.expectRevert(DclexPool.DclexPool__InsufficientOutputAmount.selector);
        aaplPool.removeLiquidity(lp, expectedStock + 1, 0, block.timestamp);

        vm.expectRevert(DclexPool.DclexPool__InsufficientOutputAmount.selector);
        aaplPool.removeLiquidity(lp, 0, expectedStable + 1, block.timestamp);

        aaplPool.removeLiquidity(lp, expectedStock, expectedStable, block.timestamp);
    }

    function testLiquidityFunctionsRespectDeadline() public liquidityMinted {
        uint256 past = block.timestamp - 1;

        vm.expectRevert(DclexPool.DclexPool__DeadlineExpired.selector);
        aaplPool.addLiquidity(1 ether, type(uint256).max, type(uint256).max, past);

        vm.expectRevert(DclexPool.DclexPool__DeadlineExpired.selector);
        aaplPool.removeLiquidity(1 ether, 0, 0, past);
    }

    function testAddLiquidityBoundsProtectAgainstFrontRunSwap()
        public
        feeCurve(0.1 ether, 0)
        liquidityMinted
    {
        (uint256 stockReserve, uint256 stablecoinReserve) = aaplPool.getReserves();
        uint256 supply = aaplPool.totalSupply();
        uint256 lp = supply / 10;
        uint256 intendedStock = Math.mulDiv(lp, stockReserve, supply, Math.Rounding.Ceil);
        uint256 intendedStable = Math.ceilDiv(
            Math.mulDiv(lp, stablecoinReserve, supply, Math.Rounding.Ceil), 1e12
        );

        aaplPool.swapExactInput(true, 2000e6, address(this), "", PRICE_DATA);

        vm.expectRevert(DclexPool.DclexPool__ExcessiveInputAmount.selector);
        aaplPool.addLiquidity(lp, intendedStock, intendedStable, block.timestamp);
    }

    function testConstructorRevertsOnInvalidStockDecimals() public {
        IPriceOracle oracle = helperConfig.getConfig().oracle;
        vm.expectRevert(DclexPool.DclexPool__InvalidStockDecimals.selector);
        new DclexPool(
            IStock(address(usdcMock)),
            IERC20(address(usdcMock)),
            oracle,
            0,
            0,
            0,
            POOL_ADMIN,
            FEE_RECIPIENT,
            POOL_ADMIN
        );
    }

    function testPoolOperationInProgressIsFalseAtRest() public liquidityMinted {
        assertFalse(aaplPool.poolOperationInProgress());

        aaplPool.swapExactInput(true, 10e6, address(this), "", PRICE_DATA);
        assertFalse(
            aaplPool.poolOperationInProgress(),
            "probe must clear once the operation returns"
        );
    }

    function testInitializeRejectsUnauthorizedCaller() public {
        address griefer = makeAddr("griefer");
        setupAccount(griefer);
        vm.prank(ADMIN);
        stocksFactory.forceMintStocks("AAPL", griefer, 1 ether);
        usdcMock.mint(griefer, 1e6);
        vm.startPrank(griefer);
        aaplStock.approve(address(aaplPool), 1 ether);
        usdcMock.approve(address(aaplPool), 1e6);
        vm.expectRevert(
            abi.encodeWithSignature(
                "AccessControlUnauthorizedAccount(address,bytes32)",
                griefer,
                aaplPool.INITIALIZER_ROLE()
            )
        );
        aaplPool.initialize(1 wei, 1, griefer, PRICE_DATA);
        vm.stopPrank();
    }

    function testInitializeRevokesTheSeedingRoleOnSuccess() public {
        bytes32 role = aaplPool.INITIALIZER_ROLE();
        assertTrue(aaplPool.hasRole(role, address(this)));
        aaplPool.initialize(1 ether, 1e6, address(this), PRICE_DATA);
        assertFalse(
            aaplPool.hasRole(role, address(this)),
            "seeding role must not survive a successful initialize"
        );
    }

    function testDrainedPoolIsReseedableOnlyAfterAdminRegrant() public {
        aaplPool.initialize(100 ether, 100e6, address(this), PRICE_DATA);
        aaplPool.removeLiquidity(aaplPool.totalSupply(), 0, 0, block.timestamp);

        vm.expectRevert(
            abi.encodeWithSignature(
                "AccessControlUnauthorizedAccount(address,bytes32)",
                address(this),
                aaplPool.INITIALIZER_ROLE()
            )
        );
        aaplPool.initialize(50 ether, 50e6, address(this), PRICE_DATA);

        _allowSeed(aaplPool, address(this));
        aaplPool.initialize(50 ether, 50e6, address(this), PRICE_DATA);
        assertGt(aaplPool.totalSupply(), 0);
    }

    /// The recipient is DID-verified but holds nothing and has approved nothing,
    /// so this also pins that the deposits come from the caller.
    function testInitializeMintsToRecipientNotCaller() public {
        address treasury = makeAddr("treasury");
        vm.prank(ADMIN);
        digitalIdentity.mintAdmin(treasury, 0, bytes32(0));

        uint256 lpBefore = aaplPool.balanceOf(address(this));
        uint256 stockBefore = aaplStock.balanceOf(address(this));
        uint256 usdcBefore = usdcMock.balanceOf(address(this));

        aaplPool.initialize(1 ether, 1e6, treasury, PRICE_DATA);

        assertEq(aaplPool.balanceOf(address(this)), lpBefore, "caller must hold no LP");
        assertGt(aaplPool.balanceOf(treasury), 0, "recipient must hold the genesis LP");
        assertEq(aaplStock.balanceOf(address(this)), stockBefore - 1 ether, "caller pays the stock leg");
        assertEq(usdcMock.balanceOf(address(this)), usdcBefore - 1e6, "caller pays the stablecoin leg");
    }

    function testInitializeRejectsRecipientWithoutDID() public {
        vm.expectRevert(InvalidDID.selector);
        aaplPool.initialize(1 ether, 1e6, makeAddr("no_did_treasury"), PRICE_DATA);
    }

    function testInitializeRevokesTheRoleFromEveryHolderNotJustTheCaller() public {
        address stray = makeAddr("stray_initializer");
        _allowSeed(aaplPool, stray);
        bytes32 role = aaplPool.INITIALIZER_ROLE();
        assertTrue(aaplPool.hasRole(role, stray));

        aaplPool.initialize(1 ether, 1e6, address(this), PRICE_DATA);

        assertFalse(aaplPool.hasRole(role, address(this)), "the CALLER must lose the seeding role");
        assertFalse(aaplPool.hasRole(role, stray), "a stray grantee must lose it too");
    }

    function testInitializeRejectsZeroRecipient() public {
        vm.expectRevert(DclexPool.DclexPool__ZeroAddress.selector);
        aaplPool.initialize(1 ether, 1e6, address(0), PRICE_DATA);
    }

    modifier devCurve() {
        _redeployAaplWithLiquidity(0.0025 ether, 0.002 ether);
        _;
    }

    function _impliedBuyRate(uint256 usdcIn) private returns (uint256) {
        uint256 snap = vm.snapshotState();
        uint256 received = aaplPool.swapExactInput(
            true, usdcIn, address(this), "", PRICE_DATA
        );
        vm.revertToState(snap);
        uint256 gross = usdcIn * 1e12;
        return 1e18 - Math.mulDiv(received, 1e18, gross);
    }

    function testBuyFeeRateNeverFallsAsTheTradeGrows() public devCurve {
        uint256 small = _impliedBuyRate(4000e6);
        uint256 big = _impliedBuyRate(4995e6);

        assertGe(big, small, "a larger buy was charged a lower rate");
    }

    function testBuyFeeRateHoldsUpShortOfSaturation() public devCurve {
        assertGt(
            _impliedBuyRate(4985e6),
            0.03 ether,
            "fee collapsed without the seed saturating"
        );
    }

    function testReserveDrainingBuyIsNotChargedTheDustRate() public devCurve {
        uint256 dust = _impliedBuyRate(1e6);

        assertGt(
            _impliedBuyRate(4995e6),
            dust * 4,
            "a buy taking most of the reserve paid the dust rate"
        );
    }

    function testPathParityAtSizeOnDevCurve() public devCurve {
        _assertPathParity(4500 ether);
    }

    function testOrdinaryBuysAreUnchangedByTheSolver() public devCurve {
        uint256 rate = _impliedBuyRate(100e6);

        assertApproxEqAbs(
            rate,
            2540710513170303,
            1e7,
            "an ordinary buy moved by more than a rounding step"
        );
    }

    function testProtocolCutRaisesTheRateOnTheDerivedLeg()
        public
        feeCurveAndProtocolFee(0.0025 ether, 0.002 ether, 0.15 ether)
        nvdaFeeCurve(0.0025 ether, 0.002 ether)
        liquidityMinted
    {
        uint256 withCut = aaplPool.swapExactInput(
            true, 1000e6, address(this), "", PRICE_DATA
        );
        uint256 withoutCut = nvdaPool.swapExactInput(
            true, 1000e6, address(this), "", PRICE_DATA
        );

        assertLt(
            withCut,
            withoutCut,
            "the protocol cut leaving the reserves was not priced in"
        );
    }

    function testSellLegsAreExactInverses()
        public
        feeCurve(0.03 ether, 0.01 ether)
        liquidityMinted
    {
        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.5 ether);
        uint256 stockIn = (0.6 ether * aaplStock.balanceOf(address(aaplPool))) / 1e18;

        uint256 snap = vm.snapshotState();
        uint256 usdcOut = aaplPool.swapExactInput(
            false, stockIn, address(this), "", PRICE_DATA
        );
        vm.revertToState(snap);

        uint256 paidStock = aaplPool.swapExactOutput(
            false, usdcOut, address(this), "", PRICE_DATA
        );

        assertApproxEqRel(paidStock, stockIn, 0.000001e18, "sell legs are not inverses");
    }

    function testSellExactOutputPricesAnImbalancedPoolInsteadOfRefusingIt()
        public
        devCurve
    {
        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.667 ether);

        uint256 paid = aaplPool.swapExactOutput(
            false, 2500e6, address(this), "", PRICE_DATA
        );

        assertGt(paid, 2500 ether, "took less than the oracle value");
        assertLt(paid, 2600 ether, "rate far above the self-consistent one");
    }

    function testProtocolCutMakesExactOutputTheCheaperBuyEntryPoint()
        public
        feeCurveAndProtocolFee(0.0025 ether, 0.002 ether, 0.15 ether)
        liquidityMinted
    {
        uint256 stockOut = 500 ether;

        uint256 snap = vm.snapshotState();
        uint256 paid = aaplPool.swapExactOutput(
            true, stockOut, address(this), "", PRICE_DATA
        );
        vm.revertToState(snap);
        uint256 received = aaplPool.swapExactInput(
            true, paid, address(this), "", PRICE_DATA
        );

        assertLt(
            received,
            stockOut,
            "exact-output is expected to be the cheaper buy once a cut is taken"
        );
        assertApproxEqRel(received, stockOut, 0.0002e18, "divergence beyond the fee-token split");
    }

    function testSlowConvergingSellIsServedNotRefused() public devCurve {
        setPoolStocksProportion(aaplPool, AAPL_PRICE_FEED_ID, 0.8 ether);

        uint256 paid = aaplPool.swapExactOutput(
            false, 1600e6, address(this), "", PRICE_DATA
        );

        assertGt(paid, 1600 ether, "took less than the oracle value");
    }

    function testProtocolCutLowersTheRateOnTheDerivedSellLeg()
        public
        feeCurveAndProtocolFee(0.0025 ether, 0.002 ether, 0.15 ether)
        nvdaFeeCurve(0.0025 ether, 0.002 ether)
        liquidityMinted
    {
        uint256 withCut = aaplPool.swapExactOutput(
            false, 1000e6, address(this), "", PRICE_DATA
        );
        uint256 withoutCut = nvdaPool.swapExactOutput(
            false, 1000e6, address(this), "", PRICE_DATA
        );

        assertLt(
            withCut,
            withoutCut,
            "the protocol cut leaving the reserves was not priced in"
        );
    }

    function testTheOnlyAdminCannotRenounceTheAdminRole() public {
        bytes32 role = aaplPool.DEFAULT_ADMIN_ROLE();
        vm.expectRevert(DclexPool.DclexPool__CannotRemoveLastAdmin.selector);
        vm.prank(POOL_ADMIN);
        aaplPool.renounceRole(role, POOL_ADMIN);
        assertTrue(aaplPool.hasRole(role, POOL_ADMIN));
        assertEq(aaplPool.getRoleMemberCount(role), 1);
    }

    function testTheOnlyAdminCannotBeRevoked() public {
        bytes32 role = aaplPool.DEFAULT_ADMIN_ROLE();
        vm.expectRevert(DclexPool.DclexPool__CannotRemoveLastAdmin.selector);
        vm.prank(POOL_ADMIN);
        aaplPool.revokeRole(role, POOL_ADMIN);
        assertTrue(aaplPool.hasRole(role, POOL_ADMIN));
        assertEq(aaplPool.getRoleMemberCount(role), 1);
    }

    function testOneOfTwoAdminsCanRenounceButNotTheLastOne() public {
        bytes32 role = aaplPool.DEFAULT_ADMIN_ROLE();
        address secondAdmin = makeAddr("second_pool_admin");
        vm.prank(POOL_ADMIN);
        aaplPool.grantRole(role, secondAdmin);

        vm.prank(secondAdmin);
        aaplPool.renounceRole(role, secondAdmin);
        assertFalse(aaplPool.hasRole(role, secondAdmin));
        assertEq(aaplPool.getRoleMemberCount(role), 1);

        vm.expectRevert(DclexPool.DclexPool__CannotRemoveLastAdmin.selector);
        vm.prank(POOL_ADMIN);
        aaplPool.renounceRole(role, POOL_ADMIN);
    }

    function testTheAdminRoleCannotBeGrantedToTheZeroAddress() public {
        bytes32 role = aaplPool.DEFAULT_ADMIN_ROLE();
        vm.expectRevert(DclexPool.DclexPool__ZeroAddress.selector);
        vm.prank(POOL_ADMIN);
        aaplPool.grantRole(role, address(0));
        assertEq(aaplPool.getRoleMemberCount(role), 1);
    }

    function testOneOfTwoAdminsCanBeRevokedButNotTheLastOne() public {
        bytes32 role = aaplPool.DEFAULT_ADMIN_ROLE();
        address secondAdmin = makeAddr("second_pool_admin");
        vm.startPrank(POOL_ADMIN);
        aaplPool.grantRole(role, secondAdmin);
        aaplPool.revokeRole(role, secondAdmin);
        assertFalse(aaplPool.hasRole(role, secondAdmin));
        assertEq(aaplPool.getRoleMemberCount(role), 1);

        vm.expectRevert(DclexPool.DclexPool__CannotRemoveLastAdmin.selector);
        aaplPool.revokeRole(role, POOL_ADMIN);
        vm.stopPrank();
    }

    function testAdminHandoverMovesFeeControlAndProtectsTheNewAdmin()
        public
        feeCurveAndProtocolFee(0.1 ether, 0, 0.1 ether)
        liquidityMinted
    {
        bytes32 role = aaplPool.DEFAULT_ADMIN_ROLE();
        address newAdmin = makeAddr("new_pool_admin");
        aaplPool.swapExactOutput(false, 300e6, address(this), "", PRICE_DATA);

        vm.startPrank(POOL_ADMIN);
        aaplPool.grantRole(role, newAdmin);
        aaplPool.renounceRole(role, POOL_ADMIN);
        vm.stopPrank();
        assertEq(aaplPool.getRoleMemberCount(role), 1);
        assertEq(aaplPool.getRoleMember(role, 0), newAdmin);

        vm.expectRevert(
            abi.encodeWithSignature(
                "AccessControlUnauthorizedAccount(address,bytes32)",
                POOL_ADMIN,
                role
            )
        );
        vm.prank(POOL_ADMIN);
        aaplPool.withdrawCollectedProtocolFees();

        (uint256 stockFees, ) = aaplPool.collectedProtocolFees();
        uint256 recipientBefore = aaplStock.balanceOf(FEE_RECIPIENT);
        vm.prank(newAdmin);
        aaplPool.withdrawCollectedProtocolFees();
        assertEq(aaplStock.balanceOf(FEE_RECIPIENT) - recipientBefore, stockFees);

        vm.expectRevert(DclexPool.DclexPool__CannotRemoveLastAdmin.selector);
        vm.prank(newAdmin);
        aaplPool.renounceRole(role, newAdmin);
    }

    function testSwapExactInputRevertsOnAZeroPriceUpdate() public liquidityMinted {
        bytes[] memory priceData = new bytes[](1);
        priceData[0] = priceOracle.getUpdatePriceData(AAPL_PRICE_FEED_ID, 0);

        vm.expectRevert(DclexPool.DclexPool__InvalidPriceOrExponent.selector);
        aaplPool.swapExactInput(true, 10e6, address(this), "", priceData);

        vm.expectRevert(DclexPool.DclexPool__InvalidPriceOrExponent.selector);
        aaplPool.swapExactInput(false, 10 ether, address(this), "", priceData);
    }

    function testSwapExactOutputRevertsOnAZeroPriceUpdate() public liquidityMinted {
        bytes[] memory priceData = new bytes[](1);
        priceData[0] = priceOracle.getUpdatePriceData(AAPL_PRICE_FEED_ID, 0);

        vm.expectRevert(DclexPool.DclexPool__InvalidPriceOrExponent.selector);
        aaplPool.swapExactOutput(true, 10 ether, address(this), "", priceData);

        vm.expectRevert(DclexPool.DclexPool__InvalidPriceOrExponent.selector);
        aaplPool.swapExactOutput(false, 10e6, address(this), "", priceData);
    }

    function testInitializeRevertsOnAZeroPrice() public {
        updatePrice(AAPL_PRICE_FEED_ID, 0);
        vm.expectRevert(DclexPool.DclexPool__InvalidPriceOrExponent.selector);
        aaplPool.initialize(1 ether, 1e6, address(this), PRICE_DATA);
        assertEq(aaplPool.totalSupply(), 0);
    }

    function testZeroPriceLeavesTheRatioBasedLiquidityPathsOpen() public liquidityMinted {
        updatePrice(AAPL_PRICE_FEED_ID, 0);
        vm.expectRevert(DclexPool.DclexPool__InvalidPriceOrExponent.selector);
        aaplPool.swapExactInput(true, 10e6, address(this), "", PRICE_DATA);

        aaplPool.addLiquidity(100 ether, type(uint256).max, type(uint256).max, block.timestamp);
        assertEq(aaplPool.balanceOf(address(this)), 100 ether);
        aaplPool.removeLiquidity(100 ether, 0, 0, block.timestamp);
        assertEq(aaplPool.balanceOf(address(this)), 0);
    }

    function testZeroPriceRevertsCleanlyEvenWithAnExponentTooLargeToScale() public {
        updateRawPrice(AAPL_PRICE_FEED_ID, 0, -100);
        vm.expectRevert(DclexPool.DclexPool__InvalidPriceOrExponent.selector);
        aaplPool.initialize(1 ether, 1e6, address(this), PRICE_DATA);
    }

    function testAPositivePriceWithAnExponentTooLargeToScaleRevertsCleanly() public {
        updateRawPrice(AAPL_PRICE_FEED_ID, type(int64).max, -96);
        vm.expectRevert(DclexPool.DclexPool__InvalidPriceOrExponent.selector);
        aaplPool.initialize(1 ether, 1e6, address(this), PRICE_DATA);

        updateRawPrice(AAPL_PRICE_FEED_ID, 1, -255);
        vm.expectRevert(DclexPool.DclexPool__InvalidPriceOrExponent.selector);
        aaplPool.initialize(1 ether, 1e6, address(this), PRICE_DATA);

        updateRawPrice(AAPL_PRICE_FEED_ID, type(int64).max, -77);
        vm.expectRevert(DclexPool.DclexPool__InvalidPriceOrExponent.selector);
        aaplPool.initialize(1 ether, 1e6, address(this), PRICE_DATA);
    }

    function testInitializeRevertsOnAPriceThatScalesToZero() public {
        updateRawPrice(AAPL_PRICE_FEED_ID, 9, -19);
        vm.expectRevert(DclexPool.DclexPool__InvalidPriceOrExponent.selector);
        aaplPool.initialize(1 ether, 1e6, address(this), PRICE_DATA);

        updateRawPrice(AAPL_PRICE_FEED_ID, 10, -19);
        aaplPool.initialize(1 ether, 1e6, address(this), PRICE_DATA);
        assertEq(aaplPool.totalSupply(), 1e18 + 1);
    }

    function testSwapRevertsOnAPriceThatScalesToZero() public liquidityMinted {
        updateRawPrice(AAPL_PRICE_FEED_ID, 9, -19);
        vm.expectRevert(DclexPool.DclexPool__InvalidPriceOrExponent.selector);
        aaplPool.swapExactInput(true, 10e6, address(this), "", PRICE_DATA);

        vm.expectRevert(DclexPool.DclexPool__InvalidPriceOrExponent.selector);
        aaplPool.swapExactOutput(false, 10e6, address(this), "", PRICE_DATA);

        updateRawPrice(AAPL_PRICE_FEED_ID, 1, 0);
        uint256 stockOut = aaplPool.swapExactInput(
            true, 10e6, address(this), "", PRICE_DATA
        );
        assertEq(stockOut, 10 ether);
    }
}
