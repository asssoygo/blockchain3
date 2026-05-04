// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../src/GovernanceToken.sol";
import "../src/TokenVesting.sol";
import "../src/MyGovernor.sol";
import "../src/Box.sol";
import "../src/Treasury.sol";
import "@openzeppelin/contracts/governance/TimelockController.sol";

/**
 * @title GovernorTest
 * @notice 12 Governor tests + 2 EndToEnd Treasury tests
 * @dev Full governance lifecycle: propose -> vote -> queue -> execute
 */
contract GovernorTest is Test {
    GovernanceToken    public token;
    TokenVesting       public vesting;
    TimelockController public timelock;
    MyGovernor         public governor;
    Box                public box;
    Treasury           public treasury;

    address public proposer;
    address public treasuryAddr;
    address public airdropAddr;
    address public liquidityAddr;

    // Global proposal params used by _passProposal
    address[] internal _targets;
    uint256[] internal _values;
    bytes[]   internal _calldatas;
    bytes32   internal _descriptionHash;

    uint256 constant MIN_DELAY = 2 days;

    // ================================================================
    // SETUP
    // ================================================================
    function setUp() public {
        proposer      = makeAddr("proposer");
        treasuryAddr  = makeAddr("treasury");
        airdropAddr   = makeAddr("airdrop");
        liquidityAddr = makeAddr("liquidity");

        // 1. Token + Vesting
        token   = new GovernanceToken(treasuryAddr, airdropAddr, liquidityAddr);
        vesting = new TokenVesting(address(token), block.timestamp);
        token.setVestingContract(address(vesting));

        // 2. TimelockController: admin = this contract (revoked later)
        address[] memory emptyArr = new address[](0);
        timelock = new TimelockController(MIN_DELAY, emptyArr, emptyArr, address(this));

        // 3. Governor
        governor = new MyGovernor(IVotes(address(token)), timelock);

        // 4. Role setup:
        //    - PROPOSER_ROLE -> Governor
        //    - EXECUTOR_ROLE -> address(0) = anyone can execute
        //    - Revoke DEFAULT_ADMIN_ROLE from this contract
        bytes32 PROPOSER_ROLE = timelock.PROPOSER_ROLE();
        bytes32 EXECUTOR_ROLE = timelock.EXECUTOR_ROLE();
        bytes32 ADMIN_ROLE    = timelock.DEFAULT_ADMIN_ROLE();

        timelock.grantRole(PROPOSER_ROLE, address(governor));
        timelock.grantRole(EXECUTOR_ROLE, address(0));
        timelock.revokeRole(ADMIN_ROLE,   address(this));

        // 5. Box and Treasury owned by Timelock
        box      = new Box(address(timelock));
        treasury = new Treasury(address(timelock));

        // 6. Give proposer enough tokens:
        //    > proposalThreshold (10_000e18) AND > quorum (4% of 1M = 40_000e18)
        vm.prank(treasuryAddr);
        token.transfer(proposer, 50_000e18);

        // 7. Self-delegate to activate voting power
        vm.prank(proposer);
        token.delegate(proposer);

        // 8. Advance block so snapshots are accessible
        vm.roll(block.number + 1);
    }

    // ================================================================
    // HELPER: Run a proposal through the full governance lifecycle
    // Uses global _targets, _values, _calldatas, _descriptionHash
    // ================================================================
    function _passProposal(uint256 proposalId) internal {
        // Step 1: Skip voting delay
        vm.roll(block.number + governor.votingDelay() + 1);

        // Step 2: Proposer votes For (enough for quorum 4%)
        vm.prank(proposer);
        governor.castVote(proposalId, 1); // 1 = For

        // Step 3: Skip voting period
        vm.roll(block.number + governor.votingPeriod() + 1);

        // Step 4: Queue in TimelockController
        governor.queue(_targets, _values, _calldatas, _descriptionHash);

        // Step 5: Wait for Timelock delay
        vm.warp(block.timestamp + MIN_DELAY + 1);

        // Step 6: Execute
        governor.execute(_targets, _values, _calldatas, _descriptionHash);
    }

    // ================================================================
    // TEST 1: Proposal creation - state should be Pending
    // ================================================================
    function test_ProposalCreation() public {
        _targets   = new address[](1);
        _values    = new uint256[](1);
        _calldatas = new bytes[](1);
        string memory description = "Proposal 1: test creation";
        _descriptionHash = keccak256(bytes(description));
        _targets[0]   = address(box);
        _calldatas[0] = abi.encodeCall(Box.store, (99));

        vm.prank(proposer);
        uint256 proposalId = governor.propose(_targets, _values, _calldatas, description);

        // Immediately after creation: Pending (voting delay not yet passed)
        assertEq(
            uint256(governor.state(proposalId)),
            uint256(IGovernor.ProposalState.Pending),
            "new proposal: Pending"
        );
    }

    // ================================================================
    // TEST 2: Proposal threshold - insufficient tokens cannot propose
    // ================================================================
    function test_ProposalThreshold() public {
        address weakProposer = makeAddr("weakProposer");

        // Give less than threshold (10_000e18)
        vm.prank(treasuryAddr);
        token.transfer(weakProposer, 100e18);

        vm.prank(weakProposer);
        token.delegate(weakProposer);
        vm.roll(block.number + 1);

        address[] memory targets   = new address[](1);
        uint256[] memory values    = new uint256[](1);
        bytes[]   memory calldatas = new bytes[](1);
        targets[0]   = address(box);
        calldatas[0] = abi.encodeCall(Box.store, (1));

        // Attempt to propose should revert
        vm.prank(weakProposer);
        vm.expectRevert();
        governor.propose(targets, values, calldatas, "Spam proposal");
    }

    // ================================================================
    // TEST 3: Cannot vote before voting delay expires
    // ================================================================
    function test_VotingDelay() public {
        _targets   = new address[](1);
        _values    = new uint256[](1);
        _calldatas = new bytes[](1);
        _targets[0]   = address(box);
        _calldatas[0] = abi.encodeCall(Box.store, (1));
        string memory description = "Test voting delay";

        vm.prank(proposer);
        uint256 proposalId = governor.propose(_targets, _values, _calldatas, description);

        // Try to vote immediately - proposal in Pending state
        // Governor reverts with GovernorUnexpectedProposalState
        vm.prank(proposer);
        vm.expectRevert();
        governor.castVote(proposalId, 1);
    }

    // ================================================================
    // TEST 4: Cast For vote - hasVoted=true, forVotes increased
    // ================================================================
    function test_CastVoteFor() public {
        _targets   = new address[](1);
        _values    = new uint256[](1);
        _calldatas = new bytes[](1);
        _targets[0]   = address(box);
        _calldatas[0] = abi.encodeCall(Box.store, (1));
        string memory description = "Vote For test";

        vm.prank(proposer);
        uint256 proposalId = governor.propose(_targets, _values, _calldatas, description);

        // Wait for voting delay
        vm.roll(block.number + governor.votingDelay() + 1);

        // Cast For vote (support = 1)
        vm.prank(proposer);
        governor.castVote(proposalId, 1);

        assertTrue(governor.hasVoted(proposalId, proposer), "proposer: hasVoted = true");

        (, uint256 forVotes,) = governor.proposalVotes(proposalId);
        assertEq(forVotes, 50_000e18, "forVotes = proposer weight (50k)");
    }

    // ================================================================
    // TEST 5: Cast Against vote - againstVotes increased
    // ================================================================
    function test_CastVoteAgainst() public {
        _targets   = new address[](1);
        _values    = new uint256[](1);
        _calldatas = new bytes[](1);
        _targets[0]   = address(box);
        _calldatas[0] = abi.encodeCall(Box.store, (1));
        string memory description = "Vote Against test";

        vm.prank(proposer);
        uint256 proposalId = governor.propose(_targets, _values, _calldatas, description);

        vm.roll(block.number + governor.votingDelay() + 1);

        // Cast Against vote (support = 0)
        vm.prank(proposer);
        governor.castVote(proposalId, 0);

        (uint256 againstVotes,,) = governor.proposalVotes(proposalId);
        assertEq(againstVotes, 50_000e18, "againstVotes = proposer weight");
    }

    // ================================================================
    // TEST 6: Cast Abstain vote - abstainVotes increased
    // ================================================================
    function test_CastVoteAbstain() public {
        _targets   = new address[](1);
        _values    = new uint256[](1);
        _calldatas = new bytes[](1);
        _targets[0]   = address(box);
        _calldatas[0] = abi.encodeCall(Box.store, (1));
        string memory description = "Vote Abstain test";

        vm.prank(proposer);
        uint256 proposalId = governor.propose(_targets, _values, _calldatas, description);

        vm.roll(block.number + governor.votingDelay() + 1);

        // Cast Abstain vote (support = 2)
        vm.prank(proposer);
        governor.castVote(proposalId, 2);

        (,, uint256 abstainVotes) = governor.proposalVotes(proposalId);
        assertEq(abstainVotes, 50_000e18, "abstainVotes = proposer weight");
    }

    // ================================================================
    // TEST 7: Quorum not met -> Defeated
    // ================================================================
    function test_QuorumNotMet() public {
        // tinyVoter gets 100 tokens << quorum (40_000e18)
        address tinyVoter = makeAddr("tinyVoter");
        vm.prank(treasuryAddr);
        token.transfer(tinyVoter, 100e18);

        vm.prank(tinyVoter);
        token.delegate(tinyVoter);
        vm.roll(block.number + 1);

        _targets   = new address[](1);
        _values    = new uint256[](1);
        _calldatas = new bytes[](1);
        _targets[0]   = address(box);
        _calldatas[0] = abi.encodeCall(Box.store, (1));
        string memory description = "Low quorum proposal";
        _descriptionHash = keccak256(bytes(description));

        vm.prank(proposer);
        uint256 proposalId = governor.propose(_targets, _values, _calldatas, description);

        vm.roll(block.number + governor.votingDelay() + 1);

        // Only tinyVoter votes - 100e18 < quorum 40_000e18
        vm.prank(tinyVoter);
        governor.castVote(proposalId, 1);

        // Skip voting period
        vm.roll(block.number + governor.votingPeriod() + 1);

        // Quorum not reached -> Defeated
        assertEq(
            uint256(governor.state(proposalId)),
            uint256(IGovernor.ProposalState.Defeated),
            "quorum not met: Defeated"
        );
    }

    // ================================================================
    // TEST 8: More Against than For votes -> Defeated
    // ================================================================
    function test_ProposalDefeated() public {
        // againstVoter has 60k > proposer 50k
        address againstVoter = makeAddr("againstVoter");
        vm.prank(treasuryAddr);
        token.transfer(againstVoter, 60_000e18);

        vm.prank(againstVoter);
        token.delegate(againstVoter);
        vm.roll(block.number + 1);

        _targets   = new address[](1);
        _values    = new uint256[](1);
        _calldatas = new bytes[](1);
        _targets[0]   = address(box);
        _calldatas[0] = abi.encodeCall(Box.store, (1));
        string memory description = "Will be defeated";
        _descriptionHash = keccak256(bytes(description));

        vm.prank(proposer);
        uint256 proposalId = governor.propose(_targets, _values, _calldatas, description);

        vm.roll(block.number + governor.votingDelay() + 1);

        // proposer (50k) votes For - quorum met (50k >= 40k)
        vm.prank(proposer);
        governor.castVote(proposalId, 1);

        // againstVoter (60k) votes Against
        vm.prank(againstVoter);
        governor.castVote(proposalId, 0);

        vm.roll(block.number + governor.votingPeriod() + 1);

        // forVotes (50k) < againstVotes (60k) -> Defeated
        assertEq(
            uint256(governor.state(proposalId)),
            uint256(IGovernor.ProposalState.Defeated),
            "more Against votes: Defeated"
        );
    }

    // ================================================================
    // TEST 9: Successful vote -> Queue
    // ================================================================
    function test_QueueAfterSuccess() public {
        _targets   = new address[](1);
        _values    = new uint256[](1);
        _calldatas = new bytes[](1);
        _targets[0]   = address(box);
        _calldatas[0] = abi.encodeCall(Box.store, (42));
        string memory description = "Queue after success";
        _descriptionHash = keccak256(bytes(description));

        vm.prank(proposer);
        uint256 proposalId = governor.propose(_targets, _values, _calldatas, description);

        // Vote For and pass period
        vm.roll(block.number + governor.votingDelay() + 1);
        vm.prank(proposer);
        governor.castVote(proposalId, 1);
        vm.roll(block.number + governor.votingPeriod() + 1);

        // Check Succeeded before queuing
        assertEq(
            uint256(governor.state(proposalId)),
            uint256(IGovernor.ProposalState.Succeeded),
            "after successful vote: Succeeded"
        );

        // Queue in TimelockController
        governor.queue(_targets, _values, _calldatas, _descriptionHash);

        // Should now be Queued
        assertEq(
            uint256(governor.state(proposalId)),
            uint256(IGovernor.ProposalState.Queued),
            "after queue: Queued"
        );
    }

    // ================================================================
    // TEST 10: Execute after Timelock delay -> Executed
    // ================================================================
    function test_ExecuteAfterTimelock() public {
        _targets   = new address[](1);
        _values    = new uint256[](1);
        _calldatas = new bytes[](1);
        _targets[0]   = address(box);
        _calldatas[0] = abi.encodeCall(Box.store, (100));
        string memory description = "Execute after timelock";
        _descriptionHash = keccak256(bytes(description));

        vm.prank(proposer);
        uint256 proposalId = governor.propose(_targets, _values, _calldatas, description);

        _passProposal(proposalId);

        assertEq(
            uint256(governor.state(proposalId)),
            uint256(IGovernor.ProposalState.Executed),
            "after execute: Executed"
        );
    }

    // ================================================================
    // TEST 11: Vote delegation - delegatee votes on behalf of delegator
    // ================================================================
    function test_DelegateVoteOnBehalf() public {
        address delegator = makeAddr("delegator");
        address delegatee = makeAddr("delegatee");

        // Give delegator tokens
        vm.prank(treasuryAddr);
        token.transfer(delegator, 20_000e18);

        // delegator delegates to delegatee
        vm.prank(delegator);
        token.delegate(delegatee);
        vm.roll(block.number + 1);

        _targets   = new address[](1);
        _values    = new uint256[](1);
        _calldatas = new bytes[](1);
        _targets[0]   = address(box);
        _calldatas[0] = abi.encodeCall(Box.store, (10));
        string memory description = "Delegate vote on behalf";
        _descriptionHash = keccak256(bytes(description));

        vm.prank(proposer);
        uint256 proposalId = governor.propose(_targets, _values, _calldatas, description);

        vm.roll(block.number + governor.votingDelay() + 1);

        // delegatee votes using delegator's voting power
        vm.prank(delegatee);
        governor.castVote(proposalId, 1);

        // forVotes = delegator's weight (20k)
        (, uint256 forVotes,) = governor.proposalVotes(proposalId);
        assertEq(forVotes, 20_000e18, "forVotes = delegator weight passed to delegatee");
    }

    // ================================================================
    // TEST 12: Full lifecycle - Box.store(42) through governance
    // ================================================================
    function test_FullLifecycle() public {
        // Build proposal: store 42 in Box
        _targets   = new address[](1);
        _values    = new uint256[](1);
        _calldatas = new bytes[](1);
        _targets[0]   = address(box);
        _values[0]    = 0;
        _calldatas[0] = abi.encodeCall(Box.store, (42));
        string memory description = "Governance Proposal: store 42 in Box";
        _descriptionHash = keccak256(bytes(description));

        // PROPOSE
        vm.prank(proposer);
        uint256 proposalId = governor.propose(_targets, _values, _calldatas, description);
        assertEq(uint256(governor.state(proposalId)), uint256(IGovernor.ProposalState.Pending));

        // VOTE -> QUEUE -> EXECUTE
        _passProposal(proposalId);

        // VERIFY: Box must store 42 - proof of governance execution
        assertEq(box.retrieve(), 42, "Box.retrieve() must return 42");
        assertEq(
            uint256(governor.state(proposalId)),
            uint256(IGovernor.ProposalState.Executed),
            "final state: Executed"
        );
    }

    // ================================================================
    // TEST 13 (EndToEnd): Treasury accepts ETH
    // ================================================================
    function test_TreasuryETHDeposit() public {
        uint256 amount = 1 ether;

        vm.deal(address(this), amount);
        (bool ok,) = address(treasury).call{value: amount}("");
        assertTrue(ok, "ETH must be accepted by treasury");

        assertEq(address(treasury).balance, amount, "treasury balance = 1 ETH");
    }

    // ================================================================
    // TEST 14 (EndToEnd): Treasury ETH transfer through governance
    // ================================================================
    function test_TreasuryGovernanceTransfer() public {
        // Fund treasury with ETH
        uint256 depositAmount = 1 ether;
        vm.deal(address(this), depositAmount);
        (bool ok,) = address(treasury).call{value: depositAmount}("");
        assertTrue(ok, "deposit must succeed");

        address payable recipient = payable(makeAddr("ethRecipient"));
        uint256 transferAmount    = 0.5 ether;

        // Build proposal: transfer ETH from treasury to recipient
        _targets   = new address[](1);
        _values    = new uint256[](1);
        _calldatas = new bytes[](1);
        _targets[0]   = address(treasury);
        _values[0]    = 0;
        _calldatas[0] = abi.encodeCall(Treasury.transferETH, (recipient, transferAmount));
        string memory description = "Transfer 0.5 ETH from Treasury";
        _descriptionHash = keccak256(bytes(description));

        // Full governance lifecycle
        vm.prank(proposer);
        uint256 proposalId = governor.propose(_targets, _values, _calldatas, description);

        _passProposal(proposalId);

        // Verify outcome
        assertEq(recipient.balance,         transferAmount,                 "recipient received 0.5 ETH");
        assertEq(address(treasury).balance, depositAmount - transferAmount, "treasury: 0.5 ETH remaining");
        assertEq(
            uint256(governor.state(proposalId)),
            uint256(IGovernor.ProposalState.Executed)
        );
    }
}
