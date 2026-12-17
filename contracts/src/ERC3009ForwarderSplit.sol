// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.39;

interface IERC20Transfer {
    function transfer(address to, uint256 value) external returns (bool);
}

interface IERC3009AuthorizationState {
    function authorizationState(address authorizer, bytes32 nonce) external view returns (bool);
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
/// @dev The payer signs one `ReceiveWithAuthorization` to the forwarder for `amount`. The
///      authorization nonce is the EIP-712 hash of the `Split`, under a domain naming the chain
///      and the forwarder, so the signature can only be used for exactly this split.
///
///      The ERC-165 identifier of this interface is the XOR of the two `settle` selectors.
interface IERC3009ForwarderSplit {
    /// @notice The terms of one payment: everything the payer commits to apart from the chain and
    ///         the forwarder. The field names are those of the x402 wire format.
    /// @dev Every field is a static type, so the struct is ABI-encoded as its nine fields in
    ///      order, with nothing added. The fields are:
    ///
    ///      - `asset`: the ERC-3009 token to pay in.
    ///      - `from`: the payer, who signed the authorization.
    ///      - `payTo`: the merchant, paid at least `amount - feeAmount`.
    ///      - `amount`: the total the payer authorizes, in base units of `asset`. It is the
    ///        `value` of the ERC-3009 authorization.
    ///      - `feeRecipient`: the address paid the fee. The zero address means the caller of
    ///        `settle`: the payer then committed to the zero address, and whoever settles is paid
    ///        the fee.
    ///      - `feeAmount`: the most the fee recipient is paid, in base units of `asset`. Less than
    ///        `amount`. May be zero. A forwarder may pass some or all of it to `payTo`.
    ///      - `validAfter`: the time after which the authorization is valid, as the payer signed
    ///        it.
    ///      - `validBefore`: the time before which the authorization is valid, as the payer signed
    ///        it.
    ///      - `intentSalt`: a value chosen by the payer that enters the commitment. Every value is
    ///        valid. Two otherwise identical payments need different salts.
    struct Split {
        address asset;
        address from;
        address payTo;
        uint256 amount;
        address feeRecipient;
        uint256 feeAmount;
        uint256 validAfter;
        uint256 validBefore;
        bytes32 intentSalt;
    }

    /// @notice Emitted once for each completed settlement.
    /// @dev A forwarder may emit it before it collects and pays. A settlement that fails reverts,
    ///      and the event with it, so the event is only ever seen for a completed settlement.
    /// @param nonce The authorization nonce: the commitment the payer signed. It is computed from
    ///        `Split.feeRecipient` as given, so from the zero address where that was given.
    ///        Indexed, so a settlement can be found by its commitment alone; at most one
    ///        `Settled` is ever emitted for a nonce.
    /// @param payTo The merchant, who received `amount` less the fee paid.
    /// @param feeRecipient The address that received the fee. When `Split.feeRecipient` was
    ///        the zero address, this is the caller of `settle`, not the zero address.
    /// @param asset The ERC-3009 token that was paid. Not indexed: the nonce already commits to it.
    /// @param from The payer, who signed the authorization.
    /// @param amount The total collected from `from` and paid out, in base units of `asset`.
    /// @param feeAmount The fee paid to `feeRecipient`, in base units of `asset`: at most
    ///        `Split.feeAmount`. May be zero.
    event Settled(
        bytes32 indexed nonce,
        address indexed payTo,
        address indexed feeRecipient,
        address asset,
        address from,
        uint256 amount,
        uint256 feeAmount
    );

    /// @notice Settle using the token's standard ERC-3009 `v, r, s` entry point.
    /// @dev Collects `amount` from `from` by calling the token's `receiveWithAuthorization` with
    ///      the commitment as nonce, then pays the merchant and the fee. The call reverts as a
    ///      whole if the collection or either transfer fails.
    /// @param split The terms of the payment. A zero `feeRecipient` pays the fee to the caller of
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
    /// @param split The terms of the payment. `asset` must implement the bytes-signature form of
    ///        `receiveWithAuthorization`. A zero `feeRecipient` pays the fee to the caller of this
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
/// @dev Anyone may call `settle`. It pays the fee recipient exactly `feeAmount` and the
///      merchant exactly `amount - feeAmount`, and makes no fee transfer when `feeAmount` is
///      zero.
///
///      The contract has no constructor arguments, no owner and no upgrade path. Its only storage
///      is a reentrancy flag, which holds the same value before and after every call, so it keeps
///      no state about any settlement.
///
///      Token compatibility. The token must implement ERC-3009 `authorizationState`, and
///      `receiveWithAuthorization` in the form of the overload used, and must move exactly the
///      authorized amount: fee-on-transfer and rebasing tokens are not supported. Its `transfer` may return nothing, or data whose
///      first 32-byte word is one; a call that reverts, or returns fewer than 32 bytes or any
///      other first word, reverts the settlement. The token is trusted
///      to be what the parties chose. A malicious token can misreport transfers, and callers are
///      expected to simulate a settlement before sending it.
///
///      Before collecting, the contract asks the token's `authorizationState` whether the
///      authorization was already used or canceled, and reverts if it was, or if the answer is not
///      a boolean. Some tokens return without moving anything when a used authorization is
///      presented again, instead of reverting. Without the check the contract would then pay out
///      of its own balance, and `Settled` would report a payment that was not collected.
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
    /// @notice `asset` is the zero address.
    error ZeroAsset();
    /// @notice `from`, the payer, is the zero address.
    error ZeroPayer();
    /// @notice `payTo` is the zero address.
    error ZeroPayTo();
    /// @notice `feeAmount` is not less than `amount`. The merchant must receive something.
    error FeeNotBelowAmount();
    /// @notice `asset` is this contract.
    error ForwarderAsAsset();
    /// @notice `payTo` or `feeRecipient` is this contract, which would leave funds here.
    error ForwarderAsRecipient();
    /// @notice `asset` is an address without code.
    error AssetHasNoCode();
    /// @notice The token reports the authorization as already used or canceled.
    error AuthorizationUsedOrCanceled();
    /// @notice A transfer out of this contract failed, or the token returned something other than
    ///         `true`.
    /// @param asset The token whose `transfer` was called.
    /// @param to The intended recipient.
    /// @param value The amount that was to be transferred.
    error SafeTransferFailed(address asset, address to, uint256 value);

    /// @dev The EIP-712 domain of the commitment. Every conformant forwarder uses this name and
    ///      version; the chain and its own address complete the domain.
    bytes32 private constant _DOMAIN_TYPEHASH = keccak256(
        "EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"
    );
    bytes32 private constant _DOMAIN_NAME_HASH = keccak256("ERC3009ForwarderSplit");
    bytes32 private constant _DOMAIN_VERSION_HASH = keccak256("1");
    bytes32 private constant _SPLIT_TYPEHASH = keccak256(
        "Split(address asset,address from,address payTo,uint256 amount,address feeRecipient,"
        "uint256 feeAmount,uint256 validAfter,uint256 validBefore,bytes32 intentSalt)"
    );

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
    /// @param split The terms of the payment. A zero `feeRecipient` is hashed as given; it is not
    ///        replaced by a caller.
    /// @return The nonce the payer signs: the EIP-712 hash of `split` as a `Split`, under the
    ///         domain `ERC3009ForwarderSplit`, version `1`, `block.chainid` and `address(this)`.
    function computeNonce(Split calldata split) public view returns (bytes32) {
        bytes32 domainSeparator = keccak256(
            abi.encode(
                _DOMAIN_TYPEHASH,
                _DOMAIN_NAME_HASH,
                _DOMAIN_VERSION_HASH,
                block.chainid,
                address(this)
            )
        );
        // Every field of `Split` is static, so its ABI encoding is its EIP-712 `encodeData`.
        bytes32 structHash = keccak256(abi.encode(_SPLIT_TYPEHASH, split));
        return keccak256(abi.encodePacked("\x19\x01", domainSeparator, structHash));
    }

    /// @inheritdoc IERC3009ForwarderSplit
    function settle(Split calldata split, uint8 v, bytes32 r, bytes32 s) external nonReentrant {
        bytes32 nonce = _validateAndComputeNonce(split);
        address feeRecipient = _announce(split, nonce);
        _requireUnused(split, nonce);

        IERC3009ReceiveVRS(split.asset)
            .receiveWithAuthorization(
                split.from,
                address(this),
                split.amount,
                split.validAfter,
                split.validBefore,
                nonce,
                v,
                r,
                s
            );

        _distribute(split, feeRecipient);
    }

    /// @inheritdoc IERC3009ForwarderSplit
    function settle(Split calldata split, bytes calldata signature) external nonReentrant {
        bytes32 nonce = _validateAndComputeNonce(split);
        address feeRecipient = _announce(split, nonce);
        _requireUnused(split, nonce);

        IERC3009ReceiveBytes(split.asset)
            .receiveWithAuthorization(
                split.from,
                address(this),
                split.amount,
                split.validAfter,
                split.validBefore,
                nonce,
                signature
            );

        _distribute(split, feeRecipient);
    }

    /// @dev Rejects terms that could only be a mistake, before anything moves, and returns the
    ///      commitment. A zero `feeRecipient`, a zero `feeAmount` and a zero `intentSalt` are all
    ///      valid, and `payTo` may equal `feeRecipient`.
    function _validateAndComputeNonce(Split calldata split) private view returns (bytes32) {
        if (split.asset == address(0)) revert ZeroAsset();
        if (split.from == address(0)) revert ZeroPayer();
        if (split.payTo == address(0)) revert ZeroPayTo();
        if (split.feeAmount >= split.amount) revert FeeNotBelowAmount();
        if (split.asset == address(this)) revert ForwarderAsAsset();
        if (split.payTo == address(this) || split.feeRecipient == address(this)) {
            revert ForwarderAsRecipient();
        }
        if (split.asset.code.length == 0) revert AssetHasNoCode();

        return computeNonce(split);
    }

    /// @dev Resolves who is paid the fee and emits `Settled`. This happens before any external
    ///      call, so no event follows a call into the token. If the check, the collection or a
    ///      transfer then fails, the whole call reverts and the event is discarded with it.
    /// @return feeRecipient The address the fee is paid to: `split.feeRecipient`, or the caller
    ///         of `settle` when the payer committed to the zero address. `nonce` was computed from
    ///         `split.feeRecipient` as given.
    function _announce(Split calldata split, bytes32 nonce) private returns (address feeRecipient) {
        feeRecipient = split.feeRecipient == address(0) ? msg.sender : split.feeRecipient;

        emit Settled(
            nonce, split.payTo, feeRecipient, split.asset, split.from, split.amount, split.feeAmount
        );
    }

    /// @dev Refuses an authorization the token reports as used or canceled, so that nothing is
    ///      paid out for it, whether the token would revert or return without moving anything.
    ///      The call is read-only, so `Settled` still precedes every call that can change state.
    ///      An answer that does not decode as a boolean reverts the settlement.
    function _requireUnused(Split calldata split, bytes32 nonce) private view {
        if (IERC3009AuthorizationState(split.asset).authorizationState(split.from, nonce)) {
            revert AuthorizationUsedOrCanceled();
        }
    }

    /// @dev Pays the merchant and the fee out of what was just collected.
    function _distribute(Split calldata split, address feeRecipient) private {
        // `feeAmount < amount` was checked, so this cannot underflow and is never zero.
        unchecked {
            _safeTransfer(split.asset, split.payTo, split.amount - split.feeAmount);
        }
        // A zero fee is valid: whoever submits the transaction decides whether the fee is worth
        // the gas. The fee recipient stays committed, but no zero-value transfer is made.
        if (split.feeAmount != 0) _safeTransfer(split.asset, feeRecipient, split.feeAmount);
    }

    /// @dev Calls the token's `transfer` and accepts either no return data or data whose first
    ///      word is one. Anything after the first word is ignored.
    function _safeTransfer(address asset, address to, uint256 value) private {
        (bool success, bytes memory returnData) =
            asset.call(abi.encodeCall(IERC20Transfer.transfer, (to, value)));

        if (!success || (returnData.length != 0 && !_returnedTrue(returnData))) {
            revert SafeTransferFailed(asset, to, value);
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
