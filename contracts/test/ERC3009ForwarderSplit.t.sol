// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.39;

import { ERC3009ForwarderSplit, IERC3009ForwarderSplit } from "../src/ERC3009ForwarderSplit.sol";

interface Vm {
    function addr(uint256 privateKey) external returns (address);
    function sign(uint256 privateKey, bytes32 digest)
        external
        returns (uint8 v, bytes32 r, bytes32 s);
    function warp(uint256 timestamp) external;
    function prank(address sender) external;
    function chainId(uint256 newChainId) external;
    function expectRevert(bytes4 revertData) external;
    function expectRevert(bytes calldata revertData) external;
    function expectEmit(
        bool checkTopic1,
        bool checkTopic2,
        bool checkTopic3,
        bool checkData,
        address emitter
    ) external;
}

interface IERC1271 {
    function isValidSignature(bytes32 digest, bytes calldata signature)
        external
        view
        returns (bytes4);
}

library SignatureRecovery {
    function recover(bytes32 digest, bytes memory signature) internal pure returns (address) {
        if (signature.length != 65) return address(0);

        bytes32 r;
        bytes32 s;
        uint8 v;
        assembly ("memory-safe") {
            r := mload(add(signature, 0x20))
            s := mload(add(signature, 0x40))
            v := byte(0, mload(add(signature, 0x60)))
        }
        return ecrecover(digest, v, r, s);
    }
}

contract Mock1271Wallet is IERC1271 {
    bytes4 private constant _MAGIC_VALUE = IERC1271.isValidSignature.selector;
    address public immutable owner;

    constructor(address owner_) {
        owner = owner_;
    }

    function isValidSignature(bytes32 digest, bytes calldata signature)
        external
        view
        returns (bytes4)
    {
        return SignatureRecovery.recover(digest, signature) == owner ? _MAGIC_VALUE : bytes4(0);
    }
}

contract MockERC3009Token {
    bytes32 public constant RECEIVE_WITH_AUTHORIZATION_TYPEHASH = keccak256(
        "ReceiveWithAuthorization(address from,address to,uint256 value,uint256 validAfter,uint256 validBefore,bytes32 nonce)"
    );
    bytes32 public immutable DOMAIN_SEPARATOR;

    mapping(address account => uint256 value) public balanceOf;
    mapping(address authorizer => mapping(bytes32 nonce => bool used)) public authorizationState;
    mapping(address recipient => bool fail) public failRecipient;
    address private _reentryTarget;
    bytes private _reentryData;
    bool private _reentryAfterConsuming;
    bool public reentryAttempted;
    bool public reentrySucceeded;
    bytes4 public reentryRevertSelector;

    error CallerNotPayee();
    error AuthorizationNotYetValid();
    error AuthorizationExpired();
    error AuthorizationUsed();
    error InvalidSignature();
    error InsufficientBalance();

    constructor() {
        DOMAIN_SEPARATOR = keccak256(
            abi.encode(
                keccak256(
                    "EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"
                ),
                keccak256("Mock USD"),
                keccak256("1"),
                block.chainid,
                address(this)
            )
        );
    }

    function mint(address to, uint256 value) external {
        balanceOf[to] += value;
    }

    function setFailRecipient(address recipient, bool fail) external {
        failRecipient[recipient] = fail;
    }

    /// @dev Makes the next `receiveWithAuthorization` call out once. With `afterConsuming` false
    ///      the call is made before the authorization is marked used, which no sound token does:
    ///      it lets the same authorization be presented again. With it true the call is made after
    ///      the authorization is marked used and before the transfer, as a token with a transfer
    ///      hook would.
    function configureReentry(address target, bytes calldata callData, bool afterConsuming)
        external
    {
        _reentryAfterConsuming = afterConsuming;
        _reentryTarget = target;
        _reentryData = callData;
    }

    function transfer(address to, uint256 value) external returns (bool) {
        if (failRecipient[to]) return false;
        _transfer(msg.sender, to, value);
        return true;
    }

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
    ) external {
        bytes32 digest = _prepareAuthorization(from, to, value, validAfter, validBefore, nonce);
        _tryReentry(false);
        if (ecrecover(digest, v, r, s) != from) revert InvalidSignature();
        _useAuthorization(from, to, value, nonce);
    }

    function receiveWithAuthorization(
        address from,
        address to,
        uint256 value,
        uint256 validAfter,
        uint256 validBefore,
        bytes32 nonce,
        bytes calldata signature
    ) external {
        bytes32 digest = _prepareAuthorization(from, to, value, validAfter, validBefore, nonce);
        _tryReentry(false);

        bool valid;
        if (from.code.length == 0) {
            valid = SignatureRecovery.recover(digest, signature) == from;
        } else {
            valid = IERC1271(from).isValidSignature(digest, signature)
                == IERC1271.isValidSignature.selector;
        }
        if (!valid) revert InvalidSignature();
        _useAuthorization(from, to, value, nonce);
    }

    function authorizationDigest(
        address from,
        address to,
        uint256 value,
        uint256 validAfter,
        uint256 validBefore,
        bytes32 nonce
    ) external view returns (bytes32) {
        return _authorizationDigest(from, to, value, validAfter, validBefore, nonce);
    }

    function _prepareAuthorization(
        address from,
        address to,
        uint256 value,
        uint256 validAfter,
        uint256 validBefore,
        bytes32 nonce
    ) private view returns (bytes32) {
        if (msg.sender != to) revert CallerNotPayee();
        if (block.timestamp <= validAfter) revert AuthorizationNotYetValid();
        if (block.timestamp >= validBefore) revert AuthorizationExpired();
        if (authorizationState[from][nonce]) revert AuthorizationUsed();
        return _authorizationDigest(from, to, value, validAfter, validBefore, nonce);
    }

    function _authorizationDigest(
        address from,
        address to,
        uint256 value,
        uint256 validAfter,
        uint256 validBefore,
        bytes32 nonce
    ) private view returns (bytes32) {
        bytes32 structHash = keccak256(
            abi.encode(
                RECEIVE_WITH_AUTHORIZATION_TYPEHASH, from, to, value, validAfter, validBefore, nonce
            )
        );
        return keccak256(abi.encodePacked("\x19\x01", DOMAIN_SEPARATOR, structHash));
    }

    function _useAuthorization(address from, address to, uint256 value, bytes32 nonce) private {
        authorizationState[from][nonce] = true;
        _tryReentry(true);
        _transfer(from, to, value);
    }

    function _transfer(address from, address to, uint256 value) private {
        if (balanceOf[from] < value) revert InsufficientBalance();
        balanceOf[from] -= value;
        balanceOf[to] += value;
    }

    function _tryReentry(bool afterConsuming) private {
        address target = _reentryTarget;
        if (target == address(0) || afterConsuming != _reentryAfterConsuming) return;

        bytes memory callData = _reentryData;
        _reentryTarget = address(0);
        (bool success, bytes memory result) = target.call(callData);
        reentryAttempted = true;
        reentrySucceeded = success;
        if (!success && result.length >= 4) {
            bytes4 selector;
            assembly ("memory-safe") {
                selector := mload(add(result, 0x20))
            }
            reentryRevertSelector = selector;
        }
    }
}

/// @dev A token whose `transfer` answers with whatever bytes the test sets, or reverts with them.
///      It moves balances either way, so an accepted answer can be told from a refused one by the
///      balances alone. Its `receiveWithAuthorization` checks nothing: these tests are about what
///      the forwarder makes of the answer to `transfer`.
contract ReturnDataToken {
    mapping(address account => uint256 value) public balanceOf;
    bytes private _response;
    bool private _reverts;
    uint256 private _shortfall;

    function mint(address to, uint256 value) external {
        balanceOf[to] += value;
    }

    /// @dev Makes `receiveWithAuthorization` deliver this much less than it is asked for, as a
    ///      token that charges a fee on transfer does.
    function setShortfall(uint256 shortfall) external {
        _shortfall = shortfall;
    }

    function setTransferResponse(bytes calldata response, bool reverts) external {
        _response = response;
        _reverts = reverts;
    }

    function receiveWithAuthorization(
        address from,
        address to,
        uint256 value,
        uint256,
        uint256,
        bytes32,
        uint8,
        bytes32,
        bytes32
    ) external {
        balanceOf[from] -= value;
        balanceOf[to] += value - _shortfall;
    }

    function transfer(address to, uint256 value) external {
        balanceOf[msg.sender] -= value;
        balanceOf[to] += value;

        bytes memory response = _response;
        bool reverts = _reverts;
        assembly ("memory-safe") {
            if reverts { revert(add(response, 0x20), mload(response)) }
            return(add(response, 0x20), mload(response))
        }
    }
}

contract ERC3009ForwarderSplitTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    uint256 private constant _PAYER_KEY = 0xA11CE;
    uint256 private constant _WALLET_OWNER_KEY = 0xB0B;
    uint256 private constant _MERCHANT_VALUE = 1_000_000;
    uint256 private constant _FEE_VALUE = 25_000;
    uint256 private constant _VALID_AFTER = 900;
    uint256 private constant _VALID_BEFORE = 2_000;
    bytes32 private constant _SALT = keccak256("intent-1");
    bytes4 private constant _SETTLE_VRS_SELECTOR = bytes4(
        keccak256(
            "settle((address,address,address,uint256,address,uint256,uint256,uint256,bytes32),uint8,bytes32,bytes32)"
        )
    );

    ERC3009ForwarderSplit private forwarder;
    MockERC3009Token private token;
    address private payer;
    address private merchant;
    address private feeReceiver;

    event Settled(
        address indexed token,
        address indexed merchant,
        address indexed feeReceiver,
        address from,
        bytes32 nonce,
        uint256 merchantValue,
        uint256 feeValue
    );

    function setUp() public {
        vm.chainId(31337);
        vm.warp(1_000);
        forwarder = new ERC3009ForwarderSplit();
        token = new MockERC3009Token();
        payer = vm.addr(_PAYER_KEY);
        merchant = address(0xBEEF);
        feeReceiver = address(0xFEE);
        token.mint(payer, 10_000_000);
    }

    function testStandardVRSSettlement() public {
        (uint8 v, bytes32 r, bytes32 s, bytes32 nonce) = _signFor(_PAYER_KEY, payer);

        forwarder.settle(
            IERC3009ForwarderSplit.Split(
                address(token),
                payer,
                merchant,
                _MERCHANT_VALUE,
                feeReceiver,
                _FEE_VALUE,
                _VALID_AFTER,
                _VALID_BEFORE,
                _SALT
            ),
            v,
            r,
            s
        );

        _assertEq(token.balanceOf(merchant), _MERCHANT_VALUE, "merchant balance");
        _assertEq(token.balanceOf(feeReceiver), _FEE_VALUE, "fee balance");
        _assertEq(token.balanceOf(address(forwarder)), 0, "forwarder balance");
        _assertTrue(token.authorizationState(payer, nonce), "authorization not consumed");
    }

    /// @dev With a compatible token, which delivers exactly what it is asked for, a settlement
    ///      neither needs nor moves a balance the forwarder already holds.
    function testBalanceHeldBeforeSettlementStaysWithTheForwarder() public {
        token.mint(address(forwarder), 1);
        (uint8 v, bytes32 r, bytes32 s,) = _signFor(_PAYER_KEY, payer);

        forwarder.settle(
            IERC3009ForwarderSplit.Split(
                address(token),
                payer,
                merchant,
                _MERCHANT_VALUE,
                feeReceiver,
                _FEE_VALUE,
                _VALID_AFTER,
                _VALID_BEFORE,
                _SALT
            ),
            v,
            r,
            s
        );

        _assertEq(token.balanceOf(merchant), _MERCHANT_VALUE, "merchant balance");
        _assertEq(token.balanceOf(feeReceiver), _FEE_VALUE, "fee balance");
        _assertEq(token.balanceOf(address(forwarder)), 1, "forwarder balance");
    }

    function testSupportsErc165AndTheForwarderInterface() public view {
        bytes4 vrs = bytes4(
            keccak256(
                "settle((address,address,address,uint256,address,uint256,uint256,uint256,bytes32),uint8,bytes32,bytes32)"
            )
        );
        bytes4 bytesForm = bytes4(
            keccak256(
                "settle((address,address,address,uint256,address,uint256,uint256,uint256,bytes32),bytes)"
            )
        );
        bytes4 forwarderInterface = vrs ^ bytesForm;

        _assertTrue(forwarderInterface != bytes4(0), "interface id is zero");
        _assertTrue(forwarderInterface == type(IERC3009ForwarderSplit).interfaceId, "interface id");
        _assertTrue(forwarder.supportsInterface(forwarderInterface), "forwarder interface");
        _assertTrue(forwarder.supportsInterface(0x01ffc9a7), "ERC-165");
        _assertTrue(!forwarder.supportsInterface(0xffffffff), "invalid interface");
        _assertTrue(!forwarder.supportsInterface(0x36372b07), "ERC-20");
    }

    function testZeroFeeSettlementPaysOnlyTheMerchant() public {
        bytes32 nonce = forwarder.computeNonce(
            IERC3009ForwarderSplit.Split(
                address(token),
                payer,
                merchant,
                _MERCHANT_VALUE,
                feeReceiver,
                0,
                _VALID_AFTER,
                _VALID_BEFORE,
                _SALT
            )
        );
        bytes32 digest = token.authorizationDigest(
            payer, address(forwarder), _MERCHANT_VALUE, _VALID_AFTER, _VALID_BEFORE, nonce
        );
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(_PAYER_KEY, digest);

        vm.expectEmit(true, true, true, true, address(forwarder));
        emit Settled(address(token), merchant, feeReceiver, payer, nonce, _MERCHANT_VALUE, 0);
        forwarder.settle(
            IERC3009ForwarderSplit.Split(
                address(token),
                payer,
                merchant,
                _MERCHANT_VALUE,
                feeReceiver,
                0,
                _VALID_AFTER,
                _VALID_BEFORE,
                _SALT
            ),
            v,
            r,
            s
        );

        _assertEq(token.balanceOf(merchant), _MERCHANT_VALUE, "merchant balance");
        _assertEq(token.balanceOf(feeReceiver), 0, "fee balance");
        _assertEq(token.balanceOf(address(forwarder)), 0, "forwarder balance");
        _assertEq(token.balanceOf(payer), 10_000_000 - _MERCHANT_VALUE, "payer balance");
        _assertTrue(token.authorizationState(payer, nonce), "authorization not consumed");
    }

    function testBytesSignatureSettlementForERC1271Wallet() public {
        address walletOwner = vm.addr(_WALLET_OWNER_KEY);
        Mock1271Wallet wallet = new Mock1271Wallet(walletOwner);
        token.mint(address(wallet), _MERCHANT_VALUE + _FEE_VALUE);

        (uint8 v, bytes32 r, bytes32 s,) = _signFor(_WALLET_OWNER_KEY, address(wallet));

        forwarder.settle(
            IERC3009ForwarderSplit.Split(
                address(token),
                address(wallet),
                merchant,
                _MERCHANT_VALUE,
                feeReceiver,
                _FEE_VALUE,
                _VALID_AFTER,
                _VALID_BEFORE,
                _SALT
            ),
            abi.encodePacked(r, s, v)
        );

        _assertEq(token.balanceOf(merchant), _MERCHANT_VALUE, "merchant balance");
        _assertEq(token.balanceOf(feeReceiver), _FEE_VALUE, "fee balance");
        _assertEq(token.balanceOf(address(forwarder)), 0, "forwarder balance");
    }

    function testRawAuthorizationCannotBypassSplit() public {
        (uint8 v, bytes32 r, bytes32 s, bytes32 nonce) = _signFor(_PAYER_KEY, payer);

        vm.expectRevert(MockERC3009Token.CallerNotPayee.selector);
        token.receiveWithAuthorization(
            payer,
            address(forwarder),
            _MERCHANT_VALUE + _FEE_VALUE,
            _VALID_AFTER,
            _VALID_BEFORE,
            nonce,
            v,
            r,
            s
        );

        _assertEq(token.balanceOf(address(forwarder)), 0, "raw call moved funds");
        _assertTrue(!token.authorizationState(payer, nonce), "raw call consumed authorization");
    }

    function testReplayReverts() public {
        (uint8 v, bytes32 r, bytes32 s,) = _signDefault();
        _settleDefault(v, r, s);

        vm.expectRevert(MockERC3009Token.AuthorizationUsed.selector);
        _settleDefault(v, r, s);
    }

    /// @dev A second, separately signed settlement attempted from inside a token hook is refused
    ///      by the guard. The outer settlement completes, and the inner authorization stays
    ///      unused, so it can still be settled afterwards.
    function testNestedSettlementIsRefusedAndTheOuterOneCompletes() public {
        (bytes memory innerCall, bytes32 innerNonce) = _settleCall(keccak256("intent-2"));
        token.configureReentry(address(forwarder), innerCall, true);

        (uint8 v, bytes32 r, bytes32 s, bytes32 nonce) = _signDefault();
        _settleDefault(v, r, s);

        _assertReentryRefused();
        _assertSettledOnce();
        _assertTrue(token.authorizationState(payer, nonce), "outer authorization not consumed");
        _assertTrue(!token.authorizationState(payer, innerNonce), "inner authorization consumed");

        // The refused settlement is still good once the first has returned.
        (bool settledLater,) = address(forwarder).call(innerCall);
        _assertTrue(settledLater, "the inner settlement could not be made afterwards");
        _assertEq(token.balanceOf(merchant), 2 * _MERCHANT_VALUE, "merchant balance after both");
    }

    /// @dev The same authorization presented again from inside a sound token, which has already
    ///      marked it used. The guard refuses the call before the token is asked.
    function testSameAuthorizationCannotBeSettledAgainFromInsideASoundToken() public {
        (bytes memory sameCall, bytes32 nonce) = _settleCall(_SALT);
        token.configureReentry(address(forwarder), sameCall, true);

        (uint8 v, bytes32 r, bytes32 s, bytes32 outerNonce) = _signDefault();
        _assertEq(outerNonce, nonce, "the nested call does not use the same authorization");
        _settleDefault(v, r, s);

        _assertReentryRefused();
        _assertSettledOnce();
        _assertTrue(token.authorizationState(payer, nonce), "authorization not consumed");
    }

    /// @dev Defence in depth. A token that calls out before it marks the authorization used is
    ///      broken: without a guard the same authorization could be settled twice from inside
    ///      that call, charging the payer twice. The guard refuses the nested call, so even this
    ///      token settles the authorization once.
    function testBrokenTokenThatCallsOutBeforeConsumingCannotSettleTheSameAuthorizationTwice()
        public
    {
        (bytes memory sameCall, bytes32 nonce) = _settleCall(_SALT);
        token.configureReentry(address(forwarder), sameCall, false);

        (uint8 v, bytes32 r, bytes32 s, bytes32 outerNonce) = _signDefault();
        _assertEq(outerNonce, nonce, "the nested call does not use the same authorization");
        _settleDefault(v, r, s);

        _assertReentryRefused();
        _assertSettledOnce();
        _assertTrue(token.authorizationState(payer, nonce), "authorization not consumed");
    }

    /// @dev The guard is released when a settlement returns, and when one reverts.
    function testGuardIsReleasedAfterASettlementAndAfterARevert() public {
        (uint8 v, bytes32 r, bytes32 s,) = _signDefault();
        _settleDefault(v, r, s);

        // A replay reverts inside the token, after the guard was taken.
        vm.expectRevert(MockERC3009Token.AuthorizationUsed.selector);
        _settleDefault(v, r, s);

        (bytes memory nextCall,) = _settleCall(keccak256("intent-3"));
        (bool settled,) = address(forwarder).call(nextCall);
        _assertTrue(settled, "a later settlement was blocked by the guard");
        _assertEq(token.balanceOf(merchant), 2 * _MERCHANT_VALUE, "merchant balance");
    }

    function testZeroIntentSaltSettles() public {
        (uint8 v, bytes32 r, bytes32 s, bytes32 nonce) =
            _sign(_PAYER_KEY, payer, merchant, feeReceiver, _FEE_VALUE, bytes32(0));

        forwarder.settle(
            IERC3009ForwarderSplit.Split(
                address(token),
                payer,
                merchant,
                _MERCHANT_VALUE,
                feeReceiver,
                _FEE_VALUE,
                _VALID_AFTER,
                _VALID_BEFORE,
                bytes32(0)
            ),
            v,
            r,
            s
        );

        _assertEq(token.balanceOf(merchant), _MERCHANT_VALUE, "merchant balance");
        _assertEq(token.balanceOf(feeReceiver), _FEE_VALUE, "fee balance");
        _assertTrue(token.authorizationState(payer, nonce), "authorization not consumed");
    }

    function testMerchantMayAlsoBeTheFeeReceiver() public {
        (uint8 v, bytes32 r, bytes32 s, bytes32 nonce) =
            _sign(_PAYER_KEY, payer, merchant, merchant, _FEE_VALUE, _SALT);

        vm.expectEmit(true, true, true, true, address(forwarder));
        emit Settled(address(token), merchant, merchant, payer, nonce, _MERCHANT_VALUE, _FEE_VALUE);
        forwarder.settle(
            IERC3009ForwarderSplit.Split(
                address(token),
                payer,
                merchant,
                _MERCHANT_VALUE,
                merchant,
                _FEE_VALUE,
                _VALID_AFTER,
                _VALID_BEFORE,
                _SALT
            ),
            v,
            r,
            s
        );

        _assertEq(token.balanceOf(merchant), _MERCHANT_VALUE + _FEE_VALUE, "merchant balance");
        _assertEq(token.balanceOf(address(forwarder)), 0, "forwarder balance");
    }

    /// @dev The payer commits to the zero address. The fee then goes to whoever calls `settle`,
    ///      and `Settled` names the address that was paid.
    function testZeroFeeReceiverPaysTheCaller() public {
        address submitter = address(0x5B17);
        (uint8 v, bytes32 r, bytes32 s, bytes32 nonce) =
            _sign(_PAYER_KEY, payer, merchant, address(0), _FEE_VALUE, _SALT);

        vm.expectEmit(true, true, true, true, address(forwarder));
        emit Settled(address(token), merchant, submitter, payer, nonce, _MERCHANT_VALUE, _FEE_VALUE);
        vm.prank(submitter);
        forwarder.settle(
            IERC3009ForwarderSplit.Split(
                address(token),
                payer,
                merchant,
                _MERCHANT_VALUE,
                address(0),
                _FEE_VALUE,
                _VALID_AFTER,
                _VALID_BEFORE,
                _SALT
            ),
            v,
            r,
            s
        );

        _assertEq(token.balanceOf(merchant), _MERCHANT_VALUE, "merchant balance");
        _assertEq(token.balanceOf(submitter), _FEE_VALUE, "submitter balance");
        _assertEq(token.balanceOf(address(0)), 0, "zero address balance");
        _assertEq(token.balanceOf(address(forwarder)), 0, "forwarder balance");
        _assertTrue(token.authorizationState(payer, nonce), "authorization not consumed");
    }

    /// @dev One signature with a zero fee receiver can be settled by any caller, and only once.
    function testZeroFeeReceiverSignatureWorksForAnyCallerOnce() public {
        address first = address(0x1111);
        address second = address(0x2222);
        (uint8 v, bytes32 r, bytes32 s,) =
            _sign(_PAYER_KEY, payer, merchant, address(0), _FEE_VALUE, _SALT);

        vm.prank(first);
        forwarder.settle(
            IERC3009ForwarderSplit.Split(
                address(token),
                payer,
                merchant,
                _MERCHANT_VALUE,
                address(0),
                _FEE_VALUE,
                _VALID_AFTER,
                _VALID_BEFORE,
                _SALT
            ),
            v,
            r,
            s
        );
        _assertEq(token.balanceOf(first), _FEE_VALUE, "first caller balance");

        vm.expectRevert(MockERC3009Token.AuthorizationUsed.selector);
        vm.prank(second);
        forwarder.settle(
            IERC3009ForwarderSplit.Split(
                address(token),
                payer,
                merchant,
                _MERCHANT_VALUE,
                address(0),
                _FEE_VALUE,
                _VALID_AFTER,
                _VALID_BEFORE,
                _SALT
            ),
            v,
            r,
            s
        );
        _assertEq(token.balanceOf(second), 0, "second caller balance");
    }

    /// @dev A fee transfer to a caller that cannot receive it undoes the whole settlement.
    function testFeeTransferFailureToTheCallerRollsBack() public {
        address submitter = address(0x5B17);
        (uint8 v, bytes32 r, bytes32 s, bytes32 nonce) =
            _sign(_PAYER_KEY, payer, merchant, address(0), _FEE_VALUE, _SALT);
        token.setFailRecipient(submitter, true);

        vm.expectRevert(
            abi.encodeWithSelector(
                ERC3009ForwarderSplit.SafeTransferFailed.selector,
                address(token),
                submitter,
                _FEE_VALUE
            )
        );
        vm.prank(submitter);
        forwarder.settle(
            IERC3009ForwarderSplit.Split(
                address(token),
                payer,
                merchant,
                _MERCHANT_VALUE,
                address(0),
                _FEE_VALUE,
                _VALID_AFTER,
                _VALID_BEFORE,
                _SALT
            ),
            v,
            r,
            s
        );

        _assertRollback(nonce);
    }

    function testTamperedSettlementFieldInvalidatesSignature() public {
        (uint8 v, bytes32 r, bytes32 s,) = _signDefault();

        vm.expectRevert(MockERC3009Token.InvalidSignature.selector);
        forwarder.settle(
            IERC3009ForwarderSplit.Split(
                address(token),
                payer,
                address(0xCAFE),
                _MERCHANT_VALUE,
                feeReceiver,
                _FEE_VALUE,
                _VALID_AFTER,
                _VALID_BEFORE,
                _SALT
            ),
            v,
            r,
            s
        );
    }

    function testEverySettlementFieldChangesCommitment() public {
        bytes32 baseline = _defaultNonce(forwarder);
        MockERC3009Token otherToken = new MockERC3009Token();

        _assertNotEq(
            baseline,
            forwarder.computeNonce(
                IERC3009ForwarderSplit.Split(
                    address(otherToken),
                    payer,
                    merchant,
                    _MERCHANT_VALUE,
                    feeReceiver,
                    _FEE_VALUE,
                    _VALID_AFTER,
                    _VALID_BEFORE,
                    _SALT
                )
            ),
            "token"
        );
        _assertNotEq(
            baseline,
            forwarder.computeNonce(
                IERC3009ForwarderSplit.Split(
                    address(token),
                    address(0xA11CE),
                    merchant,
                    _MERCHANT_VALUE,
                    feeReceiver,
                    _FEE_VALUE,
                    _VALID_AFTER,
                    _VALID_BEFORE,
                    _SALT
                )
            ),
            "from"
        );
        _assertNotEq(
            baseline,
            forwarder.computeNonce(
                IERC3009ForwarderSplit.Split(
                    address(token),
                    payer,
                    address(0xCAFE),
                    _MERCHANT_VALUE,
                    feeReceiver,
                    _FEE_VALUE,
                    _VALID_AFTER,
                    _VALID_BEFORE,
                    _SALT
                )
            ),
            "merchant"
        );
        _assertNotEq(
            baseline,
            forwarder.computeNonce(
                IERC3009ForwarderSplit.Split(
                    address(token),
                    payer,
                    merchant,
                    _MERCHANT_VALUE + 1,
                    feeReceiver,
                    _FEE_VALUE,
                    _VALID_AFTER,
                    _VALID_BEFORE,
                    _SALT
                )
            ),
            "merchant value"
        );
        _assertNotEq(
            baseline,
            forwarder.computeNonce(
                IERC3009ForwarderSplit.Split(
                    address(token),
                    payer,
                    merchant,
                    _MERCHANT_VALUE,
                    address(0xFADE),
                    _FEE_VALUE,
                    _VALID_AFTER,
                    _VALID_BEFORE,
                    _SALT
                )
            ),
            "fee receiver"
        );
        _assertNotEq(
            baseline,
            forwarder.computeNonce(
                IERC3009ForwarderSplit.Split(
                    address(token),
                    payer,
                    merchant,
                    _MERCHANT_VALUE,
                    feeReceiver,
                    _FEE_VALUE + 1,
                    _VALID_AFTER,
                    _VALID_BEFORE,
                    _SALT
                )
            ),
            "fee value"
        );
        _assertNotEq(
            baseline,
            forwarder.computeNonce(
                IERC3009ForwarderSplit.Split(
                    address(token),
                    payer,
                    merchant,
                    _MERCHANT_VALUE,
                    feeReceiver,
                    _FEE_VALUE,
                    _VALID_AFTER + 1,
                    _VALID_BEFORE,
                    _SALT
                )
            ),
            "valid after"
        );
        _assertNotEq(
            baseline,
            forwarder.computeNonce(
                IERC3009ForwarderSplit.Split(
                    address(token),
                    payer,
                    merchant,
                    _MERCHANT_VALUE,
                    feeReceiver,
                    _FEE_VALUE,
                    _VALID_AFTER,
                    _VALID_BEFORE + 1,
                    _SALT
                )
            ),
            "valid before"
        );
        _assertNotEq(
            baseline,
            forwarder.computeNonce(
                IERC3009ForwarderSplit.Split(
                    address(token),
                    payer,
                    merchant,
                    _MERCHANT_VALUE,
                    feeReceiver,
                    _FEE_VALUE,
                    _VALID_AFTER,
                    _VALID_BEFORE,
                    bytes32(uint256(_SALT) + 1)
                )
            ),
            "intent salt"
        );

        vm.chainId(31338);
        _assertNotEq(baseline, _defaultNonce(forwarder), "chain id");
        vm.chainId(31337);

        ERC3009ForwarderSplit otherForwarder = new ERC3009ForwarderSplit();
        _assertNotEq(baseline, _defaultNonce(otherForwarder), "forwarder");
    }

    function testValidityBoundsAreEnforcedByToken() public {
        (uint8 v, bytes32 r, bytes32 s,) = _signDefault();

        vm.warp(_VALID_AFTER);
        vm.expectRevert(MockERC3009Token.AuthorizationNotYetValid.selector);
        _settleDefault(v, r, s);

        vm.warp(_VALID_BEFORE);
        vm.expectRevert(MockERC3009Token.AuthorizationExpired.selector);
        _settleDefault(v, r, s);
    }

    function testMerchantTransferFailureRollsBackAuthorizationAndReceipt() public {
        (uint8 v, bytes32 r, bytes32 s, bytes32 nonce) = _signDefault();
        token.setFailRecipient(merchant, true);

        vm.expectRevert(
            abi.encodeWithSelector(
                ERC3009ForwarderSplit.SafeTransferFailed.selector,
                address(token),
                merchant,
                _MERCHANT_VALUE
            )
        );
        _settleDefault(v, r, s);

        _assertRollback(nonce);
    }

    function testFeeTransferFailureRollsBackAuthorizationAndMerchantTransfer() public {
        (uint8 v, bytes32 r, bytes32 s, bytes32 nonce) = _signDefault();
        token.setFailRecipient(feeReceiver, true);

        vm.expectRevert(
            abi.encodeWithSelector(
                ERC3009ForwarderSplit.SafeTransferFailed.selector,
                address(token),
                feeReceiver,
                _FEE_VALUE
            )
        );
        _settleDefault(v, r, s);

        _assertRollback(nonce);
    }

    function testSettledEventIndexesTokenAndRecipients() public {
        (uint8 v, bytes32 r, bytes32 s, bytes32 nonce) = _signDefault();

        vm.expectEmit(true, true, true, true, address(forwarder));
        emit Settled(
            address(token), merchant, feeReceiver, payer, nonce, _MERCHANT_VALUE, _FEE_VALUE
        );
        _settleDefault(v, r, s);
    }

    function testDeterministicCreate2DeploymentHasNoConstructorArguments() public {
        bytes32 salt = keccak256("canonical-test-deployment");
        bytes memory creationCode = type(ERC3009ForwarderSplit).creationCode;
        address expected = address(
            uint160(
                uint256(
                    keccak256(
                        abi.encodePacked(bytes1(0xff), address(this), salt, keccak256(creationCode))
                    )
                )
            )
        );

        ERC3009ForwarderSplit deployed = new ERC3009ForwarderSplit{ salt: salt }();
        _assertEq(address(deployed), expected, "CREATE2 address");
    }

    // --- What the forwarder makes of a token's answer to `transfer` ---------------------------

    /// @dev Some tokens return nothing from `transfer`. That is accepted.
    function testTransferReturningNothingIsAccepted() public {
        _assertTransferResponseAccepted(hex"");
    }

    function testTransferReturningTrueIsAccepted() public {
        _assertTransferResponseAccepted(abi.encode(true));
    }

    /// @dev Only the first word of the answer is read. More data after a first word of one is
    ///      accepted, deliberately: what follows has no meaning for an ERC-20 `transfer`.
    function testTransferReturningTrueFollowedByMoreDataIsAccepted() public {
        _assertTransferResponseAccepted(abi.encode(uint256(1), uint256(0)));
        _assertTransferResponseAccepted(abi.encode(uint256(1), type(uint256).max));
        _assertTransferResponseAccepted(abi.encodePacked(uint256(1), bytes1(0xff)));
    }

    /// @dev The size of the answer is the token's choice. A large answer that begins with one is
    ///      accepted; it only makes that token's own settlements cost more gas. A token is trusted
    ///      to be what the parties chose, and a hostile one is outside what the forwarder defends
    ///      against.
    function testTransferReturningALargeAnswerIsAccepted() public {
        bytes memory large = new bytes(8192);
        large[31] = 0x01;
        _assertTransferResponseAccepted(large);
    }

    function testTransferReturningFalseIsRefused() public {
        _assertTransferResponseRefused(abi.encode(false), false);
    }

    /// @dev Fewer than 32 bytes is not a boolean, whatever the bytes are.
    function testTransferReturningAShortValueIsRefused() public {
        _assertTransferResponseRefused(hex"01", false);
        _assertTransferResponseRefused(hex"00", false);
        _assertTransferResponseRefused(
            hex"00000000000000000000000000000000000000000000000000000000000001", false
        );
    }

    /// @dev A full word that is neither zero nor one is not `true`.
    function testTransferReturningAWordOtherThanOneIsRefused() public {
        _assertTransferResponseRefused(abi.encode(uint256(2)), false);
        _assertTransferResponseRefused(abi.encode(type(uint256).max), false);
        // The byte 0x01 at the wrong end of the word.
        _assertTransferResponseRefused(abi.encodePacked(bytes1(0x01), bytes31(0)), false);
        // A first word that is not one is refused even when a later word is.
        _assertTransferResponseRefused(abi.encode(uint256(0), uint256(1)), false);
    }

    /// @dev A `transfer` that reverts fails the settlement, with or without revert data, and
    ///      whatever that data is.
    function testRevertingTransferIsRefused() public {
        _assertTransferResponseRefused(hex"", true);
        _assertTransferResponseRefused(abi.encodeWithSignature("Error(string)", "no"), true);
        // Revert data that would read as `true` had the call succeeded.
        _assertTransferResponseRefused(abi.encode(true), true);
    }

    /// @dev The forwarder does not measure what it receives: it pays out what it asked the token
    ///      to collect. A token that delivers less, as one charging a fee on transfer does, leaves
    ///      the forwarder short, and with no balance of its own the settlement reverts. Such
    ///      tokens are not supported, and this is how they fail.
    function testTokenThatDeliversLessThanAskedRevertsWhenTheForwarderHoldsNone() public {
        ReturnDataToken short = new ReturnDataToken();
        short.mint(payer, _MERCHANT_VALUE + _FEE_VALUE);
        short.setTransferResponse(abi.encode(true), false);
        short.setShortfall(1);

        // The merchant can be paid in full; the fee is then one unit more than what is left.
        vm.expectRevert(
            abi.encodeWithSelector(
                ERC3009ForwarderSplit.SafeTransferFailed.selector,
                address(short),
                feeReceiver,
                _FEE_VALUE
            )
        );
        forwarder.settle(_returnDataSplit(short), 27, bytes32(0), bytes32(0));

        // With no fee, the merchant's own amount is one unit more than what arrived.
        IERC3009ForwarderSplit.Split memory noFee = _returnDataSplit(short);
        noFee.feeValue = 0;
        vm.expectRevert(
            abi.encodeWithSelector(
                ERC3009ForwarderSplit.SafeTransferFailed.selector,
                address(short),
                merchant,
                _MERCHANT_VALUE
            )
        );
        forwarder.settle(noFee, 27, bytes32(0), bytes32(0));

        _assertEq(short.balanceOf(payer), _MERCHANT_VALUE + _FEE_VALUE, "payer balance changed");
        _assertEq(short.balanceOf(merchant), 0, "merchant balance changed");
        _assertEq(short.balanceOf(feeReceiver), 0, "fee balance changed");
        _assertEq(short.balanceOf(address(forwarder)), 0, "forwarder retained funds");
    }

    function _returnDataSplit(ReturnDataToken answering)
        private
        view
        returns (IERC3009ForwarderSplit.Split memory)
    {
        return IERC3009ForwarderSplit.Split(
            address(answering),
            payer,
            merchant,
            _MERCHANT_VALUE,
            feeReceiver,
            _FEE_VALUE,
            _VALID_AFTER,
            _VALID_BEFORE,
            _SALT
        );
    }

    function _assertTransferResponseAccepted(bytes memory response) private {
        ReturnDataToken answering = new ReturnDataToken();
        answering.mint(payer, _MERCHANT_VALUE + _FEE_VALUE);
        answering.setTransferResponse(response, false);

        forwarder.settle(_returnDataSplit(answering), 27, bytes32(0), bytes32(0));

        _assertEq(answering.balanceOf(merchant), _MERCHANT_VALUE, "merchant balance");
        _assertEq(answering.balanceOf(feeReceiver), _FEE_VALUE, "fee balance");
        _assertEq(answering.balanceOf(address(forwarder)), 0, "forwarder balance");
        _assertEq(answering.balanceOf(payer), 0, "payer balance");
    }

    function _assertTransferResponseRefused(bytes memory response, bool reverts) private {
        ReturnDataToken answering = new ReturnDataToken();
        answering.mint(payer, _MERCHANT_VALUE + _FEE_VALUE);
        answering.setTransferResponse(response, reverts);

        // The first transfer, to the merchant, is the one that is refused.
        vm.expectRevert(
            abi.encodeWithSelector(
                ERC3009ForwarderSplit.SafeTransferFailed.selector,
                address(answering),
                merchant,
                _MERCHANT_VALUE
            )
        );
        forwarder.settle(_returnDataSplit(answering), 27, bytes32(0), bytes32(0));

        _assertEq(answering.balanceOf(payer), _MERCHANT_VALUE + _FEE_VALUE, "payer balance changed");
        _assertEq(answering.balanceOf(merchant), 0, "merchant balance changed");
        _assertEq(answering.balanceOf(feeReceiver), 0, "fee balance changed");
        _assertEq(answering.balanceOf(address(forwarder)), 0, "forwarder retained funds");
    }

    function testInputGuards() public {
        vm.expectRevert(ERC3009ForwarderSplit.ZeroToken.selector);
        _callWith(address(0), payer, merchant, 1, feeReceiver, 1, _SALT);

        vm.expectRevert(ERC3009ForwarderSplit.ZeroPayer.selector);
        _callWith(address(token), address(0), merchant, 1, feeReceiver, 1, _SALT);

        vm.expectRevert(ERC3009ForwarderSplit.ZeroMerchant.selector);
        _callWith(address(token), payer, address(0), 1, feeReceiver, 1, _SALT);

        vm.expectRevert(ERC3009ForwarderSplit.ZeroMerchantValue.selector);
        _callWith(address(token), payer, merchant, 0, feeReceiver, 1, _SALT);

        vm.expectRevert(ERC3009ForwarderSplit.ForwarderAsToken.selector);
        _callWith(address(forwarder), payer, merchant, 1, feeReceiver, 1, _SALT);

        vm.expectRevert(ERC3009ForwarderSplit.ForwarderAsRecipient.selector);
        _callWith(address(token), payer, address(forwarder), 1, feeReceiver, 1, _SALT);

        vm.expectRevert(ERC3009ForwarderSplit.ForwarderAsRecipient.selector);
        _callWith(address(token), payer, merchant, 1, address(forwarder), 1, _SALT);

        vm.expectRevert(ERC3009ForwarderSplit.TokenHasNoCode.selector);
        _callWith(address(0xDEAD), payer, merchant, 1, feeReceiver, 1, _SALT);
    }

    function _signDefault() private returns (uint8, bytes32, bytes32, bytes32) {
        return _signFor(_PAYER_KEY, payer);
    }

    function _signFor(uint256 signingKey, address from)
        private
        returns (uint8 v, bytes32 r, bytes32 s, bytes32 nonce)
    {
        return _sign(signingKey, from, merchant, feeReceiver, _FEE_VALUE, _SALT);
    }

    function _sign(
        uint256 signingKey,
        address from,
        address merchantAddress,
        address feeReceiverAddress,
        uint256 feeValue,
        bytes32 intentSalt
    ) private returns (uint8 v, bytes32 r, bytes32 s, bytes32 nonce) {
        nonce = forwarder.computeNonce(
            IERC3009ForwarderSplit.Split(
                address(token),
                from,
                merchantAddress,
                _MERCHANT_VALUE,
                feeReceiverAddress,
                feeValue,
                _VALID_AFTER,
                _VALID_BEFORE,
                intentSalt
            )
        );
        bytes32 digest = token.authorizationDigest(
            from, address(forwarder), _MERCHANT_VALUE + feeValue, _VALID_AFTER, _VALID_BEFORE, nonce
        );
        (v, r, s) = vm.sign(signingKey, digest);
    }

    /// @dev Calldata for a second, separately signed settlement of the default payment.
    function _settleCall(bytes32 intentSalt)
        private
        returns (bytes memory callData, bytes32 nonce)
    {
        uint8 v;
        bytes32 r;
        bytes32 s;
        (v, r, s, nonce) = _sign(_PAYER_KEY, payer, merchant, feeReceiver, _FEE_VALUE, intentSalt);
        callData = abi.encodeWithSelector(
            _SETTLE_VRS_SELECTOR,
            IERC3009ForwarderSplit.Split(
                address(token),
                payer,
                merchant,
                _MERCHANT_VALUE,
                feeReceiver,
                _FEE_VALUE,
                _VALID_AFTER,
                _VALID_BEFORE,
                intentSalt
            ),
            v,
            r,
            s
        );
    }

    function _settleDefault(uint8 v, bytes32 r, bytes32 s) private {
        forwarder.settle(
            IERC3009ForwarderSplit.Split(
                address(token),
                payer,
                merchant,
                _MERCHANT_VALUE,
                feeReceiver,
                _FEE_VALUE,
                _VALID_AFTER,
                _VALID_BEFORE,
                _SALT
            ),
            v,
            r,
            s
        );
    }

    function _callWith(
        address tokenAddress,
        address from,
        address merchantAddress,
        uint256 merchantValue,
        address feeReceiverAddress,
        uint256 feeValue,
        bytes32 intentSalt
    ) private {
        forwarder.settle(
            IERC3009ForwarderSplit.Split(
                tokenAddress,
                from,
                merchantAddress,
                merchantValue,
                feeReceiverAddress,
                feeValue,
                _VALID_AFTER,
                _VALID_BEFORE,
                intentSalt
            ),
            27,
            bytes32(0),
            bytes32(0)
        );
    }

    function _defaultNonce(ERC3009ForwarderSplit selectedForwarder) private view returns (bytes32) {
        return selectedForwarder.computeNonce(
            IERC3009ForwarderSplit.Split(
                address(token),
                payer,
                merchant,
                _MERCHANT_VALUE,
                feeReceiver,
                _FEE_VALUE,
                _VALID_AFTER,
                _VALID_BEFORE,
                _SALT
            )
        );
    }

    function _assertReentryRefused() private view {
        _assertTrue(token.reentryAttempted(), "nested settlement not attempted");
        _assertTrue(!token.reentrySucceeded(), "nested settlement was not refused");
        _assertTrue(
            token.reentryRevertSelector() == ERC3009ForwarderSplit.ReentrantCall.selector,
            "nested settlement failed for another reason than the guard"
        );
    }

    function _assertSettledOnce() private view {
        _assertEq(token.balanceOf(merchant), _MERCHANT_VALUE, "merchant balance");
        _assertEq(token.balanceOf(feeReceiver), _FEE_VALUE, "fee balance");
        _assertEq(token.balanceOf(address(forwarder)), 0, "forwarder balance");
        _assertEq(
            token.balanceOf(payer), 10_000_000 - (_MERCHANT_VALUE + _FEE_VALUE), "payer balance"
        );
    }

    function _assertRollback(bytes32 nonce) private view {
        _assertEq(token.balanceOf(payer), 10_000_000, "payer balance changed");
        _assertEq(token.balanceOf(merchant), 0, "merchant balance changed");
        _assertEq(token.balanceOf(feeReceiver), 0, "fee balance changed");
        _assertEq(token.balanceOf(address(forwarder)), 0, "forwarder retained funds");
        _assertTrue(!token.authorizationState(payer, nonce), "authorization consumed");
    }

    function _assertTrue(bool condition, string memory message) private pure {
        require(condition, message);
    }

    function _assertEq(uint256 actual, uint256 expected, string memory message) private pure {
        require(actual == expected, message);
    }

    function _assertEq(address actual, address expected, string memory message) private pure {
        require(actual == expected, message);
    }

    function _assertEq(bytes32 actual, bytes32 expected, string memory message) private pure {
        require(actual == expected, message);
    }

    function _assertNotEq(bytes32 actual, bytes32 expected, string memory message) private pure {
        require(actual != expected, message);
    }
}
