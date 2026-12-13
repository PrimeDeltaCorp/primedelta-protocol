// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.26;

import {Test, console} from "forge-std/Test.sol";
import {Vm} from "forge-std/Vm.sol";
import {FIOracle} from "../src/FIOracle.sol";
import {IPriceOracle} from "../src/IPriceOracle.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {IERC1271} from "@openzeppelin/contracts/interfaces/IERC1271.sol";

contract ERC1271PriceSigner is IERC1271 {
    address internal immutable key;

    constructor(address key_) {
        key = key_;
    }

    function isValidSignature(bytes32 hash, bytes calldata signature) external view returns (bytes4) {
        (bytes memory inner, ) = abi.decode(signature, (bytes, bytes));
        (address recovered, ECDSA.RecoverError err, ) = ECDSA.tryRecover(hash, inner);
        return err == ECDSA.RecoverError.NoError && recovered == key ? IERC1271.isValidSignature.selector : bytes4(0xffffffff);
    }
}

contract RevertingPriceSigner {
    function isValidSignature(bytes32, bytes calldata) external pure returns (bytes4) {
        revert("no");
    }
}

contract FIOracleTest is Test {
    event PriceUpdated(
        bytes32 indexed feedId,
        int64 price,
        int32 expo,
        uint64 publishTime
    );

    FIOracle internal oracle;
    uint256 internal signerKey = 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80;
    address internal signer;
    address internal admin = makeAddr("admin");
    bytes32 internal constant AAPL_FEED_ID = bytes32(uint256(1));

    function setUp() public {
        signer = vm.addr(signerKey);
        oracle = new FIOracle(signer, admin);
    }

    function _signPrice(
        bytes32 feedId,
        int64 price,
        int32 expo,
        uint64 publishTime
    ) internal view returns (bytes memory) {
        return
            _signPriceFor(
                address(oracle),
                feedId,
                price,
                expo,
                publishTime
            );
    }

    function _signPriceFor(
        address oracleAddr,
        bytes32 feedId,
        int64 price,
        int32 expo,
        uint64 publishTime
    ) internal view returns (bytes memory) {
        bytes32 messageHash = keccak256(
            abi.encodePacked(
                oracleAddr,
                feedId,
                price,
                expo,
                publishTime
            )
        );
        bytes32 ethSignedHash = _toEthSignedMessageHash(messageHash);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(signerKey, ethSignedHash);
        return abi.encodePacked(feedId, price, expo, publishTime, r, s, v);
    }

    function _toEthSignedMessageHash(bytes32 hash) internal pure returns (bytes32) {
        return keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", hash));
    }

    function _updatePrice(
        bytes32 feedId,
        int64 price,
        int32 expo,
        uint64 publishTime
    ) internal {
        bytes[] memory updateData = new bytes[](1);
        updateData[0] = _signPrice(feedId, price, expo, publishTime);
        oracle.updatePriceFeeds(updateData);
    }

    function testUpdateAndReadPrice() public {
        _updatePrice(AAPL_FEED_ID, 15230000000, -8, uint64(block.timestamp));

        IPriceOracle.Price memory p = oracle.getPriceNoOlderThan(AAPL_FEED_ID, 60);
        assertEq(p.price, 15230000000);
        assertEq(p.expo, -8);
        assertEq(p.publishTime, uint64(block.timestamp));
    }

    function testRejectsInvalidSignature() public {
        uint256 wrongKey = 0xdead;
        address wrongSigner = vm.addr(wrongKey);

        bytes32 messageHash = keccak256(
            abi.encodePacked(
                address(oracle),
                AAPL_FEED_ID,
                int64(100),
                int32(-8),
                uint64(block.timestamp)
            )
        );
        bytes32 ethSignedHash = _toEthSignedMessageHash(messageHash);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(wrongKey, ethSignedHash);

        bytes[] memory updateData = new bytes[](1);
        updateData[0] = abi.encodePacked(AAPL_FEED_ID, int64(100), int32(-8), uint64(block.timestamp), r, s, v);

        vm.expectRevert(FIOracle.InvalidSignature.selector);
        oracle.updatePriceFeeds(updateData);
    }

    function testRejectsReplayFromAnotherOracleInstance() public {
        FIOracle otherOracle = new FIOracle(signer, admin);
        bytes[] memory updateData = new bytes[](1);
        updateData[0] = _signPriceFor(
            address(otherOracle),
            AAPL_FEED_ID,
            15230000000,
            -8,
            uint64(block.timestamp)
        );

        vm.expectRevert(FIOracle.InvalidSignature.selector);
        oracle.updatePriceFeeds(updateData);
    }

    function testAcceptsPriceSignedOnAnotherChain() public {
        bytes[] memory updateData = new bytes[](1);
        updateData[0] = _signPrice(AAPL_FEED_ID, 15230000000, -8, uint64(block.timestamp));

        vm.chainId(block.chainid + 1);
        oracle.updatePriceFeeds(updateData);

        IPriceOracle.Price memory p = oracle.getPriceNoOlderThan(AAPL_FEED_ID, 60);
        assertEq(p.price, 15230000000);
    }

    function testAcceptsBackendSignerVector() public {
        address oracleAddr = 0x43f9008993c42387E3bB60d4b12ca3B00105baA1;
        deployCodeTo("FIOracle.sol:FIOracle", abi.encode(signer, admin), oracleAddr);
        vm.warp(1765584000);
        bytes[] memory updateData = new bytes[](1);
        updateData[0] = hex"49f6b65cb1de6b10eaf75e7c03ca029c306d0357e91b5311b175084a5ad5568800000002540be400fffffff800000000693cac80c453dd7457cc839043f26fd4d34c43c9f86cdfae862d128316281ab72d4462926c7cd13b9198ebe0e4ea096e96358eb28784248b0a47ddeb1d544099794935e21b";

        FIOracle(oracleAddr).updatePriceFeeds(updateData);

        IPriceOracle.Price memory p = FIOracle(oracleAddr).getPriceNoOlderThan(
            0x49f6b65cb1de6b10eaf75e7c03ca029c306d0357e91b5311b175084a5ad55688,
            60
        );
        assertEq(p.price, 10000000000);
        assertEq(p.expo, -8);
    }

    function testRejectsWhenContractSignerReverts() public {
        RevertingPriceSigner contractSigner = new RevertingPriceSigner();
        vm.prank(admin);
        oracle.setTrustedSigner(address(contractSigner));

        bytes[] memory updateData = new bytes[](1);
        updateData[0] = _signPrice(AAPL_FEED_ID, 100, -8, uint64(block.timestamp));

        vm.expectRevert(FIOracle.InvalidSignature.selector);
        oracle.updatePriceFeeds(updateData);
    }

    function testRejectsInvalidDataLength() public {
        bytes[] memory updateData = new bytes[](1);
        updateData[0] = hex"deadbeef";

        vm.expectRevert(FIOracle.InvalidUpdateData.selector);
        oracle.updatePriceFeeds(updateData);
    }

    function testRejectsBlobWithoutSignature() public {
        bytes[] memory updateData = new bytes[](1);
        updateData[0] = abi.encodePacked(AAPL_FEED_ID, int64(100), int32(-8), uint64(block.timestamp));

        vm.expectRevert(FIOracle.InvalidUpdateData.selector);
        oracle.updatePriceFeeds(updateData);
    }

    function testRejectsVrsOrderedSignature() public {
        bytes32 messageHash = keccak256(
            abi.encodePacked(address(oracle), AAPL_FEED_ID, int64(100), int32(-8), uint64(block.timestamp))
        );
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(signerKey, _toEthSignedMessageHash(messageHash));
        bytes[] memory updateData = new bytes[](1);
        updateData[0] = abi.encodePacked(AAPL_FEED_ID, int64(100), int32(-8), uint64(block.timestamp), v, r, s);

        vm.expectRevert(FIOracle.InvalidSignature.selector);
        oracle.updatePriceFeeds(updateData);
    }

    function testAcceptsLongSignatureFromContractSigner() public {
        ERC1271PriceSigner contractSigner = new ERC1271PriceSigner(signer);
        vm.prank(admin);
        oracle.setTrustedSigner(address(contractSigner));

        bytes32 messageHash = keccak256(
            abi.encodePacked(address(oracle), AAPL_FEED_ID, int64(15230000000), int32(-8), uint64(block.timestamp))
        );
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(signerKey, _toEthSignedMessageHash(messageHash));
        bytes memory signature = abi.encode(abi.encodePacked(r, s, v), new bytes(2420));
        bytes[] memory updateData = new bytes[](1);
        updateData[0] = abi.encodePacked(AAPL_FEED_ID, int64(15230000000), int32(-8), uint64(block.timestamp), signature);

        oracle.updatePriceFeeds(updateData);

        assertEq(oracle.getPriceNoOlderThan(AAPL_FEED_ID, 60).price, 15230000000);
    }

    function testRejectsContractSignerThatDoesNotApprove() public {
        ERC1271PriceSigner contractSigner = new ERC1271PriceSigner(makeAddr("other key"));
        vm.prank(admin);
        oracle.setTrustedSigner(address(contractSigner));

        bytes32 messageHash = keccak256(
            abi.encodePacked(address(oracle), AAPL_FEED_ID, int64(100), int32(-8), uint64(block.timestamp))
        );
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(signerKey, _toEthSignedMessageHash(messageHash));
        bytes[] memory updateData = new bytes[](1);
        updateData[0] = abi.encodePacked(
            AAPL_FEED_ID, int64(100), int32(-8), uint64(block.timestamp), abi.encode(abi.encodePacked(r, s, v), "")
        );

        vm.expectRevert(FIOracle.InvalidSignature.selector);
        oracle.updatePriceFeeds(updateData);
    }

    function testRejectsStalePriceRead() public {
        _updatePrice(AAPL_FEED_ID, 15230000000, -8, uint64(block.timestamp));

        skip(61);

        vm.expectRevert(IPriceOracle.StalePrice.selector);
        oracle.getPriceNoOlderThan(AAPL_FEED_ID, 60);
    }

    function testRejectsPriceFeedNotFound() public {
        vm.expectRevert(IPriceOracle.PriceFeedNotFound.selector);
        oracle.getPriceNoOlderThan(AAPL_FEED_ID, 60);
    }

    function testAcceptsPublishTimeWithinClockSkew() public {
        uint64 future = uint64(block.timestamp + oracle.MAX_CLOCK_SKEW());
        _updatePrice(AAPL_FEED_ID, 15230000000, -8, future);

        IPriceOracle.Price memory p = oracle.getPriceNoOlderThan(AAPL_FEED_ID, 60);
        assertEq(p.publishTime, future);
    }

    function testRejectsPublishTimeBeyondClockSkew() public {
        uint64 tooFar = uint64(block.timestamp + oracle.MAX_CLOCK_SKEW() + 1);
        bytes[] memory updateData = new bytes[](1);
        updateData[0] = _signPrice(AAPL_FEED_ID, 15230000000, -8, tooFar);

        vm.expectRevert(FIOracle.FuturePublishTime.selector);
        oracle.updatePriceFeeds(updateData);
    }

    function testIgnoresOlderPublishTime() public {
        _updatePrice(AAPL_FEED_ID, 15230000000, -8, uint64(block.timestamp));

        // Try updating with older timestamp — should be silently ignored
        _updatePrice(AAPL_FEED_ID, 99999999, -8, uint64(block.timestamp - 1));

        IPriceOracle.Price memory p = oracle.getPriceNoOlderThan(AAPL_FEED_ID, 60);
        assertEq(p.price, 15230000000);
    }

    function testAcceptsNewerPublishTime() public {
        _updatePrice(AAPL_FEED_ID, 15230000000, -8, uint64(block.timestamp));

        skip(1);
        _updatePrice(AAPL_FEED_ID, 16000000000, -8, uint64(block.timestamp));

        IPriceOracle.Price memory p = oracle.getPriceNoOlderThan(AAPL_FEED_ID, 60);
        assertEq(p.price, 16000000000);
    }

    function testSameInstanceReplayCannotSuppressNewerGenuineUpdate() public {
        uint64 t = uint64(block.timestamp);

        bytes[] memory blob = new bytes[](1);
        blob[0] = _signPrice(AAPL_FEED_ID, 15230000000, -8, t);
        oracle.updatePriceFeeds(blob);

        skip(5);
        oracle.updatePriceFeeds(blob);

        IPriceOracle.Price memory pinned = oracle.getPriceNoOlderThan(AAPL_FEED_ID, 60);
        assertEq(pinned.price, 15230000000);
        assertEq(pinned.publishTime, t);

        _updatePrice(AAPL_FEED_ID, 16000000000, -8, t + 1);

        IPriceOracle.Price memory fresh = oracle.getPriceNoOlderThan(AAPL_FEED_ID, 60);
        assertEq(fresh.price, 16000000000);
        assertEq(fresh.publishTime, t + 1);
    }

    function testBatchUpdate() public {
        bytes32 nvdaFeedId = bytes32(uint256(2));

        bytes[] memory updateData = new bytes[](2);
        updateData[0] = _signPrice(AAPL_FEED_ID, 15230000000, -8, uint64(block.timestamp));
        updateData[1] = _signPrice(nvdaFeedId, 87500000000, -8, uint64(block.timestamp));

        oracle.updatePriceFeeds(updateData);

        IPriceOracle.Price memory aaplPrice = oracle.getPriceNoOlderThan(AAPL_FEED_ID, 60);
        IPriceOracle.Price memory nvdaPrice = oracle.getPriceNoOlderThan(nvdaFeedId, 60);
        assertEq(aaplPrice.price, 15230000000);
        assertEq(nvdaPrice.price, 87500000000);
    }

    function testUpdateEmitsPriceUpdated() public {
        vm.warp(1_700_000_000);
        uint64 t = uint64(block.timestamp) + 1;

        vm.expectEmit(address(oracle));
        emit PriceUpdated(AAPL_FEED_ID, 15230000000, -8, t);
        _updatePrice(AAPL_FEED_ID, 15230000000, -8, t);
    }

    function testSkippedUpdateEmitsNoPriceUpdated() public {
        vm.warp(1_700_000_000);
        uint64 t = uint64(block.timestamp) - 10;

        vm.expectEmit(address(oracle));
        emit PriceUpdated(AAPL_FEED_ID, 15230000000, -8, t);
        _updatePrice(AAPL_FEED_ID, 15230000000, -8, t);

        vm.recordLogs();
        _updatePrice(AAPL_FEED_ID, 99999999, -8, t - 20);
        _updatePrice(AAPL_FEED_ID, 16000000000, -8, t);
        assertEq(vm.getRecordedLogs().length, 0);
    }

    function testBatchUpdateEmitsPriceUpdatedPerStoredFeed() public {
        vm.warp(1_700_000_000);
        bytes32 nvdaFeedId = bytes32(uint256(2));
        uint64 t = uint64(block.timestamp) - 10;
        uint64 ahead = uint64(block.timestamp) + 1;

        bytes[] memory updateData = new bytes[](3);
        updateData[0] = _signPrice(AAPL_FEED_ID, 15230000000, -8, t);
        updateData[1] = _signPrice(nvdaFeedId, 87500000000, -8, ahead);
        updateData[2] = _signPrice(AAPL_FEED_ID, 99999999, -8, t - 5);

        vm.recordLogs();
        oracle.updatePriceFeeds(updateData);
        Vm.Log[] memory logs = vm.getRecordedLogs();

        assertEq(logs.length, 2);
        _assertPriceUpdatedLog(logs[0], AAPL_FEED_ID, 15230000000, -8, t);
        _assertPriceUpdatedLog(logs[1], nvdaFeedId, 87500000000, -8, ahead);
    }

    function _assertPriceUpdatedLog(
        Vm.Log memory log,
        bytes32 feedId,
        int64 price,
        int32 expo,
        uint64 publishTime
    ) internal view {
        assertEq(log.emitter, address(oracle));
        assertEq(log.topics.length, 2);
        assertEq(log.topics[0], PriceUpdated.selector);
        assertEq(log.topics[1], feedId);
        (int64 loggedPrice, int32 loggedExpo, uint64 loggedPublishTime) = abi
            .decode(log.data, (int64, int32, uint64));
        assertEq(loggedPrice, price);
        assertEq(loggedExpo, expo);
        assertEq(loggedPublishTime, publishTime);
    }

    function testGetUpdateFeeReturnsZeroByDefault() public view {
        bytes[] memory updateData = new bytes[](3);
        assertEq(oracle.getUpdateFee(updateData), 0);
    }

    function testGetUpdateFeeIsFlatPerCall() public {
        vm.prank(admin);
        oracle.setPricePerUpdate(1 gwei);

        bytes[] memory one = new bytes[](1);
        bytes[] memory three = new bytes[](3);
        assertEq(oracle.getUpdateFee(one), 1 gwei);
        assertEq(oracle.getUpdateFee(three), 1 gwei);
    }

    function testUpdateRevertsWhenValueBelowFee() public {
        vm.prank(admin);
        oracle.setPricePerUpdate(1 gwei);

        bytes[] memory updateData = new bytes[](1);
        updateData[0] = _signPrice(AAPL_FEED_ID, 1e10, -8, uint64(block.timestamp));

        vm.expectRevert(FIOracle.InsufficientFee.selector);
        oracle.updatePriceFeeds{value: 0.5 gwei}(updateData);
    }

    function testUpdateForwardsFeeToRecipientAndRefundsExcess() public {
        address payer = makeAddr("payer");
        address recipient = makeAddr("recipient");
        vm.startPrank(admin);
        oracle.setPricePerUpdate(1 gwei);
        oracle.setFeeRecipient(recipient);
        vm.stopPrank();

        bytes[] memory updateData = new bytes[](2);
        updateData[0] = _signPrice(AAPL_FEED_ID, 1e10, -8, uint64(block.timestamp));
        updateData[1] = _signPrice(bytes32(uint256(2)), 2e10, -8, uint64(block.timestamp));

        vm.deal(payer, 10 gwei);
        vm.prank(payer);
        oracle.updatePriceFeeds{value: 5 gwei}(updateData);

        assertEq(recipient.balance, 1 gwei);
        assertEq(payer.balance, 9 gwei); // flat fee per call: started with 10, paid 1 fee, sent 5, got 4 back
    }

    function testAdminCanChangePricePerUpdate() public {
        vm.prank(admin);
        oracle.setPricePerUpdate(42);
        assertEq(oracle.pricePerUpdate(), 42);
    }

    function testNonAdminCannotChangePricePerUpdate() public {
        address nobody = makeAddr("nobody");
        vm.prank(nobody);
        vm.expectRevert();
        oracle.setPricePerUpdate(42);
    }

    function testAdminCanChangeFeeRecipient() public {
        address newRecipient = makeAddr("newRecipient");
        vm.prank(admin);
        oracle.setFeeRecipient(newRecipient);
        assertEq(oracle.feeRecipient(), newRecipient);
    }

    function testNonAdminCannotChangeFeeRecipient() public {
        address nobody = makeAddr("nobody");
        address newRecipient = makeAddr("newRecipient");
        vm.prank(nobody);
        vm.expectRevert();
        oracle.setFeeRecipient(newRecipient);
    }

    function testSetFeeRecipientRejectsZeroAddress() public {
        vm.prank(admin);
        vm.expectRevert(FIOracle.InvalidFeeRecipient.selector);
        oracle.setFeeRecipient(address(0));
    }

    function testAdminCanChangeSigner() public {
        address newSigner = makeAddr("newSigner");
        vm.prank(admin);
        oracle.setTrustedSigner(newSigner);
        assertEq(oracle.trustedSigner(), newSigner);
    }

    function testNonAdminCannotChangeSigner() public {
        address nobody = makeAddr("nobody");
        vm.prank(nobody);
        vm.expectRevert();
        oracle.setTrustedSigner(nobody);
    }

    function testSetTrustedSignerRejectsZeroAddress() public {
        vm.prank(admin);
        vm.expectRevert(FIOracle.InvalidTrustedSigner.selector);
        oracle.setTrustedSigner(address(0));
    }

    function testConstructorRejectsZeroTrustedSigner() public {
        vm.expectRevert(FIOracle.InvalidTrustedSigner.selector);
        new FIOracle(address(0), admin);
    }

    function testClockSkewDoesNotWidenTheStalenessWindow() public {
        uint64 future = uint64(block.timestamp + oracle.MAX_CLOCK_SKEW());
        _updatePrice(AAPL_FEED_ID, 15230000000, -8, future);

        skip(60);
        oracle.getPriceNoOlderThan(AAPL_FEED_ID, 60);

        skip(1);
        vm.expectRevert(IPriceOracle.StalePrice.selector);
        oracle.getPriceNoOlderThan(AAPL_FEED_ID, 60);
    }

    function testBackdatedPublishTimeStillAgesFromItself() public {
        skip(1000);
        uint64 backdated = uint64(block.timestamp - 20);
        _updatePrice(AAPL_FEED_ID, 15230000000, -8, backdated);

        skip(9);
        oracle.getPriceNoOlderThan(AAPL_FEED_ID, 30);

        skip(2);
        vm.expectRevert(IPriceOracle.StalePrice.selector);
        oracle.getPriceNoOlderThan(AAPL_FEED_ID, 30);
    }

    function testConstructorRejectsZeroAdmin() public {
        vm.expectRevert(FIOracle.InvalidFeeRecipient.selector);
        new FIOracle(signer, address(0));
    }
}
