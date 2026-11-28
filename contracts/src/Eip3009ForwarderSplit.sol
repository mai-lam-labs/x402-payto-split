// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.30;

interface IERC20Transfer {
    function transfer(address to, uint256 value) external returns (bool);
}

interface IERC3009ReceiveVRS {
    function receiveWithAuthorization(
        address from,
        address to,
        uint256 value,
        uint256 validAfter,
        uint256 validBefore,
        bytes32 nonce,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external;
}

interface IERC3009ReceiveBytes {
    function receiveWithAuthorization(
        address from,
        address to,
        uint256 value,
        uint256 validAfter,
        uint256 validBefore,
        bytes32 nonce,
        bytes calldata signature
    ) external;
}

/// @title EIP-3009 Forwarder Split
/// @notice Constructor-free reference forwarder for the x402 PR #2886 payment profile.
/// @dev The authorization nonce commits to every settlement field, this contract, and the chain.
///      The provisional profile must use identical creation bytecode at its published address.
contract Eip3009ForwarderSplit {
    /// @dev Provisional PR #2886 revision; replace when the standard fixes its final version.
    bytes32 public constant COMMIT_VERSION =
        keccak256("x402.eip3009-forwarder-split.provisional-v4");

    uint256 private constant _NOT_ENTERED = 1;
    uint256 private constant _ENTERED = 2;
    uint256 private _status = _NOT_ENTERED;

    error ReentrantCall();
    error ZeroToken();
    error ZeroSender();
    error ZeroMerchant();
    error ZeroFeeReceiver();
    error ZeroMerchantValue();
    error ZeroIntentSalt();
    error IdenticalRecipients();
    error ForwarderAsToken();
    error ForwarderAsRecipient();
    error TokenHasNoCode();
    error SafeTransferFailed(address token, address to, uint256 value);

    event Settled(
        address indexed token,
        address indexed merchant,
        address indexed feeReceiver,
        address from,
        bytes32 nonce,
        uint256 merchantValue,
        uint256 feeValue
    );

    modifier nonReentrant() {
        if (_status != _NOT_ENTERED) revert ReentrantCall();
        _status = _ENTERED;
        _;
        _status = _NOT_ENTERED;
    }

    /// @notice Derive the EIP-3009 authorization nonce for this chain and forwarder.
    function computeNonce(
        address token,
        address from,
        address merchant,
        uint256 merchantValue,
        address feeReceiver,
        uint256 feeValue,
        uint256 validAfter,
        uint256 validBefore,
        bytes32 intentSalt
    ) public view returns (bytes32) {
        return keccak256(
            abi.encode(
                COMMIT_VERSION,
                token,
                from,
                merchant,
                merchantValue,
                feeReceiver,
                feeValue,
                validAfter,
                validBefore,
                intentSalt,
                block.chainid,
                address(this)
            )
        );
    }

    /// @notice Settle using the standard EIP-3009 v/r/s entry point.
    function settle(
        address token,
        address from,
        address merchant,
        uint256 merchantValue,
        address feeReceiver,
        uint256 feeValue,
        uint256 validAfter,
        uint256 validBefore,
        bytes32 intentSalt,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external nonReentrant {
        bytes32 nonce = _validateAndComputeNonce(
            token,
            from,
            merchant,
            merchantValue,
            feeReceiver,
            feeValue,
            validAfter,
            validBefore,
            intentSalt
        );

        // The modifier has already set _status to _ENTERED.
        IERC3009ReceiveVRS(token)
            .receiveWithAuthorization(
                from,
                address(this),
                merchantValue + feeValue,
                validAfter,
                validBefore,
                nonce,
                v,
                r,
                s
            );

        _distribute(token, from, merchant, merchantValue, feeReceiver, feeValue, nonce);
    }

    /// @notice Settle using a token's bytes-signature EIP-3009 extension.
    /// @dev This path supports ERC-1271 only when the selected token implements it.
    function settle(
        address token,
        address from,
        address merchant,
        uint256 merchantValue,
        address feeReceiver,
        uint256 feeValue,
        uint256 validAfter,
        uint256 validBefore,
        bytes32 intentSalt,
        bytes calldata signature
    ) external nonReentrant {
        bytes32 nonce = _validateAndComputeNonce(
            token,
            from,
            merchant,
            merchantValue,
            feeReceiver,
            feeValue,
            validAfter,
            validBefore,
            intentSalt
        );

        // The modifier has already set _status to _ENTERED.
        IERC3009ReceiveBytes(token)
            .receiveWithAuthorization(
                from,
                address(this),
                merchantValue + feeValue,
                validAfter,
                validBefore,
                nonce,
                signature
            );

        _distribute(token, from, merchant, merchantValue, feeReceiver, feeValue, nonce);
    }

    function _validateAndComputeNonce(
        address token,
        address from,
        address merchant,
        uint256 merchantValue,
        address feeReceiver,
        uint256 feeValue,
        uint256 validAfter,
        uint256 validBefore,
        bytes32 intentSalt
    ) private view returns (bytes32) {
        if (token == address(0)) revert ZeroToken();
        if (from == address(0)) revert ZeroSender();
        if (merchant == address(0)) revert ZeroMerchant();
        if (feeReceiver == address(0)) revert ZeroFeeReceiver();
        if (merchantValue == 0) revert ZeroMerchantValue();
        if (intentSalt == bytes32(0)) revert ZeroIntentSalt();
        if (merchant == feeReceiver) revert IdenticalRecipients();
        if (token == address(this)) revert ForwarderAsToken();
        if (merchant == address(this) || feeReceiver == address(this)) {
            revert ForwarderAsRecipient();
        }
        if (token.code.length == 0) revert TokenHasNoCode();

        return computeNonce(
            token,
            from,
            merchant,
            merchantValue,
            feeReceiver,
            feeValue,
            validAfter,
            validBefore,
            intentSalt
        );
    }

    function _distribute(
        address token,
        address from,
        address merchant,
        uint256 merchantValue,
        address feeReceiver,
        uint256 feeValue,
        bytes32 nonce
    ) private {
        _safeTransfer(token, merchant, merchantValue);
        // A zero fee is valid: whoever submits the transaction decides whether the fee is worth
        // the gas. The fee receiver stays committed, but no zero-value transfer is made.
        if (feeValue != 0) _safeTransfer(token, feeReceiver, feeValue);

        // Both calls above and this event remain inside the nonReentrant settlement operation.
        // forge-lint: disable-next-line(reentrancy-events)
        emit Settled(token, merchant, feeReceiver, from, nonce, merchantValue, feeValue);
    }

    function _safeTransfer(address token, address to, uint256 value) private {
        // The only caller is a nonReentrant settlement operation.
        (bool success, bytes memory returnData) =
            token.call(abi.encodeCall(IERC20Transfer.transfer, (to, value)));

        if (!success || (returnData.length != 0 && !_returnedTrue(returnData))) {
            revert SafeTransferFailed(token, to, value);
        }
    }

    function _returnedTrue(bytes memory returnData) private pure returns (bool result) {
        if (returnData.length < 32) return false;
        assembly ("memory-safe") {
            result := eq(mload(add(returnData, 0x20)), 1)
        }
    }
}
