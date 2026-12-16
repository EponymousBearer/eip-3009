# Notes 13: EIP-3009 (Transfer With Authorization)

> Practical project: `13-eip-3009/src/EIP3009Token.sol` ("Saylani USD", SUSD token)
> Tests: `forge test` (19 tests). Code walkthrough isi file ke aakhir mein hai.

**EIP-3009** ek standard hai jis mein token ka malik **transaction nahi bhejta**, sirf ek **message sign** karta hai: "Meri taraf se 100 token Bilal ko de do, yeh is waqt se is waqt tak valid hai, aur is ka nonce yeh hai." Phir **koi bhi doosra banda (relayer)** yeh signature contract ko bhej deta hai aur **gas khud bharta hai**. Contract signature check karta hai aur token move kar deta hai.

Is ko **gasless transfer** kehte hain, kyunke token ke malik ko ETH (gas) ki zaroorat hi nahi parti. **USDC** isi standard ko use karta hai.

---

## 1. Masla kya tha?

Normal ERC-20 mein token bhejne ke liye `transfer()` ki **transaction** bhejni parti hai, aur transaction ke liye **ETH (gas)** chahiye.

- Ali ke paas 1000 USDC hain magar **0 ETH**. Woh apne USDC kahin bhej hi nahi sakti! ❌
- Naye user ko pehle ETH khareedna parta hai, sirf gas ke liye. Bura experience.

**Hal (EIP-3009):** Ali sirf **sign** kare (signature banana free hai, off-chain hota hai). Gas koi aur (app / relayer) de de.

---

## 2. Misaal (analogy) ⭐

**Cheque book wali misaal:**
- Ali ek **cheque** likhti hai: "Bilal ko 100 rupay do", us pe **signature** karti hai, **tareekh** likhti hai (kab se kab tak valid), aur cheque ka ek **unique number** hai.
- Ali khud bank nahi jaati. **Koi bhi** (Bilal, ya ek courier = relayer) cheque bank le ja sakta hai. Courier ka kiraya (gas) courier deta hai.
- Bank (contract) check karta hai:
  1. Signature asli hai? (ECDSA recover)
  2. Tareekh sahi hai? (validAfter / validBefore)
  3. Yeh cheque number pehle cash to nahi hua? (nonce)
- Ek dafa cash ho gaya to wohi cheque **dobara** cash nahi ho sakta (replay protection).
- Ali chahe to cheque cash hone se **pehle cancel** kara sakti hai (`cancelAuthorization`).

---

## 3. Kirdaar (roles)

| Kirdaar | Kaun | Kya karta hai |
|---|---|---|
| **Authorizer / from** | Ali (token ka malik) | Off-chain EIP-712 message **sign** karti hai. Gas nahi deti |
| **Payee / to** | Bilal | Token receive karta hai |
| **Relayer** | Koi bhi (app ka server, Bilal, koi aur) | Signature contract ko bhejta hai aur **gas bharta hai** |
| **Contract** | `EIP3009Token` | Signature, waqt aur nonce check kar ke token move karta hai |

---

## 4. EIP-712 (typed data signing) mukhtasar ⭐

EIP-3009 andar se **EIP-712** use karta hai. EIP-712 ka matlab: wallet (MetaMask) user ko **saaf, parhne layak** data dikhaye (from, to, value...) na ke ek ajeeb hex string.

Signature banne ke 3 qadam:

| Qadam | Formula | Matlab |
|---|---|---|
| 1. **Domain separator** | `keccak256(EIP712Domain(name, version, chainId, verifyingContract))` | Signature sirf **is chain** aur **is contract** ke liye valid. Doosre contract / chain pe replay nahi |
| 2. **Struct hash** | `keccak256(abi.encode(TYPEHASH, from, to, value, validAfter, validBefore, nonce))` | Asal message ka hash |
| 3. **Digest** | `keccak256("\x19\x01" ++ domainSeparator ++ structHash)` | Isi pe sign hota hai (`vm.sign` / wallet) |

Contract mein OpenZeppelin ka `_hashTypedDataV4(structHash)` qadam 3 khud kar deta hai.

**TYPEHASH** = struct ki "shape" ka hash:
```
keccak256("TransferWithAuthorization(address from,address to,uint256 value,uint256 validAfter,uint256 validBefore,bytes32 nonce)")
```
⚠️ Is string mein ek space ya comma bhi ghalat hua to hash badal jayega aur **har signature fail** hoga. Test `test_TypehashesMatchStandard` yahi check karta hai ke hamare hashes USDC wale standard values se match karein.

---

## 5. Teen functions

| Function | Kaun call kar sakta hai | Kis kaam ka |
|---|---|---|
| `transferWithAuthorization` | **Koi bhi** (relayer) | Gasless transfer |
| `receiveWithAuthorization` | **Sirf `to` (payee)** | Front-running se bachao |
| `cancelAuthorization` | Koi bhi (magar authorizer ka signature chahiye) | Na use hua nonce pehle hi "jala" do |
| `authorizationState(authorizer, nonce)` | view | Nonce use / cancel ho chuka? |

Events: `AuthorizationUsed(authorizer, nonce)` aur `AuthorizationCanceled(authorizer, nonce)`.

---

## 6. Random nonce kyun, sequential kyun nahi? ⭐⭐

| | Sequential nonce (EIP-2612 permit) | Random bytes32 nonce (EIP-3009) |
|---|---|---|
| Kaisa hota hai | 0, 1, 2, 3 ... | `keccak256("kuch bhi random")` |
| Storage | `mapping(address => uint256) nonces` | `mapping(address => mapping(bytes32 => bool))` |
| Order | **Lazmi** order mein use hon. Nonce 1 se pehle 2 nahi chal sakta | **Kisi bhi order** mein use ho sakte hain |
| Ek saath kai signatures | Mushkil. Ek atak gaya to baaqi sab atak gaye | Asaan. Har ek alag, independent |

**Misaal:** Ali ne ek saath 3 alag dukaanon ko 3 payments sign kiye. Sequential nonce mein agar pehli payment atak gayi to baaqi do bhi nahi chal saktin. Random nonce mein teeno apni marzi se, kisi bhi order mein chal jaati hain. Test: `test_RandomNoncesCanBeUsedInAnyOrder`.

Nonce kaise banta hai? Off-chain random 32 bytes, jaise `ethers.hexlify(ethers.randomBytes(32))`. 2²⁵⁶ possibilities hain, is liye do dafa same nonce aana practically namumkin hai.

---

## 7. validAfter aur validBefore (waqt ki khirki)

```
validAfter  <  block.timestamp  <  validBefore
```
- `block.timestamp <= validAfter` → `AuthorizationNotYetValid` (abhi waqt nahi aaya)
- `block.timestamp >= validBefore` → `AuthorizationExpired` (waqt guzar gaya)
- Fayda: purana signature hamesha ke liye "zinda" nahi rehta. Expiry ke baad bekaar.
- `validAfter = 0` ka matlab "abhi se valid".

---

## 8. receiveWithAuthorization: front-running kya hai? ⭐

**Front-running:** mempool mein pending transactions sab ko nazar aati hain. Koi bot aap ki transaction dekh kar, ziada gas de kar, **aap se pehle** apni transaction chala deta hai.

Masla: Maan lo ek **contract** (jaise koi dukaan / DEX) Ali ka signature le kar `transferWithAuthorization` call karta hai aur **saath mein** kuch aur kaam bhi karta hai (order record karna). Ek bot mempool se signature utha kar **seedha** `transferWithAuthorization` pehle chala de:
- Token to Bilal (dukaan) ke paas chale gaye,
- Magar dukaan ki asal transaction ab fail ho jaayegi (nonce used), aur order record hi nahi hua. ❌

**Hal:** `receiveWithAuthorization` mein shart hai `msg.sender == to`. Sirf payee khud hi isay chala sakta hai. Bot ke paas signature ho bhi to woh call nahi kar sakta. Test: `test_RevertWhen_ReceiveCalledByNonPayee`.

Note: receive ka **TYPEHASH alag** hai (`ReceiveWithAuthorization(...)`), is liye transfer wala signature receive mein aur receive wala transfer mein kaam nahi karta. Test: `test_RevertWhen_TransferSignatureUsedForReceive`.

---

## 9. EIP-3009 vs EIP-2612 (permit) ⭐⭐

| | EIP-2612 `permit` | EIP-3009 `transferWithAuthorization` |
|---|---|---|
| Signature kya karta hai | **Approve** karta hai (allowance deta hai) | Seedha **transfer** karta hai |
| Kitne qadam | 2: `permit()` phir `transferFrom()` | 1: ek hi call mein transfer |
| Nonce | **Sequential** (0, 1, 2...) | **Random** bytes32 |
| Expiry | Sirf `deadline` | `validAfter` + `validBefore` (shuru aur khatam dono) |
| Front-running bachao | Nahi | `receiveWithAuthorization` |
| Cancel | Nahi (naya permit de kar overwrite) | `cancelAuthorization` |
| Kaun use karta hai | DAI, UNI, bohat se tokens | **USDC**, EURC |
| Kab behtar | Jab DeFi contract ko allowance chahiye | Seedhi payment (P2P, checkout) |

Dono **gasless** hain aur dono **EIP-712** signatures use karte hain.

---

## 10. Security checks (kya kya rokta hai)

| Attack | Kaise ruka | Test |
|---|---|---|
| Wohi signature dobara (replay) | Nonce `used = true` | `test_RevertWhen_NonceReused` |
| Hacker apni key se Ali ke naam ka signature | `recovered != from` → `InvalidSignature` | `test_RevertWhen_WrongSigner` |
| Relayer amount badal de (1 → 500) | Struct hash badal jata hai, signer match nahi hota | `test_RevertWhen_ValueTampered` |
| Doosre contract / chain pe replay | Domain separator mein `chainId` + contract address | (EIP-712 design) |
| Purana signature baad mein use | `validBefore` expiry | `test_RevertWhen_AfterValidBefore` |
| Front-running | `receiveWithAuthorization` | `test_RevertWhen_ReceiveCalledByNonPayee` |
| Ali ne iraada badal liya | `cancelAuthorization` | `test_RevertWhen_UsingCanceledNonce` |

---

## 11. Code walkthrough: EIP3009Token.sol

### Part 1: Imports aur contract
```solidity
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";

contract EIP3009Token is ERC20, EIP712 {
```
- `ERC20`: balance, transfer, approve sab OpenZeppelin se mil gaya.
- `EIP712`: domain separator aur `_hashTypedDataV4` deta hai.
- `ECDSA`: signature (v, r, s) se signer ka address nikalta hai.

### Part 2: TYPEHASHES
```solidity
bytes32 public constant TRANSFER_WITH_AUTHORIZATION_TYPEHASH = keccak256(
    "TransferWithAuthorization(address from,address to,uint256 value,uint256 validAfter,uint256 validBefore,bytes32 nonce)"
);
bytes32 public constant RECEIVE_WITH_AUTHORIZATION_TYPEHASH = keccak256("ReceiveWithAuthorization(...)");
bytes32 public constant CANCEL_AUTHORIZATION_TYPEHASH = keccak256("CancelAuthorization(address authorizer,bytes32 nonce)");
```
- Teeno `constant` hain, is liye compile time pe hash ban jata hai, gas sasti.
- Har action ka alag typehash, taake ek kaam ka signature doosre kaam mein use na ho.

### Part 3: State, events, errors
```solidity
mapping(address authorizer => mapping(bytes32 nonce => bool used)) private _authorizationStates;
event AuthorizationUsed(address indexed authorizer, bytes32 indexed nonce);
event AuthorizationCanceled(address indexed authorizer, bytes32 indexed nonce);
```
- **Nested mapping**: har user ke har nonce ka alag "used / not used" flag.
- Mapping mein named keys (`authorizer =>`) sirf parhne mein asaani ke liye hain (0.8.18+).

### Part 4: Constructor
```solidity
constructor(uint256 initialSupply) ERC20("Saylani USD", "SUSD") EIP712("Saylani USD", "1") {
    _mint(msg.sender, initialSupply);
}
```
- Parent constructors ko values di: token ka naam/symbol, aur EIP-712 domain ka naam/version.
- Deploy karne wale ko saari supply mil gayi.

### Part 5: transferWithAuthorization ⭐ (sab se important)
```solidity
function transferWithAuthorization(address from, address to, uint256 value,
    uint256 validAfter, uint256 validBefore, bytes32 nonce, uint8 v, bytes32 r, bytes32 s) external {
    _requireValidAuthorization(from, nonce, validAfter, validBefore);          // 1. waqt + nonce
    bytes32 structHash = keccak256(
        abi.encode(TRANSFER_WITH_AUTHORIZATION_TYPEHASH, from, to, value, validAfter, validBefore, nonce)
    );                                                                          // 2. message ka hash
    _requireValidSignature(from, structHash, v, r, s);                          // 3. signer == from?
    _markAuthorizationAsUsed(from, nonce);                                      // 4. nonce jala do
    _transfer(from, to, value);                                                 // 5. token bhejo
}
```
- Line 1: waqt ki khirki aur "nonce pehle use to nahi hua" check.
- Line 2: **wohi** values hash ki jo Ali ne sign ki thin. Ek value bhi badli to hash badal jayega.
- Line 3: signature se address nikalo. `from` nahi nikla to revert.
- Line 4: transfer se **pehle** nonce used mark kiya (pehle state update, phir kaam). Agar transfer revert hua to yeh bhi undo ho jayega (`test_RevertWhen_InsufficientBalance`).
- Line 5: `_transfer` internal ERC-20 function hai, allowance ki zaroorat nahi kyunke signature hi ijazat hai.
- ⚠️ Koi `msg.sender` check nahi: **koi bhi** relayer bhej sakta hai. Yahi gasless ka raaz hai.

### Part 6: receiveWithAuthorization
```solidity
if (to != msg.sender) revert CallerMustBePayee();
...
bytes32 structHash = keccak256(abi.encode(RECEIVE_WITH_AUTHORIZATION_TYPEHASH, from, to, value, ...));
```
- Bilkul transfer jaisa, sirf do farq: (1) `msg.sender` payee hona chahiye, (2) typehash alag.

### Part 7: cancelAuthorization
```solidity
function cancelAuthorization(address authorizer, bytes32 nonce, uint8 v, bytes32 r, bytes32 s) external {
    if (_authorizationStates[authorizer][nonce]) revert AuthorizationAlreadyUsed();
    bytes32 structHash = keccak256(abi.encode(CANCEL_AUTHORIZATION_TYPEHASH, authorizer, nonce));
    _requireValidSignature(authorizer, structHash, v, r, s);
    _authorizationStates[authorizer][nonce] = true;
    emit AuthorizationCanceled(authorizer, nonce);
}
```
- Cancel bhi **signature** se hota hai, is liye relayer submit kar sakta hai (Ali ko yahan bhi gas nahi chahiye).
- Nonce `true` ho gaya, ab is nonce wala transfer signature hamesha ke liye bekaar.

### Part 8: Helpers
```solidity
function _requireValidAuthorization(...) private view {
    if (block.timestamp <= validAfter) revert AuthorizationNotYetValid();
    if (block.timestamp >= validBefore) revert AuthorizationExpired();
    if (_authorizationStates[authorizer][nonce]) revert AuthorizationAlreadyUsed();
}
function _requireValidSignature(address signer, bytes32 structHash, uint8 v, bytes32 r, bytes32 s) private view {
    bytes32 digest = _hashTypedDataV4(structHash);                 // "\x19\x01" + domain + structHash
    (address recovered,,) = ECDSA.tryRecover(digest, v, r, s);
    if (recovered == address(0) || recovered != signer) revert InvalidSignature();
}
```
- `tryRecover` ghalat signature pe revert nahi karta, `address(0)` deta hai, phir hum apna saaf error dete hain.
- `address(0)` check zaroori hai: warna koi `from = address(0)` de kar kachra signature bhej sakta tha.
- Linter `block.timestamp` pe warning deta hai (validator thora sa waqt aage peeche kar sakta hai). Ghanton wali window ke liye yeh koi masla nahi, is liye `forge-lint: disable-next-line` lagaya.

---

## 12. Tests (Foundry cheatcodes)

| Cheatcode | Kaam |
|---|---|
| `vm.addr(privateKey)` | Private key se address banao (Ali) |
| `vm.sign(privateKey, digest)` | Wallet ki tarah sign karo → `(v, r, s)` milte hain ⭐ |
| `vm.prank(relayer)` | Agli call relayer ki taraf se |
| `vm.warp(time)` | `block.timestamp` badlo (validAfter / validBefore test karne ke liye) |
| `vm.expectRevert(Error.selector)` | Agli call is error ke saath fail ho |
| `vm.expectEmit` | Event check |
| `testFuzz_...(uint256 value, bytes32 nonce)` | Random amounts aur random nonces se 256 dafa test |

Test ke andar helper `_signTransfer` wohi kaam karta hai jo MetaMask karta: struct hash → digest → sign.

---

## 13. Aam ghaltiyan ⚠️

1. **TYPEHASH string mein typo** (space, `uint` vs `uint256`). Hash badal jata hai, har signature `InvalidSignature`.
2. **Nonce used mark karna bhool jana** → wohi signature baar baar chalega (replay attack, Ali ka sara balance khatam).
3. **Domain mein chainId na rakhna** → testnet ka signature mainnet pe chal jayega.
4. Socha ke "relayer token chura sakta hai". Nahi! Relayer sirf wohi kar sakta hai jo signature mein likha hai (`to` aur `value` fix hain).
5. `transferWithAuthorization` ko contract ke andar use karna aur front-running bhool jana. Contracts ke liye `receiveWithAuthorization` use karo.
6. `ecrecover` ka `address(0)` return check na karna.
7. EIP-3009 aur permit ko ek samajhna: permit sirf **approve** karta hai, EIP-3009 seedha **transfer**.

---

## 14. Ek line mein yaad karo
- **EIP-3009** = sign karo, koi aur gas de, token transfer ho jaye (**gasless**)
- **Relayer** = woh jo signature submit kar ke gas bharta hai
- **EIP-712** = typed, parhne layak signature; **domain separator** = chain + contract se bandha hua
- **Digest** = `keccak256("\x19\x01" ++ domainSeparator ++ structHash)`
- **Random bytes32 nonce** = kisi bhi order mein, ek saath kai authorizations
- **validAfter < now < validBefore** = waqt ki khirki
- **receiveWithAuthorization** = sirf `to` call kare → front-running se bachao
- **cancelAuthorization** = nonce pehle hi jala do
- **permit (2612)** = approve, sequential nonce. **3009** = direct transfer, random nonce
- **USDC** EIP-3009 use karta hai
