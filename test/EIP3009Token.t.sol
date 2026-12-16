// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {EIP3009Token} from "../src/EIP3009Token.sol";
import {DeployEIP3009Token} from "../script/DeployEIP3009Token.s.sol";

contract EIP3009TokenTest is Test {
    EIP3009Token token;

    // Ali token ka malik hai (us ki private key se signature banega)
    uint256 aliKey = 0xA11CE;
    address ali;
    address bilal = makeAddr("bilal"); // receiver
    address relayer = makeAddr("relayer"); // gas bharne wala
    uint256 hackerKey = 0xBAD;

    bytes32 constant NONCE = keccak256("random-nonce-1"); // random bytes32 nonce
    uint256 constant START = 1_000_000; // test ka "abhi" ka waqt

    event AuthorizationUsed(address indexed authorizer, bytes32 indexed nonce);
    event AuthorizationCanceled(address indexed authorizer, bytes32 indexed nonce);

    function setUp() public {
        ali = vm.addr(aliKey);
        token = new EIP3009Token(1_000_000 ether);
        token.transfer(ali, 1000 ether);
        vm.warp(START); // block.timestamp ko ek normal value pe le aao
    }

    // ------------------------------------------------------------
    // Helpers: off-chain wallet jo EIP-712 signature banata hai
    // ------------------------------------------------------------
    function _signTransfer(
        uint256 key,
        address from,
        address to,
        uint256 value,
        uint256 validAfter,
        uint256 validBefore,
        bytes32 nonce
    ) internal view returns (uint8 v, bytes32 r, bytes32 s) {
        bytes32 structHash = keccak256(
            abi.encode(token.TRANSFER_WITH_AUTHORIZATION_TYPEHASH(), from, to, value, validAfter, validBefore, nonce)
        );
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", token.DOMAIN_SEPARATOR(), structHash));
        (v, r, s) = vm.sign(key, digest);
    }

    function _signReceive(
        uint256 key,
        address from,
        address to,
        uint256 value,
        uint256 validAfter,
        uint256 validBefore,
        bytes32 nonce
    ) internal view returns (uint8 v, bytes32 r, bytes32 s) {
        bytes32 structHash = keccak256(
            abi.encode(token.RECEIVE_WITH_AUTHORIZATION_TYPEHASH(), from, to, value, validAfter, validBefore, nonce)
        );
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", token.DOMAIN_SEPARATOR(), structHash));
        (v, r, s) = vm.sign(key, digest);
    }

    function _signCancel(uint256 key, address authorizer, bytes32 nonce)
        internal
        view
        returns (uint8 v, bytes32 r, bytes32 s)
    {
        bytes32 structHash = keccak256(abi.encode(token.CANCEL_AUTHORIZATION_TYPEHASH(), authorizer, nonce));
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", token.DOMAIN_SEPARATOR(), structHash));
        (v, r, s) = vm.sign(key, digest);
    }

    // ------------------------------------------------------------
    // Basic
    // ------------------------------------------------------------
    function test_Metadata() public view {
        assertEq(token.name(), "Saylani USD");
        assertEq(token.symbol(), "SUSD");
        assertEq(token.balanceOf(ali), 1000 ether);
    }

    function test_TypehashesMatchStandard() public view {
        assertEq(
            token.TRANSFER_WITH_AUTHORIZATION_TYPEHASH(),
            0x7c7c6cdb67a18743f49ec6fa9b35f50d52ed05cbed4cc592e13b44501c1a2267
        );
        assertEq(
            token.RECEIVE_WITH_AUTHORIZATION_TYPEHASH(),
            0xd099cc98ef71107a616c4f0f941f04c322d8e254fe26b3c6668db87aae413de8
        );
        assertEq(
            token.CANCEL_AUTHORIZATION_TYPEHASH(), 0x158b0a9edf7a828aad02f63cd515c68ef2f50ba807396f6d12842833a1597429
        );
    }

    // ------------------------------------------------------------
    // transferWithAuthorization
    // ------------------------------------------------------------
    function test_RelayerSubmitsGaslessTransfer() public {
        (uint8 v, bytes32 r, bytes32 s) = _signTransfer(aliKey, ali, bilal, 100 ether, 0, START + 1 hours, NONCE);

        // Ali ke paas ETH zero hai, relayer gas bharta hai
        assertEq(ali.balance, 0);

        vm.expectEmit(true, true, false, false);
        emit AuthorizationUsed(ali, NONCE);

        vm.prank(relayer);
        token.transferWithAuthorization(ali, bilal, 100 ether, 0, START + 1 hours, NONCE, v, r, s);

        assertEq(token.balanceOf(ali), 900 ether);
        assertEq(token.balanceOf(bilal), 100 ether);
        assertEq(token.balanceOf(relayer), 0); // relayer ko token nahi mile
        assertTrue(token.authorizationState(ali, NONCE));
    }

    function test_RevertWhen_BeforeValidAfter() public {
        uint256 validAfter = START + 1 hours; // abhi valid nahi
        uint256 validBefore = START + 2 hours;
        (uint8 v, bytes32 r, bytes32 s) = _signTransfer(aliKey, ali, bilal, 1 ether, validAfter, validBefore, NONCE);

        vm.expectRevert(EIP3009Token.AuthorizationNotYetValid.selector);
        token.transferWithAuthorization(ali, bilal, 1 ether, validAfter, validBefore, NONCE, v, r, s);

        // waqt aage barhao, ab chal jana chahiye
        vm.warp(validAfter + 1);
        token.transferWithAuthorization(ali, bilal, 1 ether, validAfter, validBefore, NONCE, v, r, s);
        assertEq(token.balanceOf(bilal), 1 ether);
    }

    function test_RevertWhen_AfterValidBefore() public {
        uint256 validBefore = START + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) = _signTransfer(aliKey, ali, bilal, 1 ether, 0, validBefore, NONCE);

        vm.warp(validBefore); // expire ho gaya (now >= validBefore)
        vm.expectRevert(EIP3009Token.AuthorizationExpired.selector);
        token.transferWithAuthorization(ali, bilal, 1 ether, 0, validBefore, NONCE, v, r, s);
    }

    function test_RevertWhen_NonceReused() public {
        uint256 validBefore = START + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) = _signTransfer(aliKey, ali, bilal, 1 ether, 0, validBefore, NONCE);

        token.transferWithAuthorization(ali, bilal, 1 ether, 0, validBefore, NONCE, v, r, s);

        // wohi signature dobara (replay attack)
        vm.expectRevert(EIP3009Token.AuthorizationAlreadyUsed.selector);
        token.transferWithAuthorization(ali, bilal, 1 ether, 0, validBefore, NONCE, v, r, s);
    }

    function test_RevertWhen_WrongSigner() public {
        uint256 validBefore = START + 1 hours;
        // hacker apni key se Ali ke naam ka signature banata hai
        (uint8 v, bytes32 r, bytes32 s) = _signTransfer(hackerKey, ali, bilal, 1 ether, 0, validBefore, NONCE);

        vm.expectRevert(EIP3009Token.InvalidSignature.selector);
        token.transferWithAuthorization(ali, bilal, 1 ether, 0, validBefore, NONCE, v, r, s);
    }

    function test_RevertWhen_ValueTampered() public {
        uint256 validBefore = START + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) = _signTransfer(aliKey, ali, bilal, 1 ether, 0, validBefore, NONCE);

        // relayer value badal deta hai (1 -> 500), signature match nahi karega
        vm.expectRevert(EIP3009Token.InvalidSignature.selector);
        token.transferWithAuthorization(ali, bilal, 500 ether, 0, validBefore, NONCE, v, r, s);
    }

    function test_RevertWhen_InsufficientBalance() public {
        uint256 validBefore = START + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) = _signTransfer(aliKey, ali, bilal, 5000 ether, 0, validBefore, NONCE);

        vm.expectRevert(); // ERC20InsufficientBalance
        token.transferWithAuthorization(ali, bilal, 5000 ether, 0, validBefore, NONCE, v, r, s);
        // revert hua to nonce bhi used nahi hua
        assertFalse(token.authorizationState(ali, NONCE));
    }

    function test_RandomNoncesCanBeUsedInAnyOrder() public {
        uint256 validBefore = START + 1 hours;
        bytes32 nonceA = keccak256("A");
        bytes32 nonceB = keccak256("B");
        (uint8 vA, bytes32 rA, bytes32 sA) = _signTransfer(aliKey, ali, bilal, 1 ether, 0, validBefore, nonceA);
        (uint8 vB, bytes32 rB, bytes32 sB) = _signTransfer(aliKey, ali, bilal, 2 ether, 0, validBefore, nonceB);

        // B pehle, A baad mein: sequential nonce mein yeh mumkin nahi hota
        token.transferWithAuthorization(ali, bilal, 2 ether, 0, validBefore, nonceB, vB, rB, sB);
        token.transferWithAuthorization(ali, bilal, 1 ether, 0, validBefore, nonceA, vA, rA, sA);
        assertEq(token.balanceOf(bilal), 3 ether);
    }

    // ------------------------------------------------------------
    // cancelAuthorization
    // ------------------------------------------------------------
    function test_CancelAuthorization() public {
        (uint8 v, bytes32 r, bytes32 s) = _signCancel(aliKey, ali, NONCE);

        vm.expectEmit(true, true, false, false);
        emit AuthorizationCanceled(ali, NONCE);

        vm.prank(relayer); // cancel bhi relayer submit kar sakta hai
        token.cancelAuthorization(ali, NONCE, v, r, s);

        assertTrue(token.authorizationState(ali, NONCE));
    }

    function test_RevertWhen_UsingCanceledNonce() public {
        uint256 validBefore = START + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) = _signTransfer(aliKey, ali, bilal, 1 ether, 0, validBefore, NONCE);

        // Ali ne iraada badal liya, nonce cancel kar diya
        (uint8 cv, bytes32 cr, bytes32 cs) = _signCancel(aliKey, ali, NONCE);
        token.cancelAuthorization(ali, NONCE, cv, cr, cs);

        vm.expectRevert(EIP3009Token.AuthorizationAlreadyUsed.selector);
        token.transferWithAuthorization(ali, bilal, 1 ether, 0, validBefore, NONCE, v, r, s);
    }

    function test_RevertWhen_CancelWithWrongSigner() public {
        (uint8 v, bytes32 r, bytes32 s) = _signCancel(hackerKey, ali, NONCE);
        vm.expectRevert(EIP3009Token.InvalidSignature.selector);
        token.cancelAuthorization(ali, NONCE, v, r, s);
    }

    function test_RevertWhen_CancelAlreadyUsedNonce() public {
        (uint8 v, bytes32 r, bytes32 s) = _signCancel(aliKey, ali, NONCE);
        token.cancelAuthorization(ali, NONCE, v, r, s);

        vm.expectRevert(EIP3009Token.AuthorizationAlreadyUsed.selector);
        token.cancelAuthorization(ali, NONCE, v, r, s);
    }

    // ------------------------------------------------------------
    // receiveWithAuthorization
    // ------------------------------------------------------------
    function test_ReceiveWithAuthorization() public {
        uint256 validBefore = START + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) = _signReceive(aliKey, ali, bilal, 10 ether, 0, validBefore, NONCE);

        vm.prank(bilal); // khud receiver submit karta hai
        token.receiveWithAuthorization(ali, bilal, 10 ether, 0, validBefore, NONCE, v, r, s);

        assertEq(token.balanceOf(bilal), 10 ether);
        assertTrue(token.authorizationState(ali, NONCE));
    }

    function test_RevertWhen_ReceiveCalledByNonPayee() public {
        uint256 validBefore = START + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) = _signReceive(aliKey, ali, bilal, 10 ether, 0, validBefore, NONCE);

        // front-runner signature dekh kar khud submit karna chahta hai
        vm.prank(relayer);
        vm.expectRevert(EIP3009Token.CallerMustBePayee.selector);
        token.receiveWithAuthorization(ali, bilal, 10 ether, 0, validBefore, NONCE, v, r, s);
    }

    function test_RevertWhen_TransferSignatureUsedForReceive() public {
        uint256 validBefore = START + 1 hours;
        // transfer wala signature (alag TYPEHASH)
        (uint8 v, bytes32 r, bytes32 s) = _signTransfer(aliKey, ali, bilal, 10 ether, 0, validBefore, NONCE);

        vm.prank(bilal);
        vm.expectRevert(EIP3009Token.InvalidSignature.selector);
        token.receiveWithAuthorization(ali, bilal, 10 ether, 0, validBefore, NONCE, v, r, s);
    }

    // ------------------------------------------------------------
    // Fuzz: koi bhi amount (balance ke andar) aur koi bhi random nonce
    // ------------------------------------------------------------
    function testFuzz_TransferWithAuthorization(uint256 value, bytes32 nonce) public {
        value = bound(value, 0, 1000 ether);
        uint256 validBefore = START + 1 hours;
        (uint8 v, bytes32 r, bytes32 s) = _signTransfer(aliKey, ali, bilal, value, 0, validBefore, nonce);

        vm.prank(relayer);
        token.transferWithAuthorization(ali, bilal, value, 0, validBefore, nonce, v, r, s);

        assertEq(token.balanceOf(bilal), value);
        assertEq(token.balanceOf(ali), 1000 ether - value);
        assertTrue(token.authorizationState(ali, nonce));
    }

    // ------------------------------------------------------------
    // Deploy script test
    // ------------------------------------------------------------
    function test_DeployScript() public {
        DeployEIP3009Token deployer = new DeployEIP3009Token();
        EIP3009Token deployed = deployer.run();
        assertEq(deployed.totalSupply(), deployer.INITIAL_SUPPLY());
        assertEq(deployed.name(), "Saylani USD");
    }
}
