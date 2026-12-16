# Assignment 13: EIP-3009 Transfer With Authorization

**Course:** Saylani Mass IT Training. Blockchain & Smart Contract Development
**Topic:** EIP-3009 (gasless token transfers with signed authorizations)
**Tooling:** Solidity 0.8.24 · Foundry · OpenZeppelin Contracts v5 (ERC20, EIP712, ECDSA)

`EIP3009Token` ("Saylani USD", `SUSD`) is an ERC-20 token that implements **EIP-3009**.
The token holder never sends a transaction herself. She signs an **EIP-712 typed message**
off-chain ("I allow 100 SUSD to go from me to Bilal, valid between time X and Y, nonce N"),
and **anyone** (a relayer) can submit that signature to the contract and pay the gas.
The contract checks the time window, the nonce and the signature, then moves the tokens.
This is the mechanism USDC uses for gasless payments.

Key design points:

- **Random `bytes32` nonces** (not a sequential counter), so many authorizations can be
  created at the same time and used in any order.
- **`receiveWithAuthorization`** can only be called by the payee (`msg.sender == to`), which
  prevents front-running when the payment is part of a bigger contract interaction.
- **`cancelAuthorization`** lets the holder burn a nonce before it is used.

- 📘 Full theory notes and a line-by-line code walkthrough (Roman Urdu): [NOTES.md](NOTES.md)


<!-- sepolia-deployment:start -->

## Sepolia Testnet Deployment (verified on Etherscan)

Deployed with Foundry (`forge script ... --broadcast --verify`) by `0xE4A1B4F4b145eaaE81AAf90211e35A60c1A1d7D4`. Chain ID 11155111.

| Script | Contract | Address (verified source) | Tx |
|---|---|---|---|
| `DeployEIP3009Token.s.sol` | EIP3009Token | [`0x4e7c1813b1371bf5c4005a029182dec5d96b7cd4`](https://sepolia.etherscan.io/address/0x4e7c1813b1371bf5c4005a029182dec5d96b7cd4#code) | [`0x2b6103e3…`](https://sepolia.etherscan.io/tx/0x2b6103e3dfc1402b3f43f2fcd2f26fc3c43b832c21ba33138b44ab7f3ce1d707) |

<!-- sepolia-deployment:end -->

---

## 1. Project structure

```
13-eip-3009/
├── src/EIP3009Token.sol               ERC20 + EIP712 token with EIP-3009 functions
├── test/EIP3009Token.t.sol            19 tests (vm.sign signatures, revert paths, fuzz, script)
├── script/DeployEIP3009Token.s.sol    Deployment script (1,000,000 SUSD to the deployer)
├── lib/                               forge-std, openzeppelin-contracts (git submodules)
└── NOTES.md                           Theory and walkthrough
```

## 2. How to run

```bash
git clone --recursive <this-repo>
cd 13-eip-3009
forge build
forge test -vv

# deployment (any RPC)
forge script script/DeployEIP3009Token.s.sol --rpc-url <rpc-url> --broadcast --private-key <private-key>
```

## 3. Contract functions

| Function | Who calls it | Description |
|---|---|---|
| `transferWithAuthorization(from, to, value, validAfter, validBefore, nonce, v, r, s)` | anyone (relayer) | Moves `value` from `from` to `to` using `from`'s EIP-712 signature |
| `receiveWithAuthorization(...)` (same params) | only `to` | Same as above, but `msg.sender` must be the payee (anti front-running). Uses a different typehash |
| `cancelAuthorization(authorizer, nonce, v, r, s)` | anyone (with authorizer's signature) | Marks an unused nonce as used so the matching authorization can never run |
| `authorizationState(authorizer, nonce)` | view | `true` if the nonce was used or canceled |
| `DOMAIN_SEPARATOR()` | view | EIP-712 domain (name "Saylani USD", version "1", chainId, contract address) |
| `TRANSFER_WITH_AUTHORIZATION_TYPEHASH`, `RECEIVE_WITH_AUTHORIZATION_TYPEHASH`, `CANCEL_AUTHORIZATION_TYPEHASH` | constants | Standard EIP-3009 typehashes |
| ERC-20 functions | anyone | `transfer`, `approve`, `transferFrom`, `balanceOf`, ... (OpenZeppelin) |

Events: `AuthorizationUsed(authorizer, nonce)`, `AuthorizationCanceled(authorizer, nonce)`.
Errors: `AuthorizationNotYetValid`, `AuthorizationExpired`, `AuthorizationAlreadyUsed`, `InvalidSignature`, `CallerMustBePayee`.

## 4. Concepts → where in code

| Concept | Where in the code |
|---|---|
| ERC-20 token | `contract EIP3009Token is ERC20, EIP712`, `_mint` in the constructor |
| EIP-712 domain separator | `EIP712("Saylani USD", "1")`, `DOMAIN_SEPARATOR()` |
| Typehash (struct "shape") | `TRANSFER_WITH_AUTHORIZATION_TYPEHASH` etc. (checked against the standard values in `test_TypehashesMatchStandard`) |
| Struct hash + digest | `keccak256(abi.encode(TYPEHASH, ...))` → `_hashTypedDataV4(structHash)` |
| Signature recovery | `_requireValidSignature` → `ECDSA.tryRecover(digest, v, r, s)` |
| Time window | `_requireValidAuthorization`: `validAfter < block.timestamp < validBefore` |
| Replay protection (random nonce) | `_authorizationStates[authorizer][nonce]`, `_markAuthorizationAsUsed` |
| Gasless transfer via relayer | `test_RelayerSubmitsGaslessTransfer` (holder has 0 ETH) |
| Front-running protection | `receiveWithAuthorization`: `if (to != msg.sender) revert CallerMustBePayee()` |
| Cancel | `cancelAuthorization` + `CANCEL_AUTHORIZATION_TYPEHASH` |
| Signing in tests | `vm.sign(privateKey, digest)` in the `_signTransfer / _signReceive / _signCancel` helpers |
| Time travel in tests | `vm.warp` |

## 5. Test results

```
$ forge test
Ran 19 tests for test/EIP3009Token.t.sol:EIP3009TokenTest
[PASS] testFuzz_TransferWithAuthorization(uint256,bytes32) (runs: 256, μ: 147962, ~: 147809)
[PASS] test_CancelAuthorization() (gas: 91137)
[PASS] test_DeployScript() (gas: 4590500)
[PASS] test_Metadata() (gas: 36951)
[PASS] test_RandomNoncesCanBeUsedInAnyOrder() (gas: 216189)
[PASS] test_ReceiveWithAuthorization() (gas: 134727)
[PASS] test_RelayerSubmitsGaslessTransfer() (gas: 163019)
[PASS] test_RevertWhen_AfterValidBefore() (gas: 63394)
[PASS] test_RevertWhen_BeforeValidAfter() (gas: 154835)
[PASS] test_RevertWhen_CancelAlreadyUsedNonce() (gas: 109994)
[PASS] test_RevertWhen_CancelWithWrongSigner() (gas: 60236)
[PASS] test_RevertWhen_InsufficientBalance() (gas: 97044)
[PASS] test_RevertWhen_NonceReused() (gas: 150159)
[PASS] test_RevertWhen_ReceiveCalledByNonPayee() (gas: 65577)
[PASS] test_RevertWhen_TransferSignatureUsedForReceive() (gas: 68818)
[PASS] test_RevertWhen_UsingCanceledNonce() (gas: 137760)
[PASS] test_RevertWhen_ValueTampered() (gas: 68134)
[PASS] test_RevertWhen_WrongSigner() (gas: 68123)
[PASS] test_TypehashesMatchStandard() (gas: 17146)
Suite result: ok. 19 passed; 0 failed; 0 skipped; finished in 23.53ms (32.82ms CPU time)

Ran 1 test suite in 24.92ms (23.53ms CPU time): 19 tests passed, 0 failed, 0 skipped (19 total tests)
```
