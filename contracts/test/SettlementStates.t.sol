// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.39;

import { ERC3009ForwarderSplit, IERC3009ForwarderSplit } from "../src/ERC3009ForwarderSplit.sol";
import { PermissiveSupplyControl } from "./PyusdIntegration.t.sol";

interface VmStates {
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
    function snapshotState() external returns (uint256 snapshotId);
    function revertToState(uint256 snapshotId) external returns (bool success);
}

/// @dev What the table needs from both tokens. USDC and PYUSD share these selectors.
interface IVendoredToken {
    function balanceOf(address account) external view returns (uint256);
    function authorizationState(address authorizer, bytes32 nonce) external view returns (bool);
    function DOMAIN_SEPARATOR() external view returns (bytes32);
    function mint(address to, uint256 amount) external;
    function pause() external;
    function unpause() external;
    function cancelAuthorization(address authorizer, bytes32 nonce, uint8 v, bytes32 r, bytes32 s)
        external;
}

interface IUsdcAdmin {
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
    function blacklist(address account) external;
    function unBlacklist(address account) external;
}

interface IPaxosAdmin {
    function initialize(
        uint48 initialDelay,
        address initialOwner,
        address pauser,
        address assetProtector
    ) external;
    function setSupplyControl(address supplyControlAddress) external;
    function freeze(address account) external;
    function unfreeze(address account) external;
}

/// @dev Every state a settlement can start from, with the two tokens whose deployed code runs in
///      this repository, enumerated rather than sampled. A state is the authorization's state,
///      the token's state (paused, or one party frozen), whether the forwarder holds a balance of
///      the token, and the overload used. From each, `settle` is called three times: in that
///      state, after the token's condition is lifted and the clock is inside the window, and once
///      more. After every call, whatever its outcome, the same invariants are checked:
///
///      1. The forwarder's balance of the token does not change.
///      2. The call succeeds only from an unused authorization inside its window, with the token
///         neither paused nor refusing any party, and only once.
///      3. On success the payer is charged `amount`, `payTo` receives `amount - feeAmount`, the
///         fee recipient receives `feeAmount`, and the authorization is used.
///      4. On failure no balance changes and the authorization's state is as it was.
contract SettlementStatesTest {
    VmStates private constant vm =
        VmStates(address(uint160(uint256(keccak256("hevm cheat code")))));

    address private constant _USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address private constant _USDC_IMPLEMENTATION = 0x43506849D7C04F9138D1A2050bbF3A0c054402dd;
    address private constant _USDC_SIGNATURE_CHECKER = 0x800C32EaA2a6c93cF4CB51794450ED77fBfbB172;
    address private constant _USDC_PROXY_ADMIN = 0x807a96288A1A408dBC13DE2b1d087d10356395d2;
    address private constant _PYUSD = 0x6c3ea9036406852006290770BEdFcAbA0e23A0e8;
    address private constant _PYUSD_IMPLEMENTATION = 0x8C35CaA5FD5bDC64b6B11344aD57594A3676256a;
    address private constant _PYUSD_PROXY_ADMIN = 0xC94BcF6e1d8B3558E3B62e743630D50497E3851C;
    // Both proxies use the ZeppelinOS slots.
    bytes32 private constant _IMPLEMENTATION_SLOT =
        0x7050c9e0f4ca769c69bd3a8ef740bc37934f8e2c036e5a723fd8ee048ed3f8c3;
    bytes32 private constant _ADMIN_SLOT =
        0x10d6a54a4754c8869d6886b5f5d7fbfa5b4522237ea5c60d11bc4e7a1ff9390b;

    bytes32 private constant _RECEIVE_WITH_AUTHORIZATION_TYPEHASH = keccak256(
        "ReceiveWithAuthorization(address from,address to,uint256 value,uint256 validAfter,uint256 validBefore,bytes32 nonce)"
    );
    bytes32 private constant _CANCEL_AUTHORIZATION_TYPEHASH =
        keccak256("CancelAuthorization(address authorizer,bytes32 nonce)");
    bytes4 private constant _SETTLE_VRS_SELECTOR = bytes4(
        keccak256(
            "settle((address,address,address,uint256,address,uint256,uint256,uint256,bytes32),uint8,bytes32,bytes32)"
        )
    );
    bytes4 private constant _SETTLE_BYTES_SELECTOR = bytes4(
        keccak256(
            "settle((address,address,address,uint256,address,uint256,uint256,uint256,bytes32),bytes)"
        )
    );

    uint256 private constant _PAYER_KEY = 0xA11CE;
    uint256 private constant _PAYER_FUNDS = 100_000_000;
    uint256 private constant _AMOUNT = 5_010_000;
    uint256 private constant _FEE_AMOUNT = 10_000;
    // More than one settlement pays out, so a token that let the forwarder pay from it could.
    uint256 private constant _HELD = 2 * _AMOUNT + 7;
    uint256 private constant _NOW = 1_000;

    // The authorization before the first call.
    uint8 private constant _UNUSED = 0;
    uint8 private constant _USED = 1;
    uint8 private constant _CANCELED = 2;
    uint8 private constant _NOT_YET_VALID = 3;
    uint8 private constant _EXPIRED = 4;
    uint8 private constant _AUTHORIZATION_STATES = 5;

    // The token during the first call.
    uint8 private constant _NORMAL = 0;
    uint8 private constant _PAUSED = 1;
    uint8 private constant _PAYER_FROZEN = 2;
    uint8 private constant _PAY_TO_FROZEN = 3;
    uint8 private constant _FEE_RECIPIENT_FROZEN = 4;
    uint8 private constant _SUBMITTER_FROZEN = 5;
    uint8 private constant _FORWARDER_FROZEN = 6;
    uint8 private constant _TOKEN_STATES = 7;

    struct Case {
        address token;
        uint8 authorization;
        uint8 tokenState;
        bool held;
        bool bytesSignature;
    }

    ERC3009ForwarderSplit private forwarder;
    address private payer;
    address private merchant = address(0xBEEF);
    address private feeRecipient = address(0xFEE);
    address private submitter = address(0x5B17);

    function setUp() public {
        vm.chainId(31337);
        vm.warp(_NOW);
        _installUsdc();
        _installPyusd();

        forwarder = new ERC3009ForwarderSplit();
        payer = vm.addr(_PAYER_KEY);
        IVendoredToken(_USDC).mint(payer, _PAYER_FUNDS);
        IVendoredToken(_PYUSD).mint(payer, _PAYER_FUNDS);
    }

    function testEveryStateWithUsdc() public {
        _everyState(_USDC);
    }

    function testEveryStateWithPyusd() public {
        _everyState(_PYUSD);
    }

    function _everyState(address token) private {
        uint256 initial = vm.snapshotState();
        for (uint8 authorization; authorization < _AUTHORIZATION_STATES; ++authorization) {
            for (uint8 tokenState; tokenState < _TOKEN_STATES; ++tokenState) {
                for (uint256 variant; variant < 4; ++variant) {
                    _run(Case(token, authorization, tokenState, variant & 1 != 0, variant & 2 != 0));
                    vm.revertToState(initial);
                }
            }
        }
    }

    function _run(Case memory c) private {
        vm.warp(_NOW);
        IERC3009ForwarderSplit.Split memory split = _split(c);
        bytes memory settleCall = _settleCall(c, split);
        _prepareAuthorization(c, split, settleCall);
        if (c.held) IVendoredToken(c.token).mint(address(forwarder), _HELD);

        _setTokenState(c, true);
        bool first = _attempt(
            c,
            split,
            settleCall,
            c.authorization == _UNUSED && c.tokenState == _NORMAL,
            "in that state"
        );

        _setTokenState(c, false);
        if (c.authorization == _NOT_YET_VALID) vm.warp(split.validAfter + 1);
        bool valid = c.authorization == _UNUSED || c.authorization == _NOT_YET_VALID;
        _attempt(c, split, settleCall, valid && !first, "with the condition lifted");

        _attempt(c, split, settleCall, false, "once more");
    }

    /// @dev One call to `settle`, as the submitter, and the four invariants. Returns whether it
    ///      settled.
    function _attempt(
        Case memory c,
        IERC3009ForwarderSplit.Split memory split,
        bytes memory settleCall,
        bool expectSettled,
        string memory stage
    ) private returns (bool settled) {
        IVendoredToken token = IVendoredToken(c.token);
        address paidFee = split.feeRecipient == address(0) ? submitter : split.feeRecipient;
        bytes32 nonce = forwarder.computeNonce(split);
        uint256 payerBefore = token.balanceOf(payer);
        uint256 merchantBefore = token.balanceOf(merchant);
        uint256 feeBefore = token.balanceOf(paidFee);
        uint256 forwarderBefore = token.balanceOf(address(forwarder));
        bool usedBefore = token.authorizationState(payer, nonce);

        vm.prank(submitter);
        (settled,) = address(forwarder).call(settleCall);

        _check(
            c, stage, settled == expectSettled, "settled when it should not have, or the reverse"
        );
        _check(
            c,
            stage,
            token.balanceOf(address(forwarder)) == forwarderBefore,
            "the forwarder's balance changed"
        );
        if (settled) {
            _check(
                c, stage, token.balanceOf(payer) == payerBefore - _AMOUNT, "payer charged wrongly"
            );
            _check(
                c,
                stage,
                token.balanceOf(merchant) == merchantBefore + _AMOUNT - _FEE_AMOUNT,
                "payTo paid wrongly"
            );
            _check(
                c, stage, token.balanceOf(paidFee) == feeBefore + _FEE_AMOUNT, "fee paid wrongly"
            );
            _check(c, stage, token.authorizationState(payer, nonce), "authorization not used");
        } else {
            _check(c, stage, token.balanceOf(payer) == payerBefore, "payer balance changed");
            _check(c, stage, token.balanceOf(merchant) == merchantBefore, "payTo balance changed");
            _check(c, stage, token.balanceOf(paidFee) == feeBefore, "fee balance changed");
            _check(
                c,
                stage,
                token.authorizationState(payer, nonce) == usedBefore,
                "authorization state changed"
            );
        }
    }

    /// @dev Puts the authorization into the case's starting state. Its validity window was set by
    ///      `_split`.
    function _prepareAuthorization(
        Case memory c,
        IERC3009ForwarderSplit.Split memory split,
        bytes memory settleCall
    ) private {
        if (c.authorization == _USED) {
            (bool settled,) = address(forwarder).call(settleCall);
            require(settled, "could not settle the authorization to be used");
        } else if (c.authorization == _CANCELED) {
            bytes32 nonce = forwarder.computeNonce(split);
            (uint8 v, bytes32 r, bytes32 s) = vm.sign(
                _PAYER_KEY,
                _typedDigest(
                    c.token, keccak256(abi.encode(_CANCEL_AUTHORIZATION_TYPEHASH, payer, nonce))
                )
            );
            IVendoredToken(c.token).cancelAuthorization(payer, nonce, v, r, s);
        }
    }

    /// @dev Pauses the token or freezes one party, or lifts that again. USDC blacklists an
    ///      account; PYUSD freezes it.
    function _setTokenState(Case memory c, bool on) private {
        if (c.tokenState == _NORMAL) return;
        if (c.tokenState == _PAUSED) {
            if (on) IVendoredToken(c.token).pause();
            else IVendoredToken(c.token).unpause();
            return;
        }
        address party;
        if (c.tokenState == _PAYER_FROZEN) party = payer;
        else if (c.tokenState == _PAY_TO_FROZEN) party = merchant;
        else if (c.tokenState == _FEE_RECIPIENT_FROZEN) party = feeRecipient;
        else if (c.tokenState == _SUBMITTER_FROZEN) party = submitter;
        else party = address(forwarder);

        if (c.token == _USDC) {
            if (on) IUsdcAdmin(_USDC).blacklist(party);
            else IUsdcAdmin(_USDC).unBlacklist(party);
        } else {
            if (on) IPaxosAdmin(_PYUSD).freeze(party);
            else IPaxosAdmin(_PYUSD).unfreeze(party);
        }
    }

    /// @dev The fee goes to a named recipient, except where the submitter is the party frozen:
    ///      there the payer commits to the zero address, so the fee goes to the submitter.
    function _split(Case memory c) private view returns (IERC3009ForwarderSplit.Split memory) {
        uint256 validAfter = _NOW - 100;
        uint256 validBefore = _NOW + 1_000;
        if (c.authorization == _NOT_YET_VALID) validAfter = _NOW + 100;
        if (c.authorization == _EXPIRED) (validAfter, validBefore) = (0, _NOW - 1);
        return IERC3009ForwarderSplit.Split(
            c.token,
            payer,
            merchant,
            _AMOUNT,
            c.tokenState == _SUBMITTER_FROZEN ? address(0) : feeRecipient,
            _FEE_AMOUNT,
            validAfter,
            validBefore,
            keccak256("settlement states")
        );
    }

    function _settleCall(Case memory c, IERC3009ForwarderSplit.Split memory split)
        private
        returns (bytes memory)
    {
        bytes32 nonce = forwarder.computeNonce(split);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(
            _PAYER_KEY,
            _typedDigest(
                c.token,
                keccak256(
                    abi.encode(
                        _RECEIVE_WITH_AUTHORIZATION_TYPEHASH,
                        payer,
                        address(forwarder),
                        split.amount,
                        split.validAfter,
                        split.validBefore,
                        nonce
                    )
                )
            )
        );
        return c.bytesSignature
            ? abi.encodeWithSelector(_SETTLE_BYTES_SELECTOR, split, abi.encodePacked(r, s, v))
            : abi.encodeWithSelector(_SETTLE_VRS_SELECTOR, split, v, r, s);
    }

    function _typedDigest(address token, bytes32 structHash) private view returns (bytes32) {
        return keccak256(
            abi.encodePacked("\x19\x01", IVendoredToken(token).DOMAIN_SEPARATOR(), structHash)
        );
    }

    function _installUsdc() private {
        vm.etch(_USDC, _runtime("vendor/onchain/ethereum/usdc.hex"));
        vm.etch(_USDC_IMPLEMENTATION, _runtime("vendor/onchain/ethereum/usdc_fiat_token_v2_2.hex"));
        vm.etch(
            _USDC_SIGNATURE_CHECKER, _runtime("vendor/onchain/ethereum/usdc_signature_checker.hex")
        );
        vm.store(_USDC, _IMPLEMENTATION_SLOT, bytes32(uint256(uint160(_USDC_IMPLEMENTATION))));
        vm.store(_USDC, _ADMIN_SLOT, bytes32(uint256(uint160(_USDC_PROXY_ADMIN))));

        IUsdcAdmin usdc = IUsdcAdmin(_USDC);
        usdc.initialize(
            "USD Coin", "USDC", "USD", 6, address(this), address(this), address(this), address(this)
        );
        usdc.initializeV2("USD Coin");
        usdc.initializeV2_1(address(this));
        usdc.initializeV2_2(new address[](0), "USDC");
        usdc.configureMinter(address(this), type(uint256).max);
    }

    function _installPyusd() private {
        vm.etch(_PYUSD, _runtime("vendor/onchain/ethereum/pyusd.hex"));
        vm.etch(_PYUSD_IMPLEMENTATION, _runtime("vendor/onchain/ethereum/pyusd_implementation.hex"));
        vm.store(_PYUSD, _IMPLEMENTATION_SLOT, bytes32(uint256(uint160(_PYUSD_IMPLEMENTATION))));
        vm.store(_PYUSD, _ADMIN_SLOT, bytes32(uint256(uint160(_PYUSD_PROXY_ADMIN))));

        IPaxosAdmin(_PYUSD).initialize(0, address(this), address(this), address(this));
        IPaxosAdmin(_PYUSD).setSupplyControl(address(new PermissiveSupplyControl()));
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

    function _check(Case memory c, string memory stage, bool condition, string memory failure)
        private
        pure
    {
        if (!condition) revert(string.concat(_label(c), ", ", stage, ": ", failure));
    }

    function _label(Case memory c) private pure returns (string memory) {
        string[5] memory authorizations = ["unused", "used", "canceled", "not yet valid", "expired"];
        string[7] memory tokenStates = [
            "normal",
            "paused",
            "payer frozen",
            "payTo frozen",
            "fee recipient frozen",
            "submitter frozen",
            "forwarder frozen"
        ];
        return string.concat(
            c.token == _USDC ? "USDC" : "PYUSD",
            ", ",
            authorizations[c.authorization],
            ", ",
            tokenStates[c.tokenState],
            c.held ? ", balance held" : ", no balance held",
            c.bytesSignature ? ", bytes" : ", v, r, s"
        );
    }
}
