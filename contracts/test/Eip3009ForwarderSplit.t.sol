// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.30;

import { Eip3009ForwarderSplit } from "../src/Eip3009ForwarderSplit.sol";

interface Vm {
    function addr(uint256 privateKey) external returns (address);
    function sign(uint256 privateKey, bytes32 digest)
        external
        returns (uint8 v, bytes32 r, bytes32 s);
    function warp(uint256 timestamp) external;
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

contract MockEip3009Token {
    bytes32 public constant RECEIVE_WITH_AUTHORIZATION_TYPEHASH = keccak256(
        "ReceiveWithAuthorization(address from,address to,uint256 value,uint256 validAfter,uint256 validBefore,bytes32 nonce)"
    );
    bytes32 public immutable DOMAIN_SEPARATOR;

    mapping(address account => uint256 value) public balanceOf;
    mapping(address authorizer => mapping(bytes32 nonce => bool used)) public authorizationState;
    mapping(address recipient => bool fail) public failRecipient;
    address private _reentryTarget;
    bytes private _reentryData;
    bytes4 public reentryRevertSelector;

    error CallerNotPayee();
    error AuthorizationNotYetValid();
    error AuthorizationExpired();
    error AuthorizationUsed();
    error InvalidSignature();
    error InsufficientBalance();
    error ReentrySucceeded();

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

    function configureReentry(address target, bytes calldata callData) external {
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
        _tryReentry();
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
        _tryReentry();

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
        _transfer(from, to, value);
    }

    function _transfer(address from, address to, uint256 value) private {
        if (balanceOf[from] < value) revert InsufficientBalance();
        balanceOf[from] -= value;
        balanceOf[to] += value;
    }

    function _tryReentry() private {
        address target = _reentryTarget;
        if (target == address(0)) return;

        bytes memory callData = _reentryData;
        _reentryTarget = address(0);
        (bool success, bytes memory result) = target.call(callData);
        if (success) revert ReentrySucceeded();

        if (result.length >= 4) {
            bytes4 selector;
            assembly ("memory-safe") {
                selector := mload(add(result, 0x20))
            }
            reentryRevertSelector = selector;
        }
    }
}

contract Eip3009ForwarderSplitTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    uint256 private constant _PAYER_KEY = 0xA11CE;
    uint256 private constant _WALLET_OWNER_KEY = 0xB0B;
    uint256 private constant _MERCHANT_VALUE = 1_000_000;
    uint256 private constant _FEE_VALUE = 25_000;
    uint256 private constant _VALID_AFTER = 900;
    uint256 private constant _VALID_BEFORE = 2_000;
    bytes32 private constant _SALT = keccak256("intent-1");

    Eip3009ForwarderSplit private forwarder;
    MockEip3009Token private token;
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
        forwarder = new Eip3009ForwarderSplit();
        token = new MockEip3009Token();
        payer = vm.addr(_PAYER_KEY);
        merchant = address(0xBEEF);
        feeReceiver = address(0xFEE);
        token.mint(payer, 10_000_000);
    }

    function testStandardVRSSettlement() public {
        (uint8 v, bytes32 r, bytes32 s, bytes32 nonce) = _signFor(_PAYER_KEY, payer);

        forwarder.settle(
            address(token),
            payer,
            merchant,
            _MERCHANT_VALUE,
            feeReceiver,
            _FEE_VALUE,
            _VALID_AFTER,
            _VALID_BEFORE,
            _SALT,
            v,
            r,
            s
        );

        _assertEq(token.balanceOf(merchant), _MERCHANT_VALUE, "merchant balance");
        _assertEq(token.balanceOf(feeReceiver), _FEE_VALUE, "fee balance");
        _assertEq(token.balanceOf(address(forwarder)), 0, "forwarder balance");
        _assertTrue(token.authorizationState(payer, nonce), "authorization not consumed");
    }

    function testZeroFeeSettlementPaysOnlyTheMerchant() public {
        bytes32 nonce = forwarder.computeNonce(
            address(token),
            payer,
            merchant,
            _MERCHANT_VALUE,
            feeReceiver,
            0,
            _VALID_AFTER,
            _VALID_BEFORE,
            _SALT
        );
        bytes32 digest = token.authorizationDigest(
            payer, address(forwarder), _MERCHANT_VALUE, _VALID_AFTER, _VALID_BEFORE, nonce
        );
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(_PAYER_KEY, digest);

        vm.expectEmit(true, true, true, true, address(forwarder));
        emit Settled(address(token), merchant, feeReceiver, payer, nonce, _MERCHANT_VALUE, 0);
        forwarder.settle(
            address(token),
            payer,
            merchant,
            _MERCHANT_VALUE,
            feeReceiver,
            0,
            _VALID_AFTER,
            _VALID_BEFORE,
            _SALT,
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
            address(token),
            address(wallet),
            merchant,
            _MERCHANT_VALUE,
            feeReceiver,
            _FEE_VALUE,
            _VALID_AFTER,
            _VALID_BEFORE,
            _SALT,
            abi.encodePacked(r, s, v)
        );

        _assertEq(token.balanceOf(merchant), _MERCHANT_VALUE, "merchant balance");
        _assertEq(token.balanceOf(feeReceiver), _FEE_VALUE, "fee balance");
        _assertEq(token.balanceOf(address(forwarder)), 0, "forwarder balance");
    }

    function testRawAuthorizationCannotBypassSplit() public {
        (uint8 v, bytes32 r, bytes32 s, bytes32 nonce) = _signFor(_PAYER_KEY, payer);

        vm.expectRevert(MockEip3009Token.CallerNotPayee.selector);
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

        vm.expectRevert(MockEip3009Token.AuthorizationUsed.selector);
        _settleDefault(v, r, s);
    }

    function testReentrantTokenCannotEnterSettlement() public {
        bytes4 settleSelector = bytes4(
            keccak256(
                "settle(address,address,address,uint256,address,uint256,uint256,uint256,bytes32,bytes)"
            )
        );
        token.configureReentry(
            address(forwarder),
            abi.encodeWithSelector(
                settleSelector,
                address(token),
                payer,
                merchant,
                _MERCHANT_VALUE,
                feeReceiver,
                _FEE_VALUE,
                _VALID_AFTER,
                _VALID_BEFORE,
                _SALT,
                bytes("")
            )
        );

        (uint8 v, bytes32 r, bytes32 s,) = _signDefault();
        _settleDefault(v, r, s);

        _assertEq(
            uint256(uint32(token.reentryRevertSelector())),
            uint256(uint32(Eip3009ForwarderSplit.ReentrantCall.selector)),
            "reentry selector"
        );
    }

    function testTamperedSettlementFieldInvalidatesSignature() public {
        (uint8 v, bytes32 r, bytes32 s,) = _signDefault();

        vm.expectRevert(MockEip3009Token.InvalidSignature.selector);
        forwarder.settle(
            address(token),
            payer,
            address(0xCAFE),
            _MERCHANT_VALUE,
            feeReceiver,
            _FEE_VALUE,
            _VALID_AFTER,
            _VALID_BEFORE,
            _SALT,
            v,
            r,
            s
        );
    }

    function testEverySettlementFieldChangesCommitment() public {
        bytes32 baseline = _defaultNonce(forwarder);
        MockEip3009Token otherToken = new MockEip3009Token();

        _assertNotEq(
            baseline,
            forwarder.computeNonce(
                address(otherToken),
                payer,
                merchant,
                _MERCHANT_VALUE,
                feeReceiver,
                _FEE_VALUE,
                _VALID_AFTER,
                _VALID_BEFORE,
                _SALT
            ),
            "token"
        );
        _assertNotEq(
            baseline,
            forwarder.computeNonce(
                address(token),
                address(0xA11CE),
                merchant,
                _MERCHANT_VALUE,
                feeReceiver,
                _FEE_VALUE,
                _VALID_AFTER,
                _VALID_BEFORE,
                _SALT
            ),
            "from"
        );
        _assertNotEq(
            baseline,
            forwarder.computeNonce(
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
            "merchant"
        );
        _assertNotEq(
            baseline,
            forwarder.computeNonce(
                address(token),
                payer,
                merchant,
                _MERCHANT_VALUE + 1,
                feeReceiver,
                _FEE_VALUE,
                _VALID_AFTER,
                _VALID_BEFORE,
                _SALT
            ),
            "merchant value"
        );
        _assertNotEq(
            baseline,
            forwarder.computeNonce(
                address(token),
                payer,
                merchant,
                _MERCHANT_VALUE,
                address(0xFADE),
                _FEE_VALUE,
                _VALID_AFTER,
                _VALID_BEFORE,
                _SALT
            ),
            "fee receiver"
        );
        _assertNotEq(
            baseline,
            forwarder.computeNonce(
                address(token),
                payer,
                merchant,
                _MERCHANT_VALUE,
                feeReceiver,
                _FEE_VALUE + 1,
                _VALID_AFTER,
                _VALID_BEFORE,
                _SALT
            ),
            "fee value"
        );
        _assertNotEq(
            baseline,
            forwarder.computeNonce(
                address(token),
                payer,
                merchant,
                _MERCHANT_VALUE,
                feeReceiver,
                _FEE_VALUE,
                _VALID_AFTER + 1,
                _VALID_BEFORE,
                _SALT
            ),
            "valid after"
        );
        _assertNotEq(
            baseline,
            forwarder.computeNonce(
                address(token),
                payer,
                merchant,
                _MERCHANT_VALUE,
                feeReceiver,
                _FEE_VALUE,
                _VALID_AFTER,
                _VALID_BEFORE + 1,
                _SALT
            ),
            "valid before"
        );
        _assertNotEq(
            baseline,
            forwarder.computeNonce(
                address(token),
                payer,
                merchant,
                _MERCHANT_VALUE,
                feeReceiver,
                _FEE_VALUE,
                _VALID_AFTER,
                _VALID_BEFORE,
                bytes32(uint256(_SALT) + 1)
            ),
            "intent salt"
        );

        vm.chainId(31338);
        _assertNotEq(baseline, _defaultNonce(forwarder), "chain id");
        vm.chainId(31337);

        Eip3009ForwarderSplit otherForwarder = new Eip3009ForwarderSplit();
        _assertNotEq(baseline, _defaultNonce(otherForwarder), "forwarder");
        _assertEq(
            forwarder.COMMIT_VERSION(),
            keccak256("x402.eip3009-forwarder-split.provisional-v4"),
            "commit version"
        );
    }

    function testValidityBoundsAreEnforcedByToken() public {
        (uint8 v, bytes32 r, bytes32 s,) = _signDefault();

        vm.warp(_VALID_AFTER);
        vm.expectRevert(MockEip3009Token.AuthorizationNotYetValid.selector);
        _settleDefault(v, r, s);

        vm.warp(_VALID_BEFORE);
        vm.expectRevert(MockEip3009Token.AuthorizationExpired.selector);
        _settleDefault(v, r, s);
    }

    function testMerchantTransferFailureRollsBackAuthorizationAndReceipt() public {
        (uint8 v, bytes32 r, bytes32 s, bytes32 nonce) = _signDefault();
        token.setFailRecipient(merchant, true);

        vm.expectRevert(
            abi.encodeWithSelector(
                Eip3009ForwarderSplit.SafeTransferFailed.selector,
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
                Eip3009ForwarderSplit.SafeTransferFailed.selector,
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
        bytes memory creationCode = type(Eip3009ForwarderSplit).creationCode;
        address expected = address(
            uint160(
                uint256(
                    keccak256(
                        abi.encodePacked(bytes1(0xff), address(this), salt, keccak256(creationCode))
                    )
                )
            )
        );

        Eip3009ForwarderSplit deployed = new Eip3009ForwarderSplit{ salt: salt }();
        _assertEq(address(deployed), expected, "CREATE2 address");
    }

    function testInputGuards() public {
        vm.expectRevert(Eip3009ForwarderSplit.ZeroToken.selector);
        _callWith(address(0), payer, merchant, 1, feeReceiver, 1, _SALT);

        vm.expectRevert(Eip3009ForwarderSplit.ZeroSender.selector);
        _callWith(address(token), address(0), merchant, 1, feeReceiver, 1, _SALT);

        vm.expectRevert(Eip3009ForwarderSplit.ZeroMerchant.selector);
        _callWith(address(token), payer, address(0), 1, feeReceiver, 1, _SALT);

        vm.expectRevert(Eip3009ForwarderSplit.ZeroFeeReceiver.selector);
        _callWith(address(token), payer, merchant, 1, address(0), 1, _SALT);

        vm.expectRevert(Eip3009ForwarderSplit.ZeroMerchantValue.selector);
        _callWith(address(token), payer, merchant, 0, feeReceiver, 1, _SALT);

        vm.expectRevert(Eip3009ForwarderSplit.ZeroIntentSalt.selector);
        _callWith(address(token), payer, merchant, 1, feeReceiver, 1, bytes32(0));

        vm.expectRevert(Eip3009ForwarderSplit.IdenticalRecipients.selector);
        _callWith(address(token), payer, merchant, 1, merchant, 1, _SALT);

        vm.expectRevert(Eip3009ForwarderSplit.ForwarderAsToken.selector);
        _callWith(address(forwarder), payer, merchant, 1, feeReceiver, 1, _SALT);

        vm.expectRevert(Eip3009ForwarderSplit.ForwarderAsRecipient.selector);
        _callWith(address(token), payer, address(forwarder), 1, feeReceiver, 1, _SALT);

        vm.expectRevert(Eip3009ForwarderSplit.ForwarderAsRecipient.selector);
        _callWith(address(token), payer, merchant, 1, address(forwarder), 1, _SALT);

        vm.expectRevert(Eip3009ForwarderSplit.TokenHasNoCode.selector);
        _callWith(address(0xDEAD), payer, merchant, 1, feeReceiver, 1, _SALT);
    }

    function _signDefault() private returns (uint8, bytes32, bytes32, bytes32) {
        return _signFor(_PAYER_KEY, payer);
    }

    function _signFor(uint256 signingKey, address from)
        private
        returns (uint8 v, bytes32 r, bytes32 s, bytes32 nonce)
    {
        nonce = forwarder.computeNonce(
            address(token),
            from,
            merchant,
            _MERCHANT_VALUE,
            feeReceiver,
            _FEE_VALUE,
            _VALID_AFTER,
            _VALID_BEFORE,
            _SALT
        );
        bytes32 digest = token.authorizationDigest(
            from,
            address(forwarder),
            _MERCHANT_VALUE + _FEE_VALUE,
            _VALID_AFTER,
            _VALID_BEFORE,
            nonce
        );
        (v, r, s) = vm.sign(signingKey, digest);
    }

    function _settleDefault(uint8 v, bytes32 r, bytes32 s) private {
        forwarder.settle(
            address(token),
            payer,
            merchant,
            _MERCHANT_VALUE,
            feeReceiver,
            _FEE_VALUE,
            _VALID_AFTER,
            _VALID_BEFORE,
            _SALT,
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
            tokenAddress,
            from,
            merchantAddress,
            merchantValue,
            feeReceiverAddress,
            feeValue,
            _VALID_AFTER,
            _VALID_BEFORE,
            intentSalt,
            27,
            bytes32(0),
            bytes32(0)
        );
    }

    function _defaultNonce(Eip3009ForwarderSplit selectedForwarder) private view returns (bytes32) {
        return selectedForwarder.computeNonce(
            address(token),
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
