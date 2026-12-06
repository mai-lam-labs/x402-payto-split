// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.39;

import { ERC3009ForwarderSplit, IERC3009ForwarderSplit } from "../src/ERC3009ForwarderSplit.sol";

interface VmPyusd {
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
    function expectEmit(
        bool checkTopic1,
        bool checkTopic2,
        bool checkTopic3,
        bool checkData,
        address emitter
    ) external;
}

interface IPaxosToken {
    function initialize(
        uint48 initialDelay,
        address initialOwner,
        address pauser,
        address assetProtector
    ) external;
    function setSupplyControl(address supplyControlAddress) external;
    function mint(address account, uint256 amount) external;
    function name() external view returns (string memory);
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

/// @dev Stands in for Paxos's supply control contract, which decides who may mint. It allows
///      every mint, so the test can fund accounts.
contract PermissiveSupplyControl {
    function canMintToAddress(address, uint256, address) external pure { }
}

/// @dev The deployed PYUSD runtime. PYUSD returns without reverting when a used authorization is
///      presented again; USDP and USDG share that code. These tests show the token's behaviour and
///      that the forwarder refuses such an authorization before collecting.
contract PyusdIntegrationTest {
    VmPyusd private constant vm = VmPyusd(address(uint160(uint256(keccak256("hevm cheat code")))));

    address private constant _PYUSD = 0x6c3ea9036406852006290770BEdFcAbA0e23A0e8;
    address private constant _IMPLEMENTATION = 0x8C35CaA5FD5bDC64b6B11344aD57594A3676256a;
    bytes32 private constant _IMPLEMENTATION_SLOT =
        0x7050c9e0f4ca769c69bd3a8ef740bc37934f8e2c036e5a723fd8ee048ed3f8c3;
    bytes32 private constant _ADMIN_SLOT =
        0x10d6a54a4754c8869d6886b5f5d7fbfa5b4522237ea5c60d11bc4e7a1ff9390b;
    address private constant _MAINNET_PROXY_ADMIN = 0xC94BcF6e1d8B3558E3B62e743630D50497E3851C;

    bytes32 private constant _EIP712_DOMAIN_TYPEHASH = keccak256(
        "EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"
    );
    bytes32 private constant _RECEIVE_WITH_AUTHORIZATION_TYPEHASH = keccak256(
        "ReceiveWithAuthorization(address from,address to,uint256 value,uint256 validAfter,uint256 validBefore,bytes32 nonce)"
    );
    bytes32 private constant _CANCEL_AUTHORIZATION_TYPEHASH =
        keccak256("CancelAuthorization(address authorizer,bytes32 nonce)");

    uint256 private constant _PAYER_KEY = 0xA11CE;
    uint256 private constant _PAYER_FUNDS = 100_000_000;
    uint256 private constant _MERCHANT_AMOUNT = 5_000_000;
    uint256 private constant _FEE_AMOUNT = 10_000;
    uint256 private constant _AMOUNT = _MERCHANT_AMOUNT + _FEE_AMOUNT;
    uint256 private constant _VALID_AFTER = 900;
    uint256 private constant _VALID_BEFORE = 2_000;

    ERC3009ForwarderSplit private forwarder;
    IPaxosToken private pyusd;
    address private payer;
    address private merchant;
    address private feeRecipient;

    event AuthorizationAlreadyUsed(address indexed authorizer, bytes32 indexed nonce);

    function setUp() public {
        vm.chainId(31337);
        vm.warp(1_000);
        _installMainnetPyusdRuntime();
        pyusd.initialize(0, address(this), address(this), address(this));
        pyusd.setSupplyControl(address(new PermissiveSupplyControl()));

        forwarder = new ERC3009ForwarderSplit();
        payer = vm.addr(_PAYER_KEY);
        merchant = address(0xBEEF);
        feeRecipient = address(0xFEE);
        pyusd.mint(payer, _PAYER_FUNDS);
    }

    function testInstalledPyusdDomainMatchesExpectedProxyDomain() public view {
        bytes32 expected = keccak256(
            abi.encode(
                _EIP712_DOMAIN_TYPEHASH,
                keccak256("PayPal USD"),
                keccak256("1"),
                block.chainid,
                _PYUSD
            )
        );
        _assertEq(pyusd.DOMAIN_SEPARATOR(), expected, "PYUSD domain separator");
    }

    function testRealPyusdStandardVRSSettlement() public {
        bytes32 salt = keccak256("real-pyusd-eoa");
        (uint8 v, bytes32 r, bytes32 s, bytes32 nonce) = _sign(salt);

        forwarder.settle(_split(salt), v, r, s);

        _assertSettledOnce();
        _assertEq(pyusd.balanceOf(address(forwarder)), 0, "forwarder retained PYUSD");
        _assertTrue(pyusd.authorizationState(payer, nonce), "authorization not consumed");
    }

    function testRealPyusdBytesSettlement() public {
        bytes32 salt = keccak256("real-pyusd-bytes");
        (uint8 v, bytes32 r, bytes32 s, bytes32 nonce) = _sign(salt);

        forwarder.settle(_split(salt), abi.encodePacked(r, s, v));

        _assertSettledOnce();
        _assertEq(pyusd.balanceOf(address(forwarder)), 0, "forwarder retained PYUSD");
        _assertTrue(pyusd.authorizationState(payer, nonce), "authorization not consumed");
    }

    /// @dev The behaviour the forwarder's check exists for: presented with a used authorization,
    ///      PYUSD emits `AuthorizationAlreadyUsed`, moves nothing and returns.
    function testRealPyusdReturnsWithoutMovingAnythingForAUsedAuthorization() public {
        bytes32 salt = keccak256("real-pyusd-returns");
        (uint8 v, bytes32 r, bytes32 s, bytes32 nonce) = _sign(salt);
        forwarder.settle(_split(salt), v, r, s);

        vm.expectEmit(true, true, false, true, _PYUSD);
        emit AuthorizationAlreadyUsed(payer, nonce);
        vm.prank(address(forwarder));
        pyusd.receiveWithAuthorization(
            payer, address(forwarder), _AMOUNT, _VALID_AFTER, _VALID_BEFORE, nonce, v, r, s
        );

        _assertSettledOnce();
        _assertEq(pyusd.balanceOf(address(forwarder)), 0, "forwarder balance");
    }

    /// @dev A repeated settlement is refused through either overload, and a balance the forwarder
    ///      holds stays where it is.
    function testRealPyusdReplayIsRefusedAndAHeldBalanceStays() public {
        pyusd.mint(address(forwarder), 2 * _AMOUNT);
        bytes32 salt = keccak256("real-pyusd-replay");
        (uint8 v, bytes32 r, bytes32 s,) = _sign(salt);
        forwarder.settle(_split(salt), v, r, s);

        vm.expectRevert(ERC3009ForwarderSplit.AuthorizationUsedOrCanceled.selector);
        forwarder.settle(_split(salt), v, r, s);
        vm.expectRevert(ERC3009ForwarderSplit.AuthorizationUsedOrCanceled.selector);
        forwarder.settle(_split(salt), abi.encodePacked(r, s, v));

        _assertSettledOnce();
        _assertEq(pyusd.balanceOf(address(forwarder)), 2 * _AMOUNT, "forwarder balance");
    }

    /// @dev An authorization the payer canceled at PYUSD is refused before collection.
    function testRealPyusdCanceledAuthorizationIsRefused() public {
        bytes32 salt = keccak256("real-pyusd-canceled");
        (uint8 v, bytes32 r, bytes32 s, bytes32 nonce) = _sign(salt);
        (uint8 cv, bytes32 cr, bytes32 cs) = vm.sign(
            _PAYER_KEY,
            _typedDigest(keccak256(abi.encode(_CANCEL_AUTHORIZATION_TYPEHASH, payer, nonce)))
        );
        pyusd.cancelAuthorization(payer, nonce, cv, cr, cs);
        _assertTrue(pyusd.authorizationState(payer, nonce), "authorization not canceled");

        vm.expectCall(_PYUSD, abi.encodePacked(IPaxosToken.receiveWithAuthorization.selector), 0);
        vm.expectRevert(ERC3009ForwarderSplit.AuthorizationUsedOrCanceled.selector);
        forwarder.settle(_split(salt), v, r, s);

        _assertEq(pyusd.balanceOf(payer), _PAYER_FUNDS, "payer PYUSD balance");
        _assertEq(pyusd.balanceOf(merchant), 0, "merchant PYUSD balance");
    }

    function _installMainnetPyusdRuntime() private {
        vm.etch(_PYUSD, _runtime("vendor/onchain/ethereum/pyusd.hex"));
        vm.etch(_IMPLEMENTATION, _runtime("vendor/onchain/ethereum/pyusd_implementation.hex"));
        vm.store(_PYUSD, _IMPLEMENTATION_SLOT, bytes32(uint256(uint160(_IMPLEMENTATION))));
        vm.store(_PYUSD, _ADMIN_SLOT, bytes32(uint256(uint160(_MAINNET_PROXY_ADMIN))));
        pyusd = IPaxosToken(_PYUSD);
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

    function _split(bytes32 salt) private view returns (IERC3009ForwarderSplit.Split memory) {
        return IERC3009ForwarderSplit.Split(
            _PYUSD,
            payer,
            merchant,
            _AMOUNT,
            feeRecipient,
            _FEE_AMOUNT,
            _VALID_AFTER,
            _VALID_BEFORE,
            salt
        );
    }

    function _sign(bytes32 salt) private returns (uint8 v, bytes32 r, bytes32 s, bytes32 nonce) {
        nonce = forwarder.computeNonce(_split(salt));
        (v, r, s) = vm.sign(
            _PAYER_KEY,
            _typedDigest(
                keccak256(
                    abi.encode(
                        _RECEIVE_WITH_AUTHORIZATION_TYPEHASH,
                        payer,
                        address(forwarder),
                        _AMOUNT,
                        _VALID_AFTER,
                        _VALID_BEFORE,
                        nonce
                    )
                )
            )
        );
    }

    function _typedDigest(bytes32 structHash) private view returns (bytes32) {
        return keccak256(abi.encodePacked("\x19\x01", pyusd.DOMAIN_SEPARATOR(), structHash));
    }

    function _assertSettledOnce() private view {
        _assertEq(pyusd.balanceOf(merchant), _MERCHANT_AMOUNT, "merchant PYUSD balance");
        _assertEq(pyusd.balanceOf(feeRecipient), _FEE_AMOUNT, "fee PYUSD balance");
        _assertEq(pyusd.balanceOf(payer), _PAYER_FUNDS - _AMOUNT, "payer PYUSD balance");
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
