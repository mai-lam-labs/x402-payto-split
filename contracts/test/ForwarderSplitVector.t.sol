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

    function testLanguageNeutralCommitmentAndCalldataVector() public {
        string memory json = vm.readFile("vectors/erc3009-forwarder-split.json");
        (address forwarderAddress, IERC3009ForwarderSplit.Split memory split, bytes32 nonce) =
            _commitment(json);

        require(split.feeRecipient != address(0), "vector names no fee recipient");
        _assertCalldata(json, split);
        _assertWireMapping(json, split);
        _assertTypedData(json, split, forwarderAddress, nonce, true);
    }

    /// @dev With a zero fee recipient the payer commits to the zero address, and the settlement
    ///      call carries it. The forwarder pays the fee to whoever makes the call.
    function testZeroFeeRecipientVector() public {
        string memory json = vm.readFile("vectors/erc3009-forwarder-split.submitter.json");
        (address forwarderAddress, IERC3009ForwarderSplit.Split memory split, bytes32 nonce) =
            _commitment(json);

        require(split.feeRecipient == address(0), "vector names a fee recipient");
        _assertCalldata(json, split);
        _assertWireMapping(json, split);
        _assertTypedData(json, split, forwarderAddress, nonce, true);
    }

    /// @dev The bytes vector carries a 65-byte signature that is not ECDSA. It must be passed
    ///      unchanged to the bytes overload; its length must not select the v, r, s overload.
    function testBytesSignatureVector() public {
        string memory json = vm.readFile("vectors/erc3009-forwarder-split.bytes.json");
        (address forwarderAddress, IERC3009ForwarderSplit.Split memory split, bytes32 nonce) =
            _commitment(json);

        _assertWireMapping(json, split);
        _assertTypedData(json, split, forwarderAddress, nonce, false);

        bytes memory signature = vm.parseJsonBytes(json, ".typedData.signature");
        require(signature.length == 65, "bytes vector signature length");
        bytes memory calldataExpected = abi.encodeWithSelector(
            bytes4(
                keccak256(
                    "settle((address,address,address,uint256,address,uint256,uint256,uint256,bytes32),bytes)"
                )
            ),
            split,
            signature
        );
        require(
            keccak256(calldataExpected)
                == keccak256(vm.parseJsonBytes(json, ".settlementCalldata")),
            "bytes settlement calldata mismatch"
        );
    }

    /// @dev Installs the forwarder at the vector's address and chain, recomputes the nonce, and
    ///      checks the vector's intermediate EIP-712 values against an independent computation
    ///      from the type strings.
    function _commitment(string memory json)
        private
        returns (address forwarderAddress, IERC3009ForwarderSplit.Split memory split, bytes32 nonce)
    {
        forwarderAddress = vm.parseJsonAddress(json, ".commitment.domain.verifyingContract");
        ERC3009ForwarderSplit implementation = new ERC3009ForwarderSplit();
        vm.etch(forwarderAddress, address(implementation).code);
        vm.chainId(vm.parseJsonUint(json, ".commitment.domain.chainId"));

        split = _readSplit(json);
        nonce = ERC3009ForwarderSplit(forwarderAddress).computeNonce(split);
        require(nonce == vm.parseJsonBytes32(json, ".nonce"), "nonce vector mismatch");

        require(
            keccak256(bytes(vm.parseJsonString(json, ".commitment.primaryType")))
                == keccak256("Split"),
            "commitment primary type"
        );
        bytes32 domainSeparator = keccak256(
            abi.encode(
                keccak256(
                    "EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"
                ),
                keccak256(bytes(vm.parseJsonString(json, ".commitment.domain.name"))),
                keccak256(bytes(vm.parseJsonString(json, ".commitment.domain.version"))),
                block.chainid,
                forwarderAddress
            )
        );
        bytes32 structHash = keccak256(
            abi.encode(
                keccak256(
                    "Split(address asset,address from,address payTo,uint256 amount,address feeRecipient,uint256 feeAmount,uint256 validAfter,uint256 validBefore,bytes32 intentSalt)"
                ),
                split.asset,
                split.from,
                split.payTo,
                split.amount,
                split.feeRecipient,
                split.feeAmount,
                split.validAfter,
                split.validBefore,
                split.intentSalt
            )
        );
        require(
            domainSeparator == vm.parseJsonBytes32(json, ".commitmentHashes.domainSeparator"),
            "commitment domain separator"
        );
        require(
            structHash == vm.parseJsonBytes32(json, ".commitmentHashes.structHash"),
            "commitment struct hash"
        );
        require(
            keccak256(abi.encodePacked("\x19\x01", domainSeparator, structHash)) == nonce,
            "nonce is not the EIP-712 hash of the commitment"
        );
    }

    /// @dev The wire requirement must map onto the commitment as the specification states: the
    ///      fields carry the wire names and values.
    function _assertWireMapping(string memory json, IERC3009ForwarderSplit.Split memory split)
        private
        pure
    {
        require(
            vm.parseJsonAddress(json, ".paymentRequirements.asset") == split.asset, "wire asset"
        );
        require(
            vm.parseJsonAddress(json, ".paymentRequirements.payTo") == split.payTo, "wire payTo"
        );
        require(
            vm.parseJsonAddress(json, ".paymentRequirements.extra.feeRecipient")
                == split.feeRecipient,
            "wire feeRecipient"
        );
        require(
            vm.parseJsonUint(json, ".paymentRequirements.amount") == split.amount, "wire amount"
        );
        require(
            vm.parseJsonUint(json, ".paymentRequirements.extra.feeAmount") == split.feeAmount,
            "wire feeAmount"
        );
    }

    /// @dev Recomputes the token's EIP-712 digest without the SDK and, for an ECDSA vector,
    ///      recovers the signer.
    function _assertTypedData(
        string memory json,
        IERC3009ForwarderSplit.Split memory split,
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
                split.from,
                forwarderAddress,
                split.amount,
                split.validAfter,
                split.validBefore,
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
        require(ecrecover(digest, v, r, s) == split.from, "signature does not recover to from");
    }

    function _assertCalldata(string memory json, IERC3009ForwarderSplit.Split memory split)
        private
        pure
    {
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
            split,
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

    function _readSplit(string memory json)
        private
        pure
        returns (IERC3009ForwarderSplit.Split memory split)
    {
        split.asset = vm.parseJsonAddress(json, ".commitment.message.asset");
        split.from = vm.parseJsonAddress(json, ".commitment.message.from");
        split.payTo = vm.parseJsonAddress(json, ".commitment.message.payTo");
        split.amount = vm.parseJsonUint(json, ".commitment.message.amount");
        split.feeRecipient = vm.parseJsonAddress(json, ".commitment.message.feeRecipient");
        split.feeAmount = vm.parseJsonUint(json, ".commitment.message.feeAmount");
        split.validAfter = vm.parseJsonUint(json, ".commitment.message.validAfter");
        split.validBefore = vm.parseJsonUint(json, ".commitment.message.validBefore");
        split.intentSalt = vm.parseJsonBytes32(json, ".commitment.message.intentSalt");
    }
}
