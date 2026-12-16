// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";

/// @title EIP3009Token (Saylani USD)
/// @notice ERC-20 token jis mein EIP-3009 "Transfer With Authorization" hai.
/// Token ka malik (from) sirf ek message SIGN karta hai, aur koi bhi doosra
/// banda (relayer) woh signature contract ko bhej kar gas bhar deta hai.
/// Is tarah malik ko ETH (gas) ki zaroorat nahi parti = "gasless transfer".
contract EIP3009Token is ERC20, EIP712 {
    // ---------------------------------------------------------------
    // TYPEHASHES: EIP-712 struct ki "shape" ka hash.
    // Yeh strings bilkul standard ke mutabiq honi chahiye, warna wallet
    // aur contract alag alag hash banayenge aur signature fail hoga.
    // ---------------------------------------------------------------
    bytes32 public constant TRANSFER_WITH_AUTHORIZATION_TYPEHASH = keccak256(
        "TransferWithAuthorization(address from,address to,uint256 value,uint256 validAfter,uint256 validBefore,bytes32 nonce)"
    );

    bytes32 public constant RECEIVE_WITH_AUTHORIZATION_TYPEHASH = keccak256(
        "ReceiveWithAuthorization(address from,address to,uint256 value,uint256 validAfter,uint256 validBefore,bytes32 nonce)"
    );

    bytes32 public constant CANCEL_AUTHORIZATION_TYPEHASH =
        keccak256("CancelAuthorization(address authorizer,bytes32 nonce)");

    // ---------------------------------------------------------------
    // State: authorizer => nonce => use ho chuka / cancel ho chuka?
    // Nonce RANDOM bytes32 hai (1, 2, 3 wala sequence nahi).
    // ---------------------------------------------------------------
    mapping(address authorizer => mapping(bytes32 nonce => bool used)) private _authorizationStates;

    // Events (standard ke mutabiq)
    event AuthorizationUsed(address indexed authorizer, bytes32 indexed nonce);
    event AuthorizationCanceled(address indexed authorizer, bytes32 indexed nonce);

    // Custom errors
    error AuthorizationNotYetValid(); // abhi validAfter ka waqt nahi aaya
    error AuthorizationExpired(); // validBefore guzar gaya
    error AuthorizationAlreadyUsed(); // nonce pehle use / cancel ho chuka
    error InvalidSignature(); // signature "from" ka nahi hai
    error CallerMustBePayee(); // receiveWithAuthorization sirf "to" call kar sakta hai

    /// @dev Deploy karne wale ko saari initial supply mil jaati hai.
    /// EIP712("Saylani USD", "1") domain separator banata hai (name + version + chainId + contract address).
    constructor(uint256 initialSupply) ERC20("Saylani USD", "SUSD") EIP712("Saylani USD", "1") {
        _mint(msg.sender, initialSupply);
    }

    // ===============================================================
    // View helpers
    // ===============================================================

    /// @notice Kya is authorizer ka yeh nonce use (ya cancel) ho chuka hai?
    function authorizationState(address authorizer, bytes32 nonce) external view returns (bool) {
        return _authorizationStates[authorizer][nonce];
    }

    /// @notice Domain separator: signature sirf IS chain aur IS contract ke liye valid hai.
    function DOMAIN_SEPARATOR() external view returns (bytes32) {
        return _domainSeparatorV4();
    }

    // ===============================================================
    // 1) transferWithAuthorization: koi bhi (relayer) submit kar sakta hai
    // ===============================================================
    function transferWithAuthorization(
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
        // Step 1: waqt aur nonce check karo
        _requireValidAuthorization(from, nonce, validAfter, validBefore);

        // Step 2: struct hash banao (TYPEHASH + saari values)
        bytes32 structHash = keccak256(
            abi.encode(TRANSFER_WITH_AUTHORIZATION_TYPEHASH, from, to, value, validAfter, validBefore, nonce)
        );

        // Step 3: signature se signer nikalo, "from" hona chahiye
        _requireValidSignature(from, structHash, v, r, s);

        // Step 4: nonce ko "used" mark karo (transfer se PEHLE, replay se bachne ke liye)
        _markAuthorizationAsUsed(from, nonce);

        // Step 5: asal transfer
        _transfer(from, to, value);
    }

    // ===============================================================
    // 2) receiveWithAuthorization: SIRF "to" (payee) call kar sakta hai
    // Front-running se bachao: koi aur signature mempool se utha kar
    // pehle submit nahi kar sakta.
    // ===============================================================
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
        if (to != msg.sender) revert CallerMustBePayee();

        _requireValidAuthorization(from, nonce, validAfter, validBefore);

        // Note: TYPEHASH alag hai (ReceiveWithAuthorization), is liye transfer wala
        // signature yahan kaam nahi karega aur yahan wala wahan nahi.
        bytes32 structHash =
            keccak256(abi.encode(RECEIVE_WITH_AUTHORIZATION_TYPEHASH, from, to, value, validAfter, validBefore, nonce));
        _requireValidSignature(from, structHash, v, r, s);

        _markAuthorizationAsUsed(from, nonce);
        _transfer(from, to, value);
    }

    // ===============================================================
    // 3) cancelAuthorization: authorizer apna nonce pehle hi "jala" de
    // taake purana signature kabhi use na ho sake.
    // ===============================================================
    function cancelAuthorization(address authorizer, bytes32 nonce, uint8 v, bytes32 r, bytes32 s) external {
        if (_authorizationStates[authorizer][nonce]) revert AuthorizationAlreadyUsed();

        bytes32 structHash = keccak256(abi.encode(CANCEL_AUTHORIZATION_TYPEHASH, authorizer, nonce));
        _requireValidSignature(authorizer, structHash, v, r, s);

        _authorizationStates[authorizer][nonce] = true;
        emit AuthorizationCanceled(authorizer, nonce);
    }

    // ===============================================================
    // Internal helpers
    // ===============================================================

    /// @dev Waqt ki khirki (validAfter < now < validBefore) aur nonce check.
    function _requireValidAuthorization(address authorizer, bytes32 nonce, uint256 validAfter, uint256 validBefore)
        private
        view
    {
        // Note: validator timestamp ko thora sa (seconds) aage peeche kar sakta hai; ghanton wali window ke liye yeh theek hai.
        // forge-lint: disable-next-line(block-timestamp)
        if (block.timestamp <= validAfter) revert AuthorizationNotYetValid();
        // forge-lint: disable-next-line(block-timestamp)
        if (block.timestamp >= validBefore) revert AuthorizationExpired();
        if (_authorizationStates[authorizer][nonce]) revert AuthorizationAlreadyUsed();
    }

    /// @dev EIP-712 digest = keccak256("\x19\x01" ++ domainSeparator ++ structHash)
    /// phir ECDSA.recover se signer ka address nikalte hain.
    function _requireValidSignature(address signer, bytes32 structHash, uint8 v, bytes32 r, bytes32 s) private view {
        bytes32 digest = _hashTypedDataV4(structHash);
        // tryRecover ghalat signature pe revert nahi karta, address(0) deta hai
        (address recovered,,) = ECDSA.tryRecover(digest, v, r, s);
        if (recovered == address(0) || recovered != signer) revert InvalidSignature();
    }

    function _markAuthorizationAsUsed(address authorizer, bytes32 nonce) private {
        _authorizationStates[authorizer][nonce] = true;
        emit AuthorizationUsed(authorizer, nonce);
    }
}
