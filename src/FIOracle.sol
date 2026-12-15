// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.39;

import {IPriceOracle} from "./IPriceOracle.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {SignatureChecker} from "@openzeppelin/contracts/utils/cryptography/SignatureChecker.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";
import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";

contract FIOracle is IPriceOracle, AccessControl {
    using MessageHashUtils for bytes32;

    error InvalidSignature();
    error InvalidUpdateData();
    error FuturePublishTime();
    error InsufficientFee();
    error FeeTransferFailed();
    error InvalidFeeRecipient();
    error InvalidTrustedSigner();

    // Real quote time sits ahead of block.timestamp during eth_call (Besu
    // simulates against the last mined block, ~10s stale + cross-node lag).
    uint256 public constant MAX_CLOCK_SKEW = 30 seconds;

    struct StoredPrice {
        int64 price;
        int32 expo;
        uint64 publishTime;
        uint64 observedAt;
    }

    address public trustedSigner;
    uint256 public pricePerUpdate;
    address public feeRecipient;
    mapping(bytes32 => StoredPrice) private priceFeeds;

    event TrustedSignerUpdated(address newSigner);
    event PricePerUpdateChanged(uint256 pricePerUpdate);
    event FeeRecipientChanged(address feeRecipient);
    event PriceUpdated(
        bytes32 indexed feedId,
        int64 price,
        int32 expo,
        uint64 publishTime
    );

    constructor(address _trustedSigner, address admin) {
        if (_trustedSigner == address(0)) revert InvalidTrustedSigner();
        if (admin == address(0)) revert InvalidFeeRecipient();
        trustedSigner = _trustedSigner;
        feeRecipient = admin;
        _grantRole(DEFAULT_ADMIN_ROLE, admin);
    }

    function setTrustedSigner(
        address _trustedSigner
    ) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (_trustedSigner == address(0)) revert InvalidTrustedSigner();
        trustedSigner = _trustedSigner;
        emit TrustedSignerUpdated(_trustedSigner);
    }

    function setPricePerUpdate(
        uint256 _pricePerUpdate
    ) external onlyRole(DEFAULT_ADMIN_ROLE) {
        pricePerUpdate = _pricePerUpdate;
        emit PricePerUpdateChanged(_pricePerUpdate);
    }

    function setFeeRecipient(
        address _feeRecipient
    ) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (_feeRecipient == address(0)) revert InvalidFeeRecipient();
        feeRecipient = _feeRecipient;
        emit FeeRecipientChanged(_feeRecipient);
    }

    /// @notice Updates price feeds with signed data from the trusted signer.
    /// @param updateData Each element: abi.encodePacked(feedId, price, expo, publishTime, signature)
    ///        feedId: bytes32 (32 bytes)
    ///        price: int64 (8 bytes)
    ///        expo: int32 (4 bytes)
    ///        publishTime: uint64 (8 bytes)
    ///        signature: the rest, an ECDSA signature by trustedSigner (65 bytes r ‖ s ‖ v)
    ///        or any non-empty signature its ERC-1271 isValidSignature accepts
    function updatePriceFeeds(
        bytes[] calldata updateData
    ) external payable override {
        uint256 fee = pricePerUpdate;
        if (msg.value < fee) {
            revert InsufficientFee();
        }
        for (uint256 i = 0; i < updateData.length; ++i) {
            _updateSingleFeed(updateData[i]);
        }
        if (fee > 0) {
            (bool sent, ) = feeRecipient.call{value: fee}("");
            if (!sent) revert FeeTransferFailed();
        }
        uint256 refund = msg.value - fee;
        if (refund > 0) {
            (bool refunded, ) = msg.sender.call{value: refund}("");
            if (!refunded) revert FeeTransferFailed();
        }
    }

    function getPriceNoOlderThan(
        bytes32 id,
        uint256 age
    ) external view override returns (Price memory) {
        StoredPrice memory p = priceFeeds[id];
        if (p.publishTime == 0) {
            revert PriceFeedNotFound();
        }
        if (block.timestamp - p.observedAt > age) {
            revert StalePrice();
        }
        return Price(p.price, p.expo, p.publishTime);
    }

    function getUpdateFee(
        bytes[] calldata
    ) external view override returns (uint256) {
        return pricePerUpdate;
    }

    function _updateSingleFeed(bytes calldata data) private {
        if (data.length <= 52) {
            revert InvalidUpdateData();
        }

        bytes32 feedId = bytes32(data[0:32]);
        int64 price = int64(uint64(bytes8(data[32:40])));
        int32 expo = int32(uint32(bytes4(data[40:44])));
        uint64 publishTime = uint64(bytes8(data[44:52]));

        if (publishTime > block.timestamp + MAX_CLOCK_SKEW) {
            revert FuturePublishTime();
        }

        if (publishTime <= priceFeeds[feedId].publishTime) {
            return;
        }

        bytes32 digest = keccak256(
            abi.encodePacked(
                address(this),
                feedId,
                price,
                expo,
                publishTime
            )
        ).toEthSignedMessageHash();
        bytes calldata signature = data[52:];
        (address recovered, ECDSA.RecoverError err, ) = ECDSA.tryRecoverCalldata(digest, signature);
        if (
            (err != ECDSA.RecoverError.NoError || recovered != trustedSigner) &&
            !SignatureChecker.isValidERC1271SignatureNowCalldata(trustedSigner, digest, signature)
        ) {
            revert InvalidSignature();
        }

        uint64 observedAt = publishTime < uint64(block.timestamp)
            ? publishTime
            : uint64(block.timestamp);
        emit PriceUpdated(feedId, price, expo, publishTime);
        priceFeeds[feedId] = StoredPrice(price, expo, publishTime, observedAt);
    }
}
