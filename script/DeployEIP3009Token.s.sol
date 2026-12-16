// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {EIP3009Token} from "../src/EIP3009Token.sol";

/// @notice Token deploy karne ka script.
/// Chalane ka tareeqa: forge script script/DeployEIP3009Token.s.sol --rpc-url <url> --broadcast --private-key <key>
contract DeployEIP3009Token is Script {
    // 1,000,000 SUSD (18 decimals)
    uint256 public constant INITIAL_SUPPLY = 1_000_000 ether;

    function run() external returns (EIP3009Token token) {
        vm.startBroadcast(); // is ke baad wali calls asal transactions banengi
        token = new EIP3009Token(INITIAL_SUPPLY);
        vm.stopBroadcast();

        console.log("EIP3009Token deployed at:", address(token));
    }
}
