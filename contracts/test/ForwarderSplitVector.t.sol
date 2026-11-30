// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.39;

import { ERC3009ForwarderSplit, IERC3009ForwarderSplit } from "../src/ERC3009ForwarderSplit.sol";

interface VmVector {
    function chainId(uint256 newChainId) external;
    function readFile(string calldata path) external view returns (string memory data);
    function parseJsonAddress(string calldata json, string calldata key)
        external
        pure
        returns (address);
    function parseJsonUint(string calldata json, string calldata key)
        external
        pure
        returns (uint256);
    function parseJsonBytes32(string calldata json, string calldata key)
        external
        pure
        returns (bytes32);
    function parseJsonBytes(string calldata json, string calldata key)
        external
        pure
        returns (bytes memory);
    function parseJsonString(string calldata json, string calldata key)
        external
        pure
        returns (string memory);
    function etch(address target, bytes calldata newRuntimeBytecode) external;
}

contract ForwarderSplitVectorTest {
    VmVector private constant vm =
        VmVector(address(uint160(uint256(keccak256("hevm cheat code")))));

    struct VectorFields {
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

    function testLanguageNeutralCommitmentAndCalldataVector() public {
        string memory json = vm.readFile("vectors/erc3009-forwarder-split.json");
        (address forwarderAddress, VectorFields memory fields, bytes32 nonce) = _commitment(json);

        require(fields.feeReceiver != address(0), "vector names no fee receiver");
        _assertCalldata(json, fields);
        _assertWireMapping(json, fields);
        _assertTypedData(json, fields, forwarderAddress, nonce, true);
    }

    /// @dev With a zero fee recipient the payer commits to the zero address, and the settlement
    ///      call carries it. The forwarder pays the fee to whoever makes the call.
    function testZeroFeeRecipientVector() public {
        string memory json = vm.readFile("vectors/erc3009-forwarder-split.submitter.json");
        (address forwarderAddress, VectorFields memory fields, bytes32 nonce) = _commitment(json);

        require(fields.feeReceiver == address(0), "vector names a fee receiver");
        _assertCalldata(json, fields);
        _assertWireMapping(json, fields);
        _assertTypedData(json, fields, forwarderAddress, nonce, true);
    }

    /// @dev The bytes vector carries a 65-byte signature that is not ECDSA. It must be passed
    ///      unchanged to the bytes overload; its length must not select the v, r, s overload.
    function testBytesSignatureVector() public {
        string memory json = vm.readFile("vectors/erc3009-forwarder-split.bytes.json");
        (address forwarderAddress, VectorFields memory fields, bytes32 nonce) = _commitment(json);

        _assertWireMapping(json, fields);
        _assertTypedData(json, fields, forwarderAddress, nonce, false);

        bytes memory signature = vm.parseJsonBytes(json, ".typedData.signature");
        require(signature.length == 65, "bytes vector signature length");
        bytes memory calldataExpected = abi.encodeWithSelector(
            bytes4(
                keccak256(
                    "settle((address,address,address,uint256,address,uint256,uint256,uint256,bytes32),bytes)"
                )
            ),
            IERC3009ForwarderSplit.Split(
                fields.token,
                fields.from,
                fields.merchant,
                fields.merchantValue,
                fields.feeReceiver,
                fields.feeValue,
                fields.validAfter,
                fields.validBefore,
                fields.intentSalt
            ),
            signature
        );
        require(
            keccak256(calldataExpected)
                == keccak256(vm.parseJsonBytes(json, ".settlementCalldata")),
            "bytes settlement calldata mismatch"
        );
    }

    /// @dev Installs the forwarder at the vector's address and chain and recomputes the nonce.
    function _commitment(string memory json)
        private
        returns (address forwarderAddress, VectorFields memory fields, bytes32 nonce)
    {
        forwarderAddress = vm.parseJsonAddress(json, ".commitment.forwarder");
        ERC3009ForwarderSplit implementation = new ERC3009ForwarderSplit();
        vm.etch(forwarderAddress, address(implementation).code);
        vm.chainId(vm.parseJsonUint(json, ".commitment.chainId"));

        ERC3009ForwarderSplit forwarder = ERC3009ForwarderSplit(forwarderAddress);
        fields = _readFields(json);
        nonce = forwarder.computeNonce(
            IERC3009ForwarderSplit.Split(
                fields.token,
                fields.from,
                fields.merchant,
                fields.merchantValue,
                fields.feeReceiver,
                fields.feeValue,
                fields.validAfter,
                fields.validBefore,
                fields.intentSalt
            )
        );
        require(nonce == vm.parseJsonBytes32(json, ".nonce"), "nonce vector mismatch");
    }

    /// @dev The wire requirement must map onto the commitment as the specification states:
    ///      `payTo` is the merchant and receives `amount - extra.feeAmount`.
    function _assertWireMapping(string memory json, VectorFields memory fields) private pure {
        require(
            vm.parseJsonAddress(json, ".paymentRequirements.asset") == fields.token, "wire asset"
        );
        require(
            vm.parseJsonAddress(json, ".paymentRequirements.payTo") == fields.merchant, "wire payTo"
        );
        require(
            vm.parseJsonAddress(json, ".paymentRequirements.extra.feeRecipient")
                == fields.feeReceiver,
            "wire feeRecipient"
        );
        uint256 amount = vm.parseJsonUint(json, ".paymentRequirements.amount");
        uint256 feeAmount = vm.parseJsonUint(json, ".paymentRequirements.extra.feeAmount");
        require(feeAmount == fields.feeValue, "wire feeAmount");
        require(amount - feeAmount == fields.merchantValue, "wire merchant amount");
    }

    /// @dev Recomputes the ERC-712 digest without the SDK and, for an ECDSA vector, recovers the
    ///      signer.
    function _assertTypedData(
        string memory json,
        VectorFields memory fields,
        address forwarderAddress,
        bytes32 nonce,
        bool recoverSigner
    ) private pure {
        bytes32 domainSeparator = keccak256(
            abi.encode(
                keccak256(
                    "EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"
                ),
                keccak256(bytes(vm.parseJsonString(json, ".typedData.domain.name"))),
                keccak256(bytes(vm.parseJsonString(json, ".typedData.domain.version"))),
                vm.parseJsonUint(json, ".typedData.domain.chainId"),
                vm.parseJsonAddress(json, ".typedData.domain.verifyingContract")
            )
        );
        bytes32 structHash = keccak256(
            abi.encode(
                keccak256(
                    "ReceiveWithAuthorization(address from,address to,uint256 value,uint256 validAfter,uint256 validBefore,bytes32 nonce)"
                ),
                fields.from,
                forwarderAddress,
                fields.merchantValue + fields.feeValue,
                fields.validAfter,
                fields.validBefore,
                nonce
            )
        );
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", domainSeparator, structHash));
        require(digest == vm.parseJsonBytes32(json, ".typedData.digest"), "digest vector mismatch");
        if (!recoverSigner) return;

        bytes memory signature = vm.parseJsonBytes(json, ".typedData.signature");
        bytes32 r;
        bytes32 s;
        uint8 v;
        assembly ("memory-safe") {
            r := mload(add(signature, 0x20))
            s := mload(add(signature, 0x40))
            v := byte(0, mload(add(signature, 0x60)))
        }
        require(ecrecover(digest, v, r, s) == fields.from, "signature does not recover to from");
    }

    function _assertCalldata(string memory json, VectorFields memory fields) private pure {
        bytes memory signature = vm.parseJsonBytes(json, ".typedData.signature");
        require(signature.length == 65, "vector signature length");
        bytes32 r;
        bytes32 s;
        uint8 v;
        assembly ("memory-safe") {
            r := mload(add(signature, 0x20))
            s := mload(add(signature, 0x40))
            v := byte(0, mload(add(signature, 0x60)))
        }
        bytes memory calldataExpected = abi.encodeWithSelector(
            bytes4(
                keccak256(
                    "settle((address,address,address,uint256,address,uint256,uint256,uint256,bytes32),uint8,bytes32,bytes32)"
                )
            ),
            IERC3009ForwarderSplit.Split(
                fields.token,
                fields.from,
                fields.merchant,
                fields.merchantValue,
                fields.feeReceiver,
                fields.feeValue,
                fields.validAfter,
                fields.validBefore,
                fields.intentSalt
            ),
            v,
            r,
            s
        );
        require(
            keccak256(calldataExpected)
                == keccak256(vm.parseJsonBytes(json, ".settlementCalldata")),
            "settlement calldata mismatch"
        );
    }

    function _readFields(string memory json) private pure returns (VectorFields memory fields) {
        fields.token = vm.parseJsonAddress(json, ".commitment.token");
        fields.from = vm.parseJsonAddress(json, ".commitment.from");
        fields.merchant = vm.parseJsonAddress(json, ".commitment.merchant");
        fields.merchantValue = vm.parseJsonUint(json, ".commitment.merchantValue");
        fields.feeReceiver = vm.parseJsonAddress(json, ".commitment.feeReceiver");
        fields.feeValue = vm.parseJsonUint(json, ".commitment.feeValue");
        fields.validAfter = vm.parseJsonUint(json, ".commitment.validAfter");
        fields.validBefore = vm.parseJsonUint(json, ".commitment.validBefore");
        fields.intentSalt = vm.parseJsonBytes32(json, ".commitment.intentSalt");
    }
}
