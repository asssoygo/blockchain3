# Security Audit Report — DAO Governance System

**Project:** University DAO Assignment  
**Date:** 2026-05-04  
**Auditor:** Internal Security Review  
**Scope Commit:** master  

---

## 1. Executive Summary

This report presents the results of a security audit of the DAO Governance System, a decentralized autonomous organization implementation built on Ethereum using OpenZeppelin Contracts v5. The system consists of six smart contracts implementing a full governance lifecycle: token distribution, vesting, proposal creation, voting, timelock queuing, and execution.

**Key findings:** Two HIGH severity issues related to economic attacks (flash loans and whale governance control), two MEDIUM severity issues related to centralization and parameter manipulation risks, one LOW severity issue regarding proposal cancellation, and one INFO finding about token recovery.

**Overall assessment:** The system is architecturally sound and follows established governance patterns. The use of ERC20Votes with snapshot-based voting provides solid protection against common attack vectors. The primary risks stem from the inherent challenges of token-weighted governance systems rather than implementation flaws.

---

## 2. Scope

| Contract | File Path | Lines |
|----------|-----------|-------|
| GovernanceToken | `src/GovernanceToken.sol` | ~160 |
| TokenVesting | `src/TokenVesting.sol` | ~145 |
| MyGovernor | `src/MyGovernor.sol` | ~200 |
| Box | `src/Box.sol` | ~55 |
| Treasury | `src/Treasury.sol` | ~95 |
| Deploy Script | `script/Deploy.s.sol` | ~120 |

**In scope:** All custom Solidity contracts listed above.  
**Out of scope:** OpenZeppelin library contracts (assumed audited), frontend JavaScript, deployment infrastructure.

---

## 3. Methodology

### 3.1 Static Analysis
- **Slither:** Automated static analysis to detect common vulnerability patterns (reentrancy, integer overflow, access control issues).
- **Forge:** Compilation checks and test suite execution.

### 3.2 Manual Code Review
- Line-by-line review of all in-scope contracts.
- Inheritance chain analysis and C3 linearization verification.
- Access control matrix review (who can call what under what conditions).
- Economic model analysis.

### 3.3 Attack Vector Analysis
- Flash loan governance attacks.
- Whale concentration attacks.
- Reentrancy analysis.
- Frontrunning analysis.
- Denial of service scenarios.

---

## 4. Findings Summary Table

| ID | Severity | Title | Status |
|----|----------|-------|--------|
| FIND-01 | HIGH | Flash Loan Governance Attack | Mitigated by Design |
| FIND-02 | HIGH | Whale Attack (>50% Token Holder) | Partially Mitigated |
| FIND-03 | MEDIUM | Centralization Risk — setVestingContract | Open |
| FIND-04 | MEDIUM | Governance Parameter Manipulation | Open |
| FIND-05 | LOW | Missing Proposal Cancellation by Proposer | Open |
| FIND-06 | INFO | No Token Recovery in Treasury | Open |

---

## 5. Detailed Findings

---

### FIND-01 [HIGH] Flash Loan Attack Prevention

**Location:** `src/GovernanceToken.sol`, `src/MyGovernor.sol`

**Description:**

A flash loan governance attack occurs when an attacker borrows a large amount of tokens within a single transaction, uses them to vote on a governance proposal in the same block, and repays the loan — all atomically. If voting power were measured at the current block, the attacker would have temporary super-majority control over governance.

**Why This System is Protected:**

The `ERC20Votes` contract uses a checkpoint-based snapshot mechanism. When `propose()` is called in `MyGovernor`, the proposal records the current block as the "snapshot" block:

```solidity
// In Governor.sol (OpenZeppelin):
// voteStart = clock() + votingDelay
// Snapshot is recorded at clock() when propose() is called
```

When votes are counted, `GovernorVotes._getVotes()` calls:

```solidity
function _getVotes(address account, uint256 timepoint, bytes memory) 
    internal view override returns (uint256) {
    return token().getPastVotes(account, timepoint); // reads PAST snapshot
}
```

`getPastVotes(account, snapshotBlock)` reads from the checkpoint history at the exact block when the proposal was created. Tokens acquired AFTER the snapshot block carry zero voting weight for that proposal.

**Attack Scenario (Blocked):**

```
Block N:   Proposal created. Snapshot = block N.
Block N+1..N+7200: Voting delay period (no voting yet).
Block N+7201: Voting begins. Attacker borrows 500k GT via flash loan.
             → getPastVotes(attacker, N) = 0 (attacker had 0 tokens at block N)
             → Flash loan provides ZERO voting power
             → Attack fails
Block N+7201: Flash loan repaid in same transaction.
```

**Recommendation:** The current implementation is correctly protected. No changes required. Document this security property clearly in developer documentation so future contributors do not inadvertently break it.

---

### FIND-02 [HIGH] Whale Attack (>50% Token Holder)

**Location:** `src/GovernanceToken.sol`, `src/MyGovernor.sol`

**Description:**

An entity holding more than 50% of the total token supply (or more specifically, more than 50% of delegated voting power) can pass any governance proposal unilaterally. With the current tokenomics:

- Team: 40% (in vesting, but can vote after delegation)
- Treasury: 30%
- Airdrop: 20%
- Liquidity: 10%

If the team delegates their 40% to a single address and that address also controls the treasury (30%), they would hold 70% of total voting power — sufficient to pass any proposal without opposition.

**Attack Scenario:**

```
1. Whale accumulates 51% of circulating GT tokens.
2. Whale self-delegates.
3. Creates malicious proposal (e.g., drain Treasury to self).
4. Votes For with 51% → quorum (4%) easily met.
5. Against votes: 49% maximum → For wins.
6. Queues in Timelock, waits 2 days.
7. Executes: malicious transfer completed.
```

**Partial Mitigations Already Present:**

- **Timelock Delay (2 days):** Gives the community 48 hours after a proposal is queued to observe and react. Users can: sell tokens (reducing whale's relative power), coordinate opposition, or accept the outcome.
- **Voting period (7 days):** Large window for opposition to organize.

**Recommended Additional Mitigations:**

1. **Guardian/Veto Role:** A trusted multisig (e.g., Gnosis Safe with 5-of-9 signers from community) that can cancel timelock operations before execution. This adds a safety valve against clear attacks.

2. **Quadratic Voting:** Replace linear token-weighted voting with quadratic voting (votes = sqrt(tokens)). A holder with 4x more tokens gets only 2x more votes. Significantly reduces plutocracy risk.

3. **Token Distribution Review:** Ensure no single entity controls more than 40% of supply at launch. Consider vesting cliff and linear release to prevent early team dump-and-attack.

4. **Proposal Timelock Guardian:** Add a role that can pause timelock execution but cannot propose or vote, purely for emergency response.

---

### FIND-03 [MEDIUM] Centralization Risk — setVestingContract

**Location:** `src/GovernanceToken.sol:setVestingContract()`

**Description:**

The deployer (EOA or multisig) temporarily holds 400,000 GT (40% of total supply) between contract deployment and the `setVestingContract()` call. During this window, the deployer can:

1. Self-delegate these tokens to gain 40% voting power.
2. Transfer tokens to any address.
3. Delay calling `setVestingContract()` indefinitely (though governance might intervene).

```solidity
function setVestingContract(address _vesting) external onlyOwner {
    // WINDOW OF RISK: Between deployment and this call,
    // owner holds 400k GT and can do anything with them
    require(!vestingInitialized, "already initialized");
    vestingContract = _vesting;
    vestingInitialized = true;
    _transfer(msg.sender, _vesting, teamAmount); // tokens finally locked
}
```

**Recommendation:**

1. **Use Multisig for Deployment:** Deploy from a Gnosis Safe multisig (e.g., 3-of-5 signers). This ensures no single person can exploit the deployment window.

2. **Atomic Deployment:** Combine token deployment and vesting setup into a single Deploy script that atomically calls `setVestingContract()` in the same transaction as the constructor — eliminating the window entirely.

3. **Reduce Window:** Call `setVestingContract()` in the same deployment script transaction, minimizing the risk period.

---

### FIND-04 [MEDIUM] Governance Parameter Changes via Governance

**Location:** `src/MyGovernor.sol`, `lib/openzeppelin-contracts/.../GovernorSettings.sol`

**Description:**

Governor parameters (`votingDelay`, `votingPeriod`, `proposalThreshold`) can be changed through a governance proposal itself, because `setVotingDelay()`, `setVotingPeriod()`, and `setProposalThreshold()` are protected by `onlyGovernance` modifier — meaning they CAN be called by a successful governance proposal.

**Attack Scenario:**

```
1. Attacker holds 51% voting power.
2. Creates proposal: setVotingDelay(0) and setVotingPeriod(1).
3. Passes proposal normally (takes 1 week + 2 days timelock).
4. After execution: new proposals have 0 blocks delay, 1 block period.
5. Attacker can now create and immediately pass proposals at near-zero cost.
6. Governance system is effectively compromised.
```

**Mitigation:**

1. **Minimum Parameter Bounds:** Override `setVotingDelay()` and `setVotingPeriod()` to enforce minimum values:
   ```solidity
   function setVotingDelay(uint48 newDelay) public override onlyGovernance {
       require(newDelay >= 1 days / 12, "delay too small"); // min 2 hours
       super.setVotingDelay(newDelay);
   }
   ```

2. **Immutable Core Parameters:** Make critical parameters immutable and remove setter functions.

3. **Emergency Guardian:** A guardian role that can cancel obviously malicious parameter-change proposals.

---

### FIND-05 [LOW] Missing Proposal Cancellation by Proposer

**Location:** `src/MyGovernor.sol`

**Description:**

The `MyGovernor` contract does not expose a public `cancel()` function that proposers can call to withdraw their own proposals. Once a proposal is created, it cannot be removed by the proposer if:
- The description contained an error.
- The proposer realized the proposal is harmful.
- Market conditions changed making execution undesirable.

The underlying `Governor._cancel()` is `internal` and only reachable through governance execution itself, creating a deadlock for stuck proposals.

**Impact:** Low — proposals automatically expire or are defeated. No funds are at risk. However, it creates operational friction and pollutes the proposal list.

**Recommendation:**

Add a `cancelProposal()` function that only the original proposer can call, while the proposal is still in `Pending` or `Active` state:

```solidity
function cancelProposal(
    address[] memory targets,
    uint256[] memory values, 
    bytes[] memory calldatas,
    bytes32 descriptionHash
) public returns (uint256) {
    uint256 proposalId = hashProposal(targets, values, calldatas, descriptionHash);
    require(msg.sender == proposalProposer(proposalId), "not proposer");
    return _cancel(targets, values, calldatas, descriptionHash);
}
```

---

### FIND-06 [INFO] No Token Recovery in Treasury

**Location:** `src/Treasury.sol`

**Description:**

The `Treasury` contract has no function to recover tokens sent to it by mistake (e.g., wrong token address, accidental transfer). Any ERC20 token sent to the treasury can only be recovered through a full governance proposal — which requires meeting quorum and waiting for timelock delay.

For small accidental transfers, the governance overhead may not be worth it. Additionally, if governance is broken, stuck tokens cannot be recovered.

**Recommendation:**

Consider adding a restricted emergency recovery function, callable only by timelock (governance), that can transfer any ERC20 token:

```solidity
function recoverERC20(address tokenAddress, uint256 amount) 
    external onlyOwner {
    IERC20(tokenAddress).safeTransfer(msg.sender, amount);
    emit ERC20Transferred(tokenAddress, msg.sender, amount);
}
```

Note: This is already covered by `transferERC20()`. The recommendation is more about documentation clarity.

---

## 6. Recommendations Summary

| Priority | Recommendation |
|----------|---------------|
| CRITICAL | Deploy from Gnosis Safe multisig; call setVestingContract() atomically |
| HIGH | Add guardian/veto role for timelock operations |
| HIGH | Document snapshot-based flash loan protection for developers |
| MEDIUM | Add minimum bounds for governance parameters (votingDelay, votingPeriod) |
| MEDIUM | Consider quadratic voting for future governance version |
| LOW | Add proposer-cancellation function for stuck proposals |
| INFO | Add explicit documentation for token recovery flow |

---

## 7. Conclusion

The DAO Governance System demonstrates a solid architecture following established best practices in on-chain governance. The correct use of `ERC20Votes` snapshot mechanism effectively prevents flash loan governance attacks — the most common attack vector against governance systems.

The primary risks are systemic to token-weighted governance in general: concentration of voting power and the ability to change governance rules through governance itself. These risks are partially mitigated by the 2-day timelock delay, which provides the community with a reaction window.

**Security Score: 7.5/10**

The implementation is suitable for educational and testnet use. For mainnet deployment with real value at stake, address the HIGH and MEDIUM findings, particularly deploying from a multisig and adding parameter bounds to governance settings.
