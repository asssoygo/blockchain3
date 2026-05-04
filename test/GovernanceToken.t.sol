// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../src/GovernanceToken.sol";
import "../src/TokenVesting.sol";

/**
 * @title GovernanceTokenTest
 * @notice 10 testov dlya GovernanceToken i TokenVesting
 */
contract GovernanceTokenTest is Test {
    GovernanceToken public token;
    TokenVesting    public vesting;

    address public treasuryAddr;
    address public airdropAddr;
    address public liquidityAddr;

    // Ozhidaemye summy soglasno tokenomike
    uint256 constant TEAM_AMOUNT      = 400_000e18;
    uint256 constant TREASURY_AMOUNT  = 300_000e18;
    uint256 constant AIRDROP_AMOUNT   = 200_000e18;
    uint256 constant LIQUIDITY_AMOUNT = 100_000e18;

    function setUp() public {
        treasuryAddr  = makeAddr("treasury");
        airdropAddr   = makeAddr("airdrop");
        liquidityAddr = makeAddr("liquidity");

        // Deploim token — deployer poluchaet TEAM_AMOUNT
        token = new GovernanceToken(treasuryAddr, airdropAddr, liquidityAddr);

        // Deploim vesting — startTime = now
        vesting = new TokenVesting(address(token), block.timestamp);

        // Perevodim tokeny komandy v vesting-kontrakt
        token.setVestingContract(address(vesting));
    }

    // ============================================================
    // TEST 1: Initial distribution after setVestingContract
    // ============================================================
    function test_InitialDistribution() public view {
        assertEq(token.balanceOf(address(vesting)),  TEAM_AMOUNT,      "vesting: 400k");
        assertEq(token.balanceOf(treasuryAddr),      TREASURY_AMOUNT,  "treasury: 300k");
        assertEq(token.balanceOf(airdropAddr),       AIRDROP_AMOUNT,   "airdrop: 200k");
        assertEq(token.balanceOf(liquidityAddr),     LIQUIDITY_AMOUNT, "liquidity: 100k");
        assertEq(token.balanceOf(address(this)),     0,                "owner: 0 after vesting transfer");
    }

    // ============================================================
    // TEST 2: Delegating votes to another address
    // ============================================================
    function test_Delegation() public {
        address voter     = makeAddr("voter");
        address delegatee = makeAddr("delegatee");
        uint256 amount    = 1000e18;

        vm.prank(treasuryAddr);
        token.transfer(voter, amount);

        // voter delegiruet golosa delegatee
        vm.prank(voter);
        token.delegate(delegatee);

        assertEq(token.getVotes(delegatee), amount, "delegatee should have delegated votes");
        assertEq(token.getVotes(voter),     0,      "voter has no votes (delegated away)");
    }

    // ============================================================
    // TEST 3: Self-delegation activates voting power
    // ============================================================
    function test_SelfDelegation() public {
        address voter  = makeAddr("voter");
        uint256 amount = 5000e18;

        vm.prank(treasuryAddr);
        token.transfer(voter, amount);

        // Do delegirovaniya voting power = 0
        assertEq(token.getVotes(voter), 0, "before delegation: voting power = 0");

        // Samo-delegirovanie vklyuchaet checkpoints
        vm.prank(voter);
        token.delegate(voter);

        assertEq(token.getVotes(voter), amount, "after self-delegation: voting power = balance");
    }

    // ============================================================
    // TEST 4: Voting power snapshot (protection against flash loan)
    // ============================================================
    function test_VotingPowerSnapshot() public {
        address voter     = makeAddr("voter");
        address recipient = makeAddr("recipient");
        uint256 amount    = 2000e18;

        vm.prank(treasuryAddr);
        token.transfer(voter, amount);

        vm.prank(voter);
        token.delegate(voter);

        uint256 snapshotBlock = block.number;

        // Perehodim na sleduyuschiy blok — snapshot bloka snapshotBlock finalen
        vm.roll(block.number + 1);

        // Proveraem snapshot: voter imel amount golosov v snapshotBlock
        assertEq(
            token.getPastVotes(voter, snapshotBlock),
            amount,
            "snapshot should show original amount"
        );

        // Perevodim tokeny proch
        vm.prank(voter);
        token.transfer(recipient, amount);
        vm.roll(block.number + 1);

        // Snapshot ne dolzhen izmenit'sya — zashchita ot flash loan
        assertEq(
            token.getPastVotes(voter, snapshotBlock),
            amount,
            "snapshot must remain unchanged after transfer"
        );
    }

    // ============================================================
    // TEST 5: Delegation tracking when tokens are transferred
    // ============================================================
    function test_DelegationTransferTracking() public {
        address voter     = makeAddr("voter");
        address delegatee = makeAddr("delegatee");
        address other     = makeAddr("other");
        uint256 amount    = 4000e18;

        vm.prank(treasuryAddr);
        token.transfer(voter, amount);

        // voter delegiruet VSE golosa delegatee
        vm.prank(voter);
        token.delegate(delegatee);

        assertEq(token.getVotes(delegatee), amount, "delegatee: all voter votes");

        // Perevodim POLOVINU tokenov drugomu adresu
        vm.prank(voter);
        token.transfer(other, amount / 2);

        // Golosa delegatee dolzhny umen'shit'sya vdvoe
        assertEq(token.getVotes(delegatee), amount / 2, "delegatee votes halved after transfer");
    }

    // ============================================================
    // TEST 6: EIP-2612 Permit without on-chain transaction from owner
    // ============================================================
    function test_Permit() public {
        // Ispol'zuem determinirovannyy privatnyy klyuch dlya testa
        uint256 ownerKey  = 0x01;
        address ownerAddr = vm.addr(ownerKey);
        address spender   = makeAddr("spender");
        uint256 amount    = 500e18;

        vm.prank(treasuryAddr);
        token.transfer(ownerAddr, amount);

        uint256 deadline    = block.timestamp + 1 hours;
        uint256 nonceBefore = token.nonces(ownerAddr);

        // Stroim EIP-712 strukturirovannyy khesh
        bytes32 domainSep  = token.DOMAIN_SEPARATOR();
        bytes32 structHash = keccak256(abi.encode(
            keccak256("Permit(address owner,address spender,uint256 value,uint256 nonce,uint256 deadline)"),
            ownerAddr,
            spender,
            amount,
            nonceBefore,
            deadline
        ));
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", domainSep, structHash));

        // Podpisyvaem digest privatnym klyuchom
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(ownerKey, digest);

        // Vyzyvaem permit — tret'ya storona mozhet oplatit' gaz
        token.permit(ownerAddr, spender, amount, deadline, v, r, s);

        assertEq(token.allowance(ownerAddr, spender), amount,          "allowance set correctly");
        assertEq(token.nonces(ownerAddr),             nonceBefore + 1, "nonce incremented");
    }

    // ============================================================
    // TEST 7: Linear vesting — ~50% after half the duration
    // ============================================================
    function test_VestingLinearRelease() public {
        address beneficiary = makeAddr("beneficiary");
        uint256 allocation  = 100_000e18;

        // Dobavlyaem beneficiariya (test contract = owner of vesting)
        vesting.addBeneficiary(beneficiary, allocation);

        // Perekhod na polovinu sroka (182 dnya 12 chasov = 50% ot 365 dney)
        uint256 halfDuration = 182 days + 12 hours;
        vm.warp(block.timestamp + halfDuration);

        // Vychislyaem ozhidaemuyu summu
        uint256 expectedVested = allocation * halfDuration / vesting.DURATION();
        assertEq(vesting.vestedAmount(beneficiary), expectedVested, "~50% should be vested");

        // Pervyy release — poluchaem polovinu
        vm.prank(beneficiary);
        vesting.release();
        assertEq(token.balanceOf(beneficiary), expectedVested, "balance after 1st release");

        // Perekhod eshche na polovinu sroka
        vm.warp(block.timestamp + halfDuration);

        // Ostavshiesya tokeny dolzhny byt' dostupny
        uint256 remaining = vesting.releasable(beneficiary);
        assertTrue(remaining > 0, "remaining tokens should be available");

        vm.prank(beneficiary);
        vesting.release();

        // Posle dvukh release: polnoe allocation
        assertEq(token.balanceOf(beneficiary), allocation, "full allocation received after 2 releases");
    }

    // ============================================================
    // TEST 8: Full release after the vesting duration ends
    // ============================================================
    function test_VestingFullReleaseAfterDuration() public {
        address beneficiary = makeAddr("beneficiary2");
        uint256 allocation  = 50_000e18;

        vesting.addBeneficiary(beneficiary, allocation);

        // Peremotivaem BOL'SHE polnogo sroka
        vm.warp(block.timestamp + 366 days);

        // vestedAmount dolzhen vernut' polnoe allocation (ne bol'she)
        assertEq(vesting.vestedAmount(beneficiary), allocation, "vested = allocation after > DURATION");

        vm.prank(beneficiary);
        vesting.release();

        assertEq(token.balanceOf(beneficiary), allocation, "full allocation received");
        assertEq(vesting.releasable(beneficiary), 0,        "nothing left to release");
    }

    // ============================================================
    // TEST 9: Cannot claim tokens twice (CEI pattern protection)
    // ============================================================
    function test_VestingNoDoubleClaim() public {
        address beneficiary = makeAddr("beneficiary3");
        uint256 allocation  = 30_000e18;

        vesting.addBeneficiary(beneficiary, allocation);

        // Proshed polnyy srok
        vm.warp(block.timestamp + 400 days);

        // Pervyy release uspeshen
        vm.prank(beneficiary);
        vesting.release();

        // Vtoroy release dolzhen revertnut' — nechego poluchat'
        vm.prank(beneficiary);
        vm.expectRevert("TokenVesting: nothing to release");
        vesting.release();
    }

    // ============================================================
    // TEST 10: setVestingContract can only be called once
    // ============================================================
    function test_SetVestingContractOnlyOnce() public {
        // setUp uzhe vyzval setVestingContract — povtornyy vyzov dolzhen revertnut'
        address newFakeVesting = makeAddr("newFakeVesting");

        vm.expectRevert("GovernanceToken: vesting already initialized");
        token.setVestingContract(newFakeVesting);
    }
}
