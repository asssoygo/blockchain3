# DAO Governance System

A complete on-chain DAO governance system built with Foundry and OpenZeppelin Contracts v5. Implements the full governance lifecycle: token distribution, vesting, proposal creation, voting, timelock queuing, and execution.

## Project Structure

```
blockchain3/
├── src/
│   ├── GovernanceToken.sol   # ERC20Votes governance token (1M GT)
│   ├── TokenVesting.sol      # Linear vesting for team tokens (365 days)
│   ├── MyGovernor.sol        # Governor with timelock integration
│   ├── Box.sol               # Demo contract controlled by governance
│   └── Treasury.sol          # DAO treasury (ETH + ERC20)
├── test/
│   ├── GovernanceToken.t.sol # 10 tests: token + vesting
│   └── Governor.t.sol        # 14 tests: governor + treasury E2E
├── script/
│   └── Deploy.s.sol          # Deployment script (ordered correctly)
├── frontend/
│   └── index.html            # Single-file DApp (ethers.js v6)
├── audit/
│   ├── report.md             # 3-page security audit report
│   └── checklist.md          # Post-deployment verification checklist
├── docs/
│   └── research.md           # 4-page DAO governance research (Russian)
├── lib/
│   ├── forge-std/            # Foundry standard library
│   └── openzeppelin-contracts/ # OpenZeppelin v5
├── foundry.toml
├── remappings.txt
└── .env.example
```

## Tokenomics

| Allocation | Percent | Amount |
|-----------|---------|--------|
| Team (vesting) | 40% | 400,000 GT |
| Treasury | 30% | 300,000 GT |
| Airdrop | 20% | 200,000 GT |
| Liquidity | 10% | 100,000 GT |
| **Total** | **100%** | **1,000,000 GT** |

## Governance Parameters

| Parameter | Value | Approx. Duration |
|-----------|-------|-----------------|
| Voting Delay | 7,200 blocks | ~1 day |
| Voting Period | 50,400 blocks | ~1 week |
| Proposal Threshold | 10,000 GT | — |
| Quorum | 4% of supply | 40,000 GT |
| Timelock Delay | 2 days | 172,800 seconds |

## Installation

```shell
# Clone the repository
git clone <repo-url>
cd blockchain3

# Install dependencies (forge-std and openzeppelin already in lib/)
forge install

# Copy env template
cp .env.example .env
# Fill in PRIVATE_KEY, SEPOLIA_RPC_URL, ETHERSCAN_API_KEY
```

## Build

```shell
forge build
```

## Test

```shell
# Run all tests
forge test

# Run with verbose output
forge test -vv

# Run specific test file
forge test --match-path test/GovernanceToken.t.sol -vv
forge test --match-path test/Governor.t.sol -vv

# Run specific test
forge test --match-test test_FullLifecycle -vvv
```

Expected output: **24 tests passed, 0 failed**

## Deploy

```shell
# Deploy to Sepolia testnet
forge script script/Deploy.s.sol \
  --rpc-url $SEPOLIA_RPC_URL \
  --private-key $PRIVATE_KEY \
  --broadcast \
  --verify

# Deploy to local Anvil node
anvil &
forge script script/Deploy.s.sol \
  --rpc-url http://localhost:8545 \
  --private-key 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80 \
  --broadcast
```

After deployment, update `frontend/index.html` with the deployed contract addresses in the `CONTRACT_ADDRESSES` object.

## Governance Lifecycle

```
1. PROPOSE   → governor.propose(targets, values, calldatas, description)
                (requires >= 10,000 GT delegated voting power)
2. PENDING   → Wait 7,200 blocks (~1 day) voting delay
3. ACTIVE    → governor.castVote(proposalId, support)
                (0=Against, 1=For, 2=Abstain)
4. VOTE      → Wait 50,400 blocks (~1 week) voting period
5. SUCCEEDED → quorum (4%) met AND forVotes > againstVotes
6. QUEUE     → governor.queue(targets, values, calldatas, descriptionHash)
                (schedules in TimelockController)
7. QUEUED    → Wait 2 days timelock delay
8. EXECUTE   → governor.execute(targets, values, calldatas, descriptionHash)
9. EXECUTED  → target contract function called successfully
```

## Frontend

Open `frontend/index.html` in a browser. The DApp supports:
- MetaMask wallet connection
- Viewing GT balance and voting power
- Delegating votes
- Viewing active proposals with vote counts
- Voting For / Against / Abstain on active proposals

## Security

See `audit/report.md` for the full security audit report covering:
- Flash loan protection via ERC20Votes snapshots
- Whale attack mitigations
- Centralization risks and recommendations
- Governance parameter manipulation risks
