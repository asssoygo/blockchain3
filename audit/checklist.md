# Post-Deployment Security Checklist — DAO Governance System

Complete this checklist after every deployment (testnet or mainnet).  
Check each item manually using Etherscan, Foundry cast, or the scripts below.

---

## Token Distribution

- [ ] Verify token distribution balances match tokenomics
  - `cast call $TOKEN "balanceOf(address)(uint256)" $VESTING` → should be 400,000 × 10^18
  - `cast call $TOKEN "balanceOf(address)(uint256)" $TREASURY` → should be 300,000 × 10^18
  - `cast call $TOKEN "balanceOf(address)(uint256)" $AIRDROP` → should be 200,000 × 10^18
  - `cast call $TOKEN "balanceOf(address)(uint256)" $LIQUIDITY` → should be 100,000 × 10^18
  - `cast call $TOKEN "balanceOf(address)(uint256)" $DEPLOYER` → should be 0 after setVestingContract

- [ ] Verify vestingInitialized = true
  - `cast call $TOKEN "vestingInitialized()(bool)"` → true

- [ ] Verify vestingContract address is correct
  - `cast call $TOKEN "vestingContract()(address)"` → equals $VESTING

---

## TimelockController Roles

- [ ] Verify TimelockController: PROPOSER_ROLE = Governor address
  - `cast call $TIMELOCK "hasRole(bytes32,address)(bool)" $(cast keccak256 "PROPOSER_ROLE") $GOVERNOR` → true

- [ ] Verify TimelockController: EXECUTOR_ROLE = address(0) (open role = anyone can execute)
  - `cast call $TIMELOCK "hasRole(bytes32,address)(bool)" $(cast keccak256 "EXECUTOR_ROLE") 0x0000000000000000000000000000000000000000` → true

- [ ] Verify TimelockController: TIMELOCK_ADMIN_ROLE revoked from deployer
  - `cast call $TIMELOCK "hasRole(bytes32,address)(bool)" 0x0000000000000000000000000000000000000000000000000000000000000000 $DEPLOYER` → false
  - **CRITICAL:** If this is true, deployer can bypass governance!

- [ ] Verify TimelockController: TIMELOCK_ADMIN_ROLE retained by timelock itself (self-admin)
  - `cast call $TIMELOCK "hasRole(bytes32,address)(bool)" 0x0000000000000000000000000000000000000000000000000000000000000000 $TIMELOCK` → true

- [ ] Verify TimelockController minimum delay
  - `cast call $TIMELOCK "getMinDelay()(uint256)"` → 172800 (= 2 days in seconds)

---

## Governor Parameters

- [ ] Verify Governor.votingDelay() = 7200
  - `cast call $GOVERNOR "votingDelay()(uint256)"` → 7200

- [ ] Verify Governor.votingPeriod() = 50400
  - `cast call $GOVERNOR "votingPeriod()(uint256)"` → 50400

- [ ] Verify Governor.proposalThreshold() = 10_000e18
  - `cast call $GOVERNOR "proposalThreshold()(uint256)"` → 10000000000000000000000

- [ ] Verify Governor.quorumNumerator() = 4
  - `cast call $GOVERNOR "quorumNumerator()(uint256)"` → 4

- [ ] Verify Governor is linked to correct token
  - `cast call $GOVERNOR "token()(address)"` → equals $TOKEN

- [ ] Verify Governor is linked to correct timelock
  - `cast call $GOVERNOR "timelock()(address)"` → equals $TIMELOCK

---

## Box and Treasury Ownership

- [ ] Verify Box.owner() = timelock address
  - `cast call $BOX "owner()(address)"` → equals $TIMELOCK

- [ ] Verify Treasury.owner() = timelock address
  - `cast call $TREASURY "owner()(address)"` → equals $TIMELOCK

---

## Functional Tests on Testnet

- [ ] Create test proposal on testnet and run full lifecycle
  1. Create proposal using proposer with >10,000 GT delegated
  2. Wait votingDelay blocks (~1 day on testnet or skip with vm.roll in test)
  3. Vote For with enough tokens for quorum (>4% of 1M = 40,000 GT)
  4. Wait votingPeriod blocks
  5. Call queue() → verify state = Queued
  6. Wait 2 days (or use vm.warp in test)
  7. Call execute() → verify state = Executed
  8. Verify the target contract state changed as expected

- [ ] Test Treasury ETH deposit
  - Send 0.1 ETH to $TREASURY address
  - Verify: `cast balance $TREASURY` → 0.1 ETH

- [ ] Test Treasury governance transfer (full lifecycle)
  - Create proposal to call Treasury.transferETH(recipient, 0.05 ether)
  - Run full lifecycle
  - Verify recipient received 0.05 ETH

---

## Event Monitoring

Set up monitoring for these events on your indexer or block explorer:

- [ ] `GovernanceToken.TokensDistributed` — initial distribution verification
- [ ] `GovernanceToken.VestingContractSet` — vesting initialization
- [ ] `MyGovernor.ProposalCreated` — new governance proposals
- [ ] `MyGovernor.VoteCast` — individual votes
- [ ] `MyGovernor.ProposalQueued` — successful proposals entering timelock
- [ ] `MyGovernor.ProposalExecuted` — completed governance actions
- [ ] `TimelockController.CallScheduled` — timelock operation scheduled
- [ ] `TimelockController.CallExecuted` — timelock operation executed
- [ ] `Treasury.ETHReceived` — incoming ETH to treasury
- [ ] `Treasury.ETHTransferred` — outgoing ETH from treasury

---

## Environment Variables

Set these before running cast commands:

```bash
export TOKEN=<GovernanceToken address>
export VESTING=<TokenVesting address>
export TIMELOCK=<TimelockController address>
export GOVERNOR=<MyGovernor address>
export BOX=<Box address>
export TREASURY=<Treasury address>
export DEPLOYER=<deployer EOA address>
```
