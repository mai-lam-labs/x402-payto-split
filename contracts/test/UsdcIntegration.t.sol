// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.39;

import { ERC3009ForwarderSplit, IERC3009ForwarderSplit } from "../src/ERC3009ForwarderSplit.sol";

interface VmUsdc {
    function addr(uint256 privateKey) external returns (address);
    function sign(uint256 privateKey, bytes32 digest)
        external
        returns (uint8 v, bytes32 r, bytes32 s);
    function chainId(uint256 newChainId) external;
    function warp(uint256 timestamp) external;
    function prank(address sender) external;
    function readFile(string calldata path) external view returns (string memory data);
    function parseBytes(string calldata stringifiedValue) external pure returns (bytes memory value);
    function etch(address target, bytes calldata newRuntimeBytecode) external;
    function store(address target, bytes32 slot, bytes32 value) external;
    function expectRevert(bytes4 revertData) external;
    function expectCall(address callee, bytes calldata data, uint64 count) external;
}

interface IUsdcFiatToken {
    function initialize(
        string calldata tokenName,
        string calldata tokenSymbol,
        string calldata tokenCurrency,
        uint8 tokenDecimals,
        address newMasterMinter,
        address newPauser,
        address newBlacklister,
        address newOwner
    ) external;

    function initializeV2(string calldata newName) external;
    function initializeV2_1(address lostAndFound) external;
    function initializeV2_2(address[] calldata accountsToBlacklist, string calldata newSymbol)
        external;
    function configureMinter(address minter, uint256 minterAllowedAmount) external returns (bool);
    function mint(address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
    function authorizationState(address authorizer, bytes32 nonce) external view returns (bool);
    function DOMAIN_SEPARATOR() external view returns (bytes32);
    function cancelAuthorization(address authorizer, bytes32 nonce, uint8 v, bytes32 r, bytes32 s)
        external;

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

/// @dev Deliberately does not interpret the signature as ECDSA. It demonstrates that USDC's
///      linked SignatureChecker forwards arbitrary bytes to an ERC-1271 account.
contract ArbitrarySignatureWallet {
    bytes4 private constant _MAGIC_VALUE = 0x1626ba7e;
    mapping(bytes32 digest => bytes32 signatureHash) private _approved;

    function approve(bytes32 digest, bytes calldata signature) external {
        _approved[digest] = keccak256(signature);
    }

    function isValidSignature(bytes32 digest, bytes calldata signature)
        external
        view
        returns (bytes4)
    {
        return _approved[digest] == keccak256(signature) ? _MAGIC_VALUE : bytes4(0xffffffff);
    }
}

contract UsdcIntegrationTest {
    VmUsdc private constant vm = VmUsdc(address(uint160(uint256(keccak256("hevm cheat code")))));

    address private constant _USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address private constant _IMPLEMENTATION = 0x43506849D7C04F9138D1A2050bbF3A0c054402dd;
    address private constant _SIGNATURE_CHECKER = 0x800C32EaA2a6c93cF4CB51794450ED77fBfbB172;
    bytes32 private constant _IMPLEMENTATION_SLOT =
        0x7050c9e0f4ca769c69bd3a8ef740bc37934f8e2c036e5a723fd8ee048ed3f8c3;
    bytes32 private constant _ADMIN_SLOT =
        0x10d6a54a4754c8869d6886b5f5d7fbfa5b4522237ea5c60d11bc4e7a1ff9390b;
    address private constant _MAINNET_PROXY_ADMIN = 0x807a96288A1A408dBC13DE2b1d087d10356395d2;

    bytes32 private constant _EIP712_DOMAIN_TYPEHASH = keccak256(
        "EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"
    );
    bytes32 private constant _RECEIVE_WITH_AUTHORIZATION_TYPEHASH = keccak256(
        "ReceiveWithAuthorization(address from,address to,uint256 value,uint256 validAfter,uint256 validBefore,bytes32 nonce)"
    );
    bytes32 private constant _CANCEL_AUTHORIZATION_TYPEHASH =
        keccak256("CancelAuthorization(address authorizer,bytes32 nonce)");

    uint256 private constant _PAYER_KEY = 0xA11CE;
    uint256 private constant _MERCHANT_AMOUNT = 5_000_000;
    uint256 private constant _FEE_AMOUNT = 10_000;
    uint256 private constant _AMOUNT = _MERCHANT_AMOUNT + _FEE_AMOUNT;
    uint256 private constant _VALID_AFTER = 900;
    uint256 private constant _VALID_BEFORE = 2_000;

    ERC3009ForwarderSplit private forwarder;
    IUsdcFiatToken private usdc;
    address private payer;
    address private merchant;
    address private feeRecipient;

    function setUp() public {
        vm.chainId(31337);
        vm.warp(1_000);
        _installMainnetUsdcRuntime();
        _initializeUsdc();

        forwarder = new ERC3009ForwarderSplit();
        payer = vm.addr(_PAYER_KEY);
        merchant = address(0xBEEF);
        feeRecipient = address(0xFEE);
        _assertTrue(usdc.mint(payer, 100_000_000), "USDC mint failed");
    }

    function testRealUsdcStandardVRSSettlement() public {
        bytes32 salt = keccak256("real-usdc-eoa");
        bytes32 nonce = _nonce(payer, salt);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(_PAYER_KEY, _digest(payer, nonce));

        forwarder.settle(
            IERC3009ForwarderSplit.Split(
                _USDC,
                payer,
                merchant,
                _AMOUNT,
                feeRecipient,
                _FEE_AMOUNT,
                _VALID_AFTER,
                _VALID_BEFORE,
                salt
            ),
            v,
            r,
            s
        );

        _assertBalances();
        _assertTrue(usdc.authorizationState(payer, nonce), "authorization not consumed");
    }

    /// @dev USDC itself reverts on a used authorization. The forwarder refuses it first.
    function testRealUsdcReplayIsRefusedByTheForwarder() public {
        bytes32 salt = keccak256("real-usdc-replay");
        IERC3009ForwarderSplit.Split memory split = _split(payer, salt);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(_PAYER_KEY, _digest(payer, _nonce(payer, salt)));
        forwarder.settle(split, v, r, s);

        vm.expectCall(_USDC, abi.encodePacked(IUsdcFiatToken.receiveWithAuthorization.selector), 0);
        vm.expectRevert(ERC3009ForwarderSplit.AuthorizationUsedOrCanceled.selector);
        forwarder.settle(split, v, r, s);

        _assertBalances();
        _assertEq(usdc.balanceOf(payer), 100_000_000 - _AMOUNT, "payer USDC balance");
    }

    /// @dev An authorization the payer canceled at USDC is refused before collection.
    function testRealUsdcCanceledAuthorizationIsRefused() public {
        bytes32 salt = keccak256("real-usdc-canceled");
        bytes32 nonce = _nonce(payer, salt);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(_PAYER_KEY, _digest(payer, nonce));
        (uint8 cv, bytes32 cr, bytes32 cs) = vm.sign(
            _PAYER_KEY,
            keccak256(
                abi.encodePacked(
                    "\x19\x01",
                    usdc.DOMAIN_SEPARATOR(),
                    keccak256(abi.encode(_CANCEL_AUTHORIZATION_TYPEHASH, payer, nonce))
                )
            )
        );
        usdc.cancelAuthorization(payer, nonce, cv, cr, cs);
        _assertTrue(usdc.authorizationState(payer, nonce), "authorization not canceled");

        vm.expectCall(_USDC, abi.encodePacked(IUsdcFiatToken.receiveWithAuthorization.selector), 0);
        vm.expectRevert(ERC3009ForwarderSplit.AuthorizationUsedOrCanceled.selector);
        forwarder.settle(_split(payer, salt), v, r, s);

        _assertEq(usdc.balanceOf(payer), 100_000_000, "payer USDC balance");
        _assertEq(usdc.balanceOf(merchant), 0, "merchant USDC balance");
    }

    function testRealUsdcAcceptsArbitraryERC1271SignatureBytes() public {
        ArbitrarySignatureWallet wallet = new ArbitrarySignatureWallet();
        bytes32 salt = keccak256("real-usdc-arbitrary-1271");
        bytes32 nonce = _nonce(address(wallet), salt);
        bytes32 digest = _digest(address(wallet), nonce);
        bytes memory arbitrarySignature = abi.encode(
            "not an ECDSA signature",
            uint256(402),
            bytes31(hex"0102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f")
        );
        wallet.approve(digest, arbitrarySignature);
        _assertTrue(usdc.mint(address(wallet), _AMOUNT), "wallet mint failed");

        forwarder.settle(
            IERC3009ForwarderSplit.Split(
                _USDC,
                address(wallet),
                merchant,
                _AMOUNT,
                feeRecipient,
                _FEE_AMOUNT,
                _VALID_AFTER,
                _VALID_BEFORE,
                salt
            ),
            arbitrarySignature
        );

        _assertBalances();
        _assertEq(usdc.balanceOf(address(wallet)), 0, "wallet retained USDC");
        _assertTrue(
            usdc.authorizationState(address(wallet), nonce), "wallet authorization not consumed"
        );
    }

    function testRealUsdcRejectsUnapprovedArbitraryWalletSignature() public {
        ArbitrarySignatureWallet wallet = new ArbitrarySignatureWallet();
        bytes32 salt = keccak256("real-usdc-invalid-1271");
        bytes32 nonce = _nonce(address(wallet), salt);
        bytes memory unapprovedSignature = hex"0102030405";
        _assertTrue(usdc.mint(address(wallet), _AMOUNT), "wallet mint failed");

        (bool success,) = address(forwarder)
            .call(
                abi.encodeWithSelector(
                    bytes4(
                        keccak256(
                            "settle((address,address,address,uint256,address,uint256,uint256,uint256,bytes32),bytes)"
                        )
                    ),
                    IERC3009ForwarderSplit.Split(
                        _USDC,
                        address(wallet),
                        merchant,
                        _AMOUNT,
                        feeRecipient,
                        _FEE_AMOUNT,
                        _VALID_AFTER,
                        _VALID_BEFORE,
                        salt
                    ),
                    unapprovedSignature
                )
            );

        _assertTrue(!success, "unapproved signature succeeded");
        _assertTrue(
            !usdc.authorizationState(address(wallet), nonce), "failed authorization consumed"
        );
        _assertEq(usdc.balanceOf(address(wallet)), _AMOUNT, "wallet debited");
    }

    function testRealUsdcRawAuthorizationCannotBypassForwarder() public {
        bytes32 salt = keccak256("real-usdc-raw-call");
        bytes32 nonce = _nonce(payer, salt);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(_PAYER_KEY, _digest(payer, nonce));

        (bool success,) = _USDC.call(
            abi.encodeWithSelector(
                IUsdcFiatToken.receiveWithAuthorization.selector,
                payer,
                address(forwarder),
                _AMOUNT,
                _VALID_AFTER,
                _VALID_BEFORE,
                nonce,
                v,
                r,
                s
            )
        );

        _assertTrue(!success, "raw authorization succeeded");
        _assertTrue(!usdc.authorizationState(payer, nonce), "raw authorization consumed");
        _assertEq(usdc.balanceOf(address(forwarder)), 0, "forwarder received raw funds");
    }

    function testRealUsdcZeroFeeEoaSettlementThroughBytesOverload() public {
        bytes32 salt = keccak256("real-usdc-zero-fee");
        bytes32 nonce = forwarder.computeNonce(
            IERC3009ForwarderSplit.Split(
                _USDC,
                payer,
                merchant,
                _MERCHANT_AMOUNT,
                feeRecipient,
                0,
                _VALID_AFTER,
                _VALID_BEFORE,
                salt
            )
        );
        bytes32 structHash = keccak256(
            abi.encode(
                _RECEIVE_WITH_AUTHORIZATION_TYPEHASH,
                payer,
                address(forwarder),
                _MERCHANT_AMOUNT,
                _VALID_AFTER,
                _VALID_BEFORE,
                nonce
            )
        );
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(
            _PAYER_KEY, keccak256(abi.encodePacked("\x19\x01", usdc.DOMAIN_SEPARATOR(), structHash))
        );

        forwarder.settle(
            IERC3009ForwarderSplit.Split(
                _USDC,
                payer,
                merchant,
                _MERCHANT_AMOUNT,
                feeRecipient,
                0,
                _VALID_AFTER,
                _VALID_BEFORE,
                salt
            ),
            abi.encodePacked(r, s, v)
        );

        _assertEq(usdc.balanceOf(merchant), _MERCHANT_AMOUNT, "merchant USDC balance");
        _assertEq(usdc.balanceOf(feeRecipient), 0, "fee USDC balance");
        _assertEq(usdc.balanceOf(address(forwarder)), 0, "forwarder retained USDC");
        _assertEq(usdc.balanceOf(payer), 100_000_000 - _MERCHANT_AMOUNT, "payer USDC balance");
        _assertTrue(usdc.authorizationState(payer, nonce), "authorization not consumed");
    }

    function testInstalledUsdcDomainMatchesExpectedProxyDomain() public view {
        bytes32 expected = keccak256(
            abi.encode(
                _EIP712_DOMAIN_TYPEHASH, keccak256("USD Coin"), keccak256("2"), block.chainid, _USDC
            )
        );
        _assertEq(usdc.DOMAIN_SEPARATOR(), expected, "USDC domain separator");
    }

    function _installMainnetUsdcRuntime() private {
        vm.etch(_USDC, _runtime("vendor/onchain/ethereum/usdc.hex"));
        vm.etch(_IMPLEMENTATION, _runtime("vendor/onchain/ethereum/usdc_fiat_token_v2_2.hex"));
        vm.etch(_SIGNATURE_CHECKER, _runtime("vendor/onchain/ethereum/usdc_signature_checker.hex"));
        vm.store(_USDC, _IMPLEMENTATION_SLOT, bytes32(uint256(uint160(_IMPLEMENTATION))));
        vm.store(_USDC, _ADMIN_SLOT, bytes32(uint256(uint160(_MAINNET_PROXY_ADMIN))));
        usdc = IUsdcFiatToken(_USDC);
    }

    /// @dev With a zero fee recipient the real token pays the fee to whoever calls `settle`.
    function testRealUsdcZeroFeeRecipientPaysTheCaller() public {
        address submitter = address(0x5B17);
        bytes32 salt = keccak256("real-usdc-submitter");
        bytes32 nonce = forwarder.computeNonce(
            IERC3009ForwarderSplit.Split(
                _USDC,
                payer,
                merchant,
                _AMOUNT,
                address(0),
                _FEE_AMOUNT,
                _VALID_AFTER,
                _VALID_BEFORE,
                salt
            )
        );
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(_PAYER_KEY, _digest(payer, nonce));

        vm.prank(submitter);
        forwarder.settle(
            IERC3009ForwarderSplit.Split(
                _USDC,
                payer,
                merchant,
                _AMOUNT,
                address(0),
                _FEE_AMOUNT,
                _VALID_AFTER,
                _VALID_BEFORE,
                salt
            ),
            v,
            r,
            s
        );

        _assertEq(usdc.balanceOf(merchant), _MERCHANT_AMOUNT, "merchant USDC balance");
        _assertEq(usdc.balanceOf(submitter), _FEE_AMOUNT, "submitter USDC balance");
        _assertEq(usdc.balanceOf(feeRecipient), 0, "fee recipient USDC balance");
        _assertEq(usdc.balanceOf(address(forwarder)), 0, "forwarder retained USDC");
        _assertTrue(usdc.authorizationState(payer, nonce), "authorization not consumed");
    }

    function _initializeUsdc() private {
        usdc.initialize(
            "USD Coin", "USDC", "USD", 6, address(this), address(this), address(this), address(this)
        );
        usdc.initializeV2("USD Coin");
        usdc.initializeV2_1(address(this));
        usdc.initializeV2_2(new address[](0), "USDC");
        _assertTrue(usdc.configureMinter(address(this), type(uint256).max), "configure minter");
    }

    function _runtime(string memory path) private view returns (bytes memory) {
        bytes memory encoded = bytes(vm.readFile(path));
        while (
            encoded.length != 0
                && (encoded[encoded.length - 1] == bytes1("\n")
                    || encoded[encoded.length - 1] == bytes1("\r"))
        ) {
            assembly ("memory-safe") {
                mstore(encoded, sub(mload(encoded), 1))
            }
        }
        return vm.parseBytes(string(encoded));
    }

    function _nonce(address from, bytes32 salt) private view returns (bytes32) {
        return forwarder.computeNonce(_split(from, salt));
    }

    function _split(address from, bytes32 salt)
        private
        view
        returns (IERC3009ForwarderSplit.Split memory)
    {
        return IERC3009ForwarderSplit.Split(
            _USDC,
            from,
            merchant,
            _AMOUNT,
            feeRecipient,
            _FEE_AMOUNT,
            _VALID_AFTER,
            _VALID_BEFORE,
            salt
        );
    }

    function _digest(address from, bytes32 nonce) private view returns (bytes32) {
        bytes32 structHash = keccak256(
            abi.encode(
                _RECEIVE_WITH_AUTHORIZATION_TYPEHASH,
                from,
                address(forwarder),
                _AMOUNT,
                _VALID_AFTER,
                _VALID_BEFORE,
                nonce
            )
        );
        return keccak256(abi.encodePacked("\x19\x01", usdc.DOMAIN_SEPARATOR(), structHash));
    }

    function _assertBalances() private view {
        _assertEq(usdc.balanceOf(merchant), _MERCHANT_AMOUNT, "merchant USDC balance");
        _assertEq(usdc.balanceOf(feeRecipient), _FEE_AMOUNT, "fee USDC balance");
        _assertEq(usdc.balanceOf(address(forwarder)), 0, "forwarder retained USDC");
    }

    function _assertTrue(bool condition, string memory message) private pure {
        require(condition, message);
    }

    function _assertEq(uint256 actual, uint256 expected, string memory message) private pure {
        require(actual == expected, message);
    }

    function _assertEq(bytes32 actual, bytes32 expected, string memory message) private pure {
        require(actual == expected, message);
    }
}
