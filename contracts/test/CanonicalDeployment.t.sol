// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.39;

import { ERC3009ForwarderSplit, IERC3009ForwarderSplit } from "../src/ERC3009ForwarderSplit.sol";

interface VmCanonicalDeployment {
    function readFile(string calldata path) external view returns (string memory);
    function parseJsonAddress(string calldata json, string calldata key)
        external
        pure
        returns (address);
    function parseJsonBytes32(string calldata json, string calldata key)
        external
        pure
        returns (bytes32);
    function parseJsonBytes(string calldata json, string calldata key)
        external
        pure
        returns (bytes memory);
    function etch(address target, bytes calldata code) external;
}

contract CanonicalDeploymentTest {
    VmCanonicalDeployment private constant vm =
        VmCanonicalDeployment(address(uint160(uint256(keccak256("hevm cheat code")))));

    bytes private constant _ARACHNID_RUNTIME =
        hex"7fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffe03601600081602082378035828234f58015156039578182fd5b8082525050506014600cf3";

    function testManifestAndArachnidDeploymentMatchCreationBytecode() public {
        string memory json = vm.readFile("deployments/erc3009-forwarder-split.json");
        address factory = vm.parseJsonAddress(json, ".factory.address");
        address expected = vm.parseJsonAddress(json, ".deployment.address");
        bytes32 salt = vm.parseJsonBytes32(json, ".salt");
        bytes32 expectedFactoryHash = vm.parseJsonBytes32(json, ".factory.runtimeCodeHash");
        bytes32 expectedInitCodeHash = vm.parseJsonBytes32(json, ".initCode.keccak256");
        bytes32 expectedRuntimeCodeHash = vm.parseJsonBytes32(json, ".runtimeCode.keccak256");
        bytes memory initCode = type(ERC3009ForwarderSplit).creationCode;

        _assertEq(keccak256(initCode), expectedInitCodeHash, "init code hash");
        _assertEq(
            expected,
            address(
                uint160(
                    uint256(
                        keccak256(
                            abi.encodePacked(bytes1(0xff), factory, salt, expectedInitCodeHash)
                        )
                    )
                )
            ),
            "CREATE2 address"
        );

        vm.etch(factory, _ARACHNID_RUNTIME);
        _assertEq(factory.codehash, expectedFactoryHash, "factory runtime hash");

        (bool success, bytes memory result) = factory.call(abi.encodePacked(salt, initCode));
        require(success, "Arachnid deployment failed");
        require(result.length == 20, "unexpected factory result");

        address returned;
        assembly ("memory-safe") {
            returned := shr(96, mload(add(result, 0x20)))
        }
        _assertEq(returned, expected, "factory return address");
        _assertEq(expected.codehash, expectedRuntimeCodeHash, "deployed runtime hash");

        // The manifest's interface identifier is derived from the SDK's ABI, so this also checks
        // that the SDK and the contract agree on the forwarder interface.
        bytes4 interfaceId = bytes4(vm.parseJsonBytes(json, ".interfaceId"));
        require(interfaceId == type(IERC3009ForwarderSplit).interfaceId, "manifest interface id");
        require(
            ERC3009ForwarderSplit(expected).supportsInterface(interfaceId),
            "deployed forwarder interface"
        );
    }

    function _assertEq(address actual, address expected, string memory reason) private pure {
        require(actual == expected, reason);
    }

    function _assertEq(bytes32 actual, bytes32 expected, string memory reason) private pure {
        require(actual == expected, reason);
    }
}
