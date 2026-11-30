// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.39;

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

/// @title Forwarder interface of the x402 `split` scheme
/// @notice Settles one ERC-3009 authorization as two payments: one to a merchant and one fee.
/// @dev The payer signs one `ReceiveWithAuthorization` to the forwarder for
///      `merchantValue + feeValue`. The authorization nonce is a commitment to every field of
///      `Split`, to the chain and to the forwarder, so the signature can only be used for exactly
///      this split. Anyone may call `settle`.
///
///      The ERC-165 identifier of this interface is the XOR of the two `settle` selectors.
interface IERC3009ForwarderSplit {
    /// @notice The terms of one payment: everything the payer commits to apart from the chain and
    ///         the forwarder.
    /// @dev Every field is a static type, so the struct is ABI-encoded as its nine fields in
    ///      order, with nothing added. The fields are:
    ///
    ///      - `token`: the ERC-3009 token to pay in.
    ///      - `from`: the payer, who signed the authorization.
    ///      - `merchant`: the address paid `merchantValue`.
    ///      - `merchantValue`: the amount for the merchant, in base units of `token`.
    ///      - `feeReceiver`: the address paid `feeValue`. The zero address means the caller of
    ///        `settle`: the payer then committed to the zero address, and whoever settles is paid
    ///        the fee.
    ///      - `feeValue`: the fee, in base units of `token`. May be zero, in which case no fee
    ///        transfer is made.
    ///      - `validAfter`: the time after which the authorization is valid, as the payer signed
    ///        it.
    ///      - `validBefore`: the time before which the authorization is valid, as the payer signed
    ///        it.
    ///      - `intentSalt`: a value chosen by the payer that enters the commitment. Every value is
    ///        valid. Two otherwise identical payments need different salts.
    struct Split {
        address token;
        address from;
        address merchant;
        uint256 merchantValue;
        address feeReceiver;
        uint256 feeValue;
        uint256 validAfter;
        uint256 validBefore;
        bytes32 intentSalt;
    }

    /// @notice Emitted once for each completed settlement.
    /// @dev A forwarder may emit it before it collects and pays. A settlement that fails reverts,
    ///      and the event with it, so the event is only ever seen for a completed settlement.
    /// @param token The ERC-3009 token that was paid.
    /// @param merchant The address that received `merchantValue`.
    /// @param feeReceiver The address that received `feeValue`. When `Split.feeReceiver` was the
    ///        zero address, this is the caller of `settle`, not the zero address.
    /// @param from The payer, who signed the authorization.
    /// @param nonce The authorization nonce: the commitment the payer signed. It is computed from
    ///        `Split.feeReceiver` as given, so from the zero address where that was given.
    /// @param merchantValue The amount paid to `merchant`, in base units of `token`.
    /// @param feeValue The amount paid to `feeReceiver`, in base units of `token`. May be zero.
    event Settled(
        address indexed token,
        address indexed merchant,
        address indexed feeReceiver,
        address from,
        bytes32 nonce,
        uint256 merchantValue,
        uint256 feeValue
    );

    /// @notice Settle using the token's standard ERC-3009 `v, r, s` entry point.
    /// @dev Collects `merchantValue + feeValue` from `from` by calling the token's
    ///      `receiveWithAuthorization` with the commitment as nonce, then pays both amounts. The
    ///      call reverts as a whole if the collection or either transfer fails.
    /// @param split The terms of the payment. A zero `feeReceiver` pays the fee to the caller of
    ///        this function.
    /// @param v The `v` value of the payer's signature, passed to the token unchanged.
    /// @param r The `r` value of the payer's signature, passed to the token unchanged.
    /// @param s The `s` value of the payer's signature, passed to the token unchanged.
    function settle(Split calldata split, uint8 v, bytes32 r, bytes32 s) external;

    /// @notice Settle using a token's bytes-signature extension of ERC-3009.
    /// @dev As the `v, r, s` overload, except that the signature is passed to the token as opaque
    ///      bytes. The token decides how it is validated. A contract wallet can pay through this
    ///      overload only where the token validates contract-wallet signatures, as tokens that
    ///      check ERC-1271 do.
    /// @param split The terms of the payment. `token` must implement the bytes-signature form of
    ///        `receiveWithAuthorization`. A zero `feeReceiver` pays the fee to the caller of this
    ///        function.
    /// @param signature The payer's signature, passed to the token unchanged. Its length does not
    ///        select this overload: a contract-wallet signature may itself be 65 bytes.
    function settle(Split calldata split, bytes calldata signature) external;
}

interface IERC165 {
    function supportsInterface(bytes4 interfaceId) external view returns (bool);
}

/// @title ERC-3009 Forwarder Split
/// @notice Reference forwarder for the x402 `split` scheme. One deployment serves every token,
///         merchant and fee recipient on a chain.
/// @dev The contract has no constructor arguments, no owner and no upgrade path. Its only storage
///      is a reentrancy flag, which holds the same value before and after every call, so it keeps
///      no state about any settlement.
///
///      Token compatibility. The token must implement ERC-3009 `receiveWithAuthorization` in the
///      form of the overload used, and must move exactly the authorized amount: fee-on-transfer
///      and rebasing tokens are not supported. Its `transfer` may return nothing, or data whose
///      first 32-byte word is one; a call that reverts, or returns fewer than 32 bytes or any
///      other first word, reverts the settlement. The token is trusted
///      to be what the parties chose. A malicious token can misreport transfers, and callers are
///      expected to simulate a settlement before sending it.
///
///      The contract does not measure what it receives. It pays out the amount it asked the token
///      to collect. With a token that delivers less than it was asked for, the settlement reverts
///      when the contract holds no balance of that token, and otherwise the difference is paid
///      from whatever balance of it the contract holds.
///
///      Reentrancy. `settle` cannot be entered again before it returns, through either overload.
///      The guard is defence in depth. Each call derives the amount it asks the token for from
///      its own arguments and pays out exactly that amount before it returns, and a sound ERC-3009
///      token
///      marks an authorization used before it makes any call out. The guard additionally stops a
///      token that calls out first from having the same authorization settled twice. With a
///      compatible token, a balance the contract happens to hold is neither needed nor moved by
///      a settlement. There is no function that withdraws it.
contract ERC3009ForwarderSplit is IERC3009ForwarderSplit, IERC165 {
    /// @notice `settle` was called again before an earlier call to it had returned.
    error ReentrantCall();
    /// @notice `token` is the zero address.
    error ZeroToken();
    /// @notice `from`, the payer, is the zero address.
    error ZeroPayer();
    /// @notice `merchant` is the zero address.
    error ZeroMerchant();
    /// @notice `merchantValue` is zero. The merchant must receive something.
    error ZeroMerchantValue();
    /// @notice `token` is this contract.
    error ForwarderAsToken();
    /// @notice `merchant` or `feeReceiver` is this contract, which would leave funds here.
    error ForwarderAsRecipient();
    /// @notice `token` is an address without code.
    error TokenHasNoCode();
    /// @notice A transfer out of this contract failed, or the token returned something other than
    ///         `true`.
    /// @param token The token whose `transfer` was called.
    /// @param to The intended recipient.
    /// @param value The amount that was to be transferred.
    error SafeTransferFailed(address token, address to, uint256 value);

    uint256 private constant _NOT_SETTLING = 1;
    uint256 private constant _SETTLING = 2;

    /// @dev `_SETTLING` while a settlement is in progress and `_NOT_SETTLING` at all other times.
    ///      Neither value is zero. A flag that returned to zero would earn a storage refund, and
    ///      the forwarder's token balance returning to zero already earns one: together they
    ///      exceed the refund limit, which makes a zero-based flag several times more expensive.
    uint256 private _status = _NOT_SETTLING;

    /// @dev Refuses a call made while another settlement is in progress.
    modifier nonReentrant() {
        if (_status == _SETTLING) revert ReentrantCall();
        _status = _SETTLING;
        _;
        _status = _NOT_SETTLING;
    }

    /// @notice ERC-165 interface detection.
    /// @dev Reporting an interface is not evidence that a contract behaves as a forwarder. A
    ///      verifier checks the code at the address.
    /// @param interfaceId The interface identifier to query.
    /// @return True for the forwarder interface (the XOR of the two `settle` selectors) and for
    ///         ERC-165 itself; false otherwise.
    function supportsInterface(bytes4 interfaceId) external pure returns (bool) {
        return interfaceId == type(IERC3009ForwarderSplit).interfaceId
            || interfaceId == type(IERC165).interfaceId;
    }

    /// @notice Derive the ERC-3009 authorization nonce for this chain and forwarder.
    /// @dev A convenience of this implementation, not part of `IERC3009ForwarderSplit`. A payer
    ///      computes the nonce itself and never signs one returned by a call. The result depends
    ///      on the chain and on the address this is called at.
    /// @param split The terms of the payment. A zero `feeReceiver` is hashed as given; it is not
    ///        replaced by a caller.
    /// @return The nonce the payer signs: `keccak256` of the ABI encoding of the nine fields of
    ///         `split` in order, followed by `block.chainid` and `address(this)`.
    function computeNonce(Split calldata split) public view returns (bytes32) {
        return keccak256(abi.encode(split, block.chainid, address(this)));
    }

    /// @inheritdoc IERC3009ForwarderSplit
    function settle(Split calldata split, uint8 v, bytes32 r, bytes32 s) external nonReentrant {
        bytes32 nonce = _validateAndComputeNonce(split);
        address feeReceiver = _announce(split, nonce);

        IERC3009ReceiveVRS(split.token)
            .receiveWithAuthorization(
                split.from,
                address(this),
                split.merchantValue + split.feeValue,
                split.validAfter,
                split.validBefore,
                nonce,
                v,
                r,
                s
            );

        _distribute(split, feeReceiver);
    }

    /// @inheritdoc IERC3009ForwarderSplit
    function settle(Split calldata split, bytes calldata signature) external nonReentrant {
        bytes32 nonce = _validateAndComputeNonce(split);
        address feeReceiver = _announce(split, nonce);

        IERC3009ReceiveBytes(split.token)
            .receiveWithAuthorization(
                split.from,
                address(this),
                split.merchantValue + split.feeValue,
                split.validAfter,
                split.validBefore,
                nonce,
                signature
            );

        _distribute(split, feeReceiver);
    }

    /// @dev Rejects terms that could only be a mistake, before anything moves, and returns the
    ///      commitment. A zero `feeReceiver`, a zero `feeValue` and a zero `intentSalt` are all
    ///      valid, and `merchant` may equal `feeReceiver`.
    function _validateAndComputeNonce(Split calldata split) private view returns (bytes32) {
        if (split.token == address(0)) revert ZeroToken();
        if (split.from == address(0)) revert ZeroPayer();
        if (split.merchant == address(0)) revert ZeroMerchant();
        if (split.merchantValue == 0) revert ZeroMerchantValue();
        if (split.token == address(this)) revert ForwarderAsToken();
        if (split.merchant == address(this) || split.feeReceiver == address(this)) {
            revert ForwarderAsRecipient();
        }
        if (split.token.code.length == 0) revert TokenHasNoCode();

        return computeNonce(split);
    }

    /// @dev Resolves who is paid the fee and emits `Settled`. This happens before any external
    ///      call, so no event follows a call into the token. If the collection or a transfer then
    ///      fails, the whole call reverts and the event is discarded with it.
    /// @return feeReceiver The address the fee is paid to: `split.feeReceiver`, or the caller of
    ///         `settle` when the payer committed to the zero address. `nonce` was computed from
    ///         `split.feeReceiver` as given.
    function _announce(Split calldata split, bytes32 nonce) private returns (address feeReceiver) {
        feeReceiver = split.feeReceiver == address(0) ? msg.sender : split.feeReceiver;

        emit Settled(
            split.token,
            split.merchant,
            feeReceiver,
            split.from,
            nonce,
            split.merchantValue,
            split.feeValue
        );
    }

    /// @dev Pays both amounts out of what was just collected.
    function _distribute(Split calldata split, address feeReceiver) private {
        _safeTransfer(split.token, split.merchant, split.merchantValue);
        // A zero fee is valid: whoever submits the transaction decides whether the fee is worth
        // the gas. The fee receiver stays committed, but no zero-value transfer is made.
        if (split.feeValue != 0) _safeTransfer(split.token, feeReceiver, split.feeValue);
    }

    /// @dev Calls the token's `transfer` and accepts either no return data or data whose first
    ///      word is one. Anything after the first word is ignored.
    function _safeTransfer(address token, address to, uint256 value) private {
        (bool success, bytes memory returnData) =
            token.call(abi.encodeCall(IERC20Transfer.transfer, (to, value)));

        if (!success || (returnData.length != 0 && !_returnedTrue(returnData))) {
            revert SafeTransferFailed(token, to, value);
        }
    }

    /// @dev Whether return data is at least one word long and its first word is one.
    function _returnedTrue(bytes memory returnData) private pure returns (bool result) {
        if (returnData.length < 32) return false;
        assembly ("memory-safe") {
            result := eq(mload(add(returnData, 0x20)), 1)
        }
    }
}
