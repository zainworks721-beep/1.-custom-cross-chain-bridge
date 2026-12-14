// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {BridgeToken} from "../src/BridgeToken.sol";
import {SourceBridge} from "../src/SourceBridge.sol";
import {DestinationBridge} from "../src/DestinationBridge.sol";
import {DeploySourceBridge} from "../script/DeploySourceBridge.s.sol";
import {DeployDestinationBridge} from "../script/DeployDestinationBridge.s.sol";

/// @notice Mock BridgeToken that can simulate a failing mint on the destination chain.
contract MockFailingBridgeToken is BridgeToken {
    bool public shouldFailMint;

    constructor(address initialOwner) BridgeToken("Failing Bridge Token", "FBRDG", initialOwner) {}

    function setShouldFailMint(bool fail_) external onlyOwner {
        shouldFailMint = fail_;
    }

    function mint(address to, uint256 amount) external override onlyMinter returns (bool) {
        if (shouldFailMint) {
            revert("Simulated mint failure");
        }
        _mint(to, amount);
        return true;
    }
}

contract CustomBridgeTest is Test {
    uint256 public constant SOURCE_CHAIN_ID = 11155111; // Sepolia
    uint256 public constant DEST_CHAIN_ID = 421614; // Arbitrum Sepolia

    BridgeToken public sourceToken;
    SourceBridge public sourceBridge;

    BridgeToken public destToken;
    DestinationBridge public destBridge;

    address public owner = makeAddr("owner");
    address public relayer = makeAddr("relayer");
    address public alice = makeAddr("alice");
    address public bob = makeAddr("bob");
    address public attacker = makeAddr("attacker");

    uint256 public constant INITIAL_BALANCE = 1000 ether;
    uint256 public constant TRANSFER_AMOUNT = 250 ether;

    function setUp() public {
        // 1. Simulate source-chain deployment
        vm.chainId(SOURCE_CHAIN_ID);
        vm.startPrank(owner);
        sourceToken = new BridgeToken("Bridge Token", "BRDG", owner);
        sourceBridge = new SourceBridge(address(sourceToken), owner);
        sourceToken.setMinter(owner, true);
        sourceToken.mint(alice, INITIAL_BALANCE);
        vm.stopPrank();

        // 2. Simulate destination-chain deployment independently
        vm.chainId(DEST_CHAIN_ID);
        vm.startPrank(owner);
        destToken = new BridgeToken("Bridge Token", "BRDG", owner);
        destBridge = new DestinationBridge(address(destToken), relayer, SOURCE_CHAIN_ID, address(sourceBridge), owner);
        destToken.setMinter(address(destBridge), true);
        vm.stopPrank();

        // Configure trusted destination bridge on source chain
        vm.chainId(SOURCE_CHAIN_ID);
        vm.prank(owner);
        sourceBridge.setTrustedDestinationBridge(DEST_CHAIN_ID, address(destBridge));
    }

    // --------------------------------------------------
    // HELPERS
    // --------------------------------------------------

    function _initiateSourceTransfer(address sender, address recipient, uint256 amount)
        internal
        returns (bytes32 transferId, uint256 nonce)
    {
        vm.chainId(SOURCE_CHAIN_ID);
        nonce = sourceBridge.s_nonce();

        vm.startPrank(sender);
        sourceToken.approve(address(sourceBridge), amount);
        transferId = sourceBridge.initiateTransfer(DEST_CHAIN_ID, address(destBridge), recipient, amount);
        vm.stopPrank();
    }

    // --------------------------------------------------
    // REQUIRED TESTS (1 - 13+)
    // --------------------------------------------------

    function testUserApprovesSourceBridge() public {
        vm.chainId(SOURCE_CHAIN_ID);
        vm.prank(alice);
        sourceToken.approve(address(sourceBridge), TRANSFER_AMOUNT);

        assertEq(sourceToken.allowance(alice, address(sourceBridge)), TRANSFER_AMOUNT);
    }

    function testUserInitiatesTransferBurnsTokensGeneratesIdAndEmitsEvent() public {
        vm.chainId(SOURCE_CHAIN_ID);
        uint256 expectedNonce = 0;
        bytes32 expectedTransferId = sourceBridge.computeTransferId(
            SOURCE_CHAIN_ID,
            address(sourceBridge),
            DEST_CHAIN_ID,
            address(destBridge),
            alice,
            bob,
            TRANSFER_AMOUNT,
            expectedNonce
        );

        uint256 totalSupplyBefore = sourceToken.totalSupply();

        vm.startPrank(alice);
        sourceToken.approve(address(sourceBridge), TRANSFER_AMOUNT);

        vm.expectEmit(true, true, true, true, address(sourceBridge));
        emit SourceBridge.TransferInitiated(
            expectedTransferId,
            SOURCE_CHAIN_ID,
            address(sourceBridge),
            DEST_CHAIN_ID,
            address(destBridge),
            alice,
            bob,
            TRANSFER_AMOUNT,
            expectedNonce
        );

        bytes32 actualTransferId =
            sourceBridge.initiateTransfer(DEST_CHAIN_ID, address(destBridge), bob, TRANSFER_AMOUNT);
        vm.stopPrank();

        // Check transfer ID, burned supply, user balance, and incremented nonce.
        assertEq(actualTransferId, expectedTransferId);
        assertEq(sourceToken.balanceOf(alice), INITIAL_BALANCE - TRANSFER_AMOUNT);
        assertEq(sourceToken.balanceOf(address(sourceBridge)), 0);
        assertEq(sourceToken.totalSupply(), totalSupplyBefore - TRANSFER_AMOUNT);
        assertEq(sourceBridge.s_nonce(), 1);
    }

    function testAuthorizedRelayerCompletesTransferAndMintsExactAmount() public {
        (bytes32 transferId, uint256 nonce) = _initiateSourceTransfer(alice, bob, TRANSFER_AMOUNT);

        vm.chainId(DEST_CHAIN_ID);
        vm.expectEmit(true, true, true, true, address(destBridge));
        emit DestinationBridge.TransferCompleted(
            transferId, SOURCE_CHAIN_ID, address(sourceBridge), alice, bob, TRANSFER_AMOUNT, nonce
        );

        vm.prank(relayer);
        destBridge.completeTransfer(
            transferId,
            SOURCE_CHAIN_ID,
            address(sourceBridge),
            DEST_CHAIN_ID,
            address(destBridge),
            alice,
            bob,
            TRANSFER_AMOUNT,
            nonce
        );

        assertEq(destToken.balanceOf(bob), TRANSFER_AMOUNT);
        assertTrue(destBridge.processedTransfers(transferId));
    }

    function testUnauthorizedRelayerRejected() public {
        (bytes32 transferId, uint256 nonce) = _initiateSourceTransfer(alice, bob, TRANSFER_AMOUNT);

        vm.chainId(DEST_CHAIN_ID);
        vm.prank(attacker);
        vm.expectRevert(DestinationBridge.DestinationBridge__NotAuthorizedRelayer.selector);
        destBridge.completeTransfer(
            transferId,
            SOURCE_CHAIN_ID,
            address(sourceBridge),
            DEST_CHAIN_ID,
            address(destBridge),
            alice,
            bob,
            TRANSFER_AMOUNT,
            nonce
        );

        assertEq(destToken.balanceOf(bob), 0);
        assertFalse(destBridge.processedTransfers(transferId));
    }

    function testWrongSourceChainRejected() public {
        (bytes32 transferId, uint256 nonce) = _initiateSourceTransfer(alice, bob, TRANSFER_AMOUNT);

        vm.chainId(DEST_CHAIN_ID);
        vm.prank(relayer);
        vm.expectRevert(DestinationBridge.DestinationBridge__UntrustedSourceChain.selector);
        destBridge.completeTransfer(
            transferId,
            999999,
            address(sourceBridge),
            DEST_CHAIN_ID,
            address(destBridge),
            alice,
            bob,
            TRANSFER_AMOUNT,
            nonce
        );
    }

    function testWrongSourceBridgeRejected() public {
        (bytes32 transferId, uint256 nonce) = _initiateSourceTransfer(alice, bob, TRANSFER_AMOUNT);

        vm.chainId(DEST_CHAIN_ID);
        vm.prank(relayer);
        vm.expectRevert(DestinationBridge.DestinationBridge__UntrustedSourceBridge.selector);
        destBridge.completeTransfer(
            transferId,
            SOURCE_CHAIN_ID,
            attacker,
            DEST_CHAIN_ID,
            address(destBridge),
            alice,
            bob,
            TRANSFER_AMOUNT,
            nonce
        );
    }

    function testWrongDestinationBridgeRejected() public {
        (bytes32 transferId, uint256 nonce) = _initiateSourceTransfer(alice, bob, TRANSFER_AMOUNT);

        vm.chainId(DEST_CHAIN_ID);
        vm.prank(relayer);
        vm.expectRevert(DestinationBridge.DestinationBridge__WrongDestinationBridge.selector);
        destBridge.completeTransfer(
            transferId,
            SOURCE_CHAIN_ID,
            address(sourceBridge),
            DEST_CHAIN_ID,
            attacker,
            alice,
            bob,
            TRANSFER_AMOUNT,
            nonce
        );
    }

    function testInvalidTransferIdRejected() public {
        (, uint256 nonce) = _initiateSourceTransfer(alice, bob, TRANSFER_AMOUNT);
        bytes32 fakeTransferId = keccak256("tampered-id");

        vm.chainId(DEST_CHAIN_ID);
        vm.prank(relayer);
        vm.expectRevert(DestinationBridge.DestinationBridge__InvalidTransferId.selector);
        destBridge.completeTransfer(
            fakeTransferId,
            SOURCE_CHAIN_ID,
            address(sourceBridge),
            DEST_CHAIN_ID,
            address(destBridge),
            alice,
            bob,
            TRANSFER_AMOUNT,
            nonce
        );
    }

    function testDuplicateTransferIdRejected() public {
        (bytes32 transferId, uint256 nonce) = _initiateSourceTransfer(alice, bob, TRANSFER_AMOUNT);

        vm.chainId(DEST_CHAIN_ID);
        vm.startPrank(relayer);
        destBridge.completeTransfer(
            transferId,
            SOURCE_CHAIN_ID,
            address(sourceBridge),
            DEST_CHAIN_ID,
            address(destBridge),
            alice,
            bob,
            TRANSFER_AMOUNT,
            nonce
        );

        // Replaying the exact same transfer must revert.
        vm.expectRevert(DestinationBridge.DestinationBridge__TransferAlreadyProcessed.selector);
        destBridge.completeTransfer(
            transferId,
            SOURCE_CHAIN_ID,
            address(sourceBridge),
            DEST_CHAIN_ID,
            address(destBridge),
            alice,
            bob,
            TRANSFER_AMOUNT,
            nonce
        );
        vm.stopPrank();

        assertEq(destToken.balanceOf(bob), TRANSFER_AMOUNT);
    }

    function testTwoDifferentTransferIdsBothProcessed() public {
        (bytes32 transferId1, uint256 nonce1) = _initiateSourceTransfer(alice, bob, 100 ether);
        (bytes32 transferId2, uint256 nonce2) = _initiateSourceTransfer(alice, bob, 150 ether);

        assertTrue(transferId1 != transferId2);

        vm.chainId(DEST_CHAIN_ID);
        vm.startPrank(relayer);
        destBridge.completeTransfer(
            transferId1,
            SOURCE_CHAIN_ID,
            address(sourceBridge),
            DEST_CHAIN_ID,
            address(destBridge),
            alice,
            bob,
            100 ether,
            nonce1
        );
        destBridge.completeTransfer(
            transferId2,
            SOURCE_CHAIN_ID,
            address(sourceBridge),
            DEST_CHAIN_ID,
            address(destBridge),
            alice,
            bob,
            150 ether,
            nonce2
        );
        vm.stopPrank();

        assertEq(destToken.balanceOf(bob), 250 ether);
        assertTrue(destBridge.processedTransfers(transferId1));
        assertTrue(destBridge.processedTransfers(transferId2));
    }

    function testMintFailureDoesNotPermanentlyMarkTransferAsCompleted() public {
        // Deploy destination bridge using MockFailingBridgeToken.
        vm.chainId(DEST_CHAIN_ID);
        vm.startPrank(owner);
        MockFailingBridgeToken failingToken = new MockFailingBridgeToken(owner);
        DestinationBridge failingDestBridge =
            new DestinationBridge(address(failingToken), relayer, SOURCE_CHAIN_ID, address(sourceBridge), owner);
        failingToken.setMinter(address(failingDestBridge), true);
        failingToken.setShouldFailMint(true);
        vm.stopPrank();

        vm.chainId(SOURCE_CHAIN_ID);
        vm.prank(owner);
        sourceBridge.setTrustedDestinationBridge(DEST_CHAIN_ID, address(failingDestBridge));

        vm.startPrank(alice);
        sourceToken.approve(address(sourceBridge), TRANSFER_AMOUNT);
        uint256 nonce = sourceBridge.s_nonce();
        bytes32 transferId =
            sourceBridge.initiateTransfer(DEST_CHAIN_ID, address(failingDestBridge), bob, TRANSFER_AMOUNT);
        vm.stopPrank();

        // First attempt reverts inside mint -> state must roll back completely.
        vm.chainId(DEST_CHAIN_ID);
        vm.prank(relayer);
        vm.expectRevert("Simulated mint failure");
        failingDestBridge.completeTransfer(
            transferId,
            SOURCE_CHAIN_ID,
            address(sourceBridge),
            DEST_CHAIN_ID,
            address(failingDestBridge),
            alice,
            bob,
            TRANSFER_AMOUNT,
            nonce
        );

        assertFalse(failingDestBridge.processedTransfers(transferId));
        assertEq(failingToken.balanceOf(bob), 0);

        // Once mint issue is resolved, the relayer can retry and succeed cleanly.
        vm.prank(owner);
        failingToken.setShouldFailMint(false);

        vm.prank(relayer);
        failingDestBridge.completeTransfer(
            transferId,
            SOURCE_CHAIN_ID,
            address(sourceBridge),
            DEST_CHAIN_ID,
            address(failingDestBridge),
            alice,
            bob,
            TRANSFER_AMOUNT,
            nonce
        );

        assertTrue(failingDestBridge.processedTransfers(transferId));
        assertEq(failingToken.balanceOf(bob), TRANSFER_AMOUNT);
    }

    function testDeployScriptsRunCleanly() public {
        vm.chainId(SOURCE_CHAIN_ID);
        DeploySourceBridge sourceDeployer = new DeploySourceBridge();
        (BridgeToken sToken, SourceBridge sBridge) = sourceDeployer.run();
        assertEq(address(sBridge.i_token()), address(sToken));

        vm.chainId(DEST_CHAIN_ID);
        DeployDestinationBridge destDeployer = new DeployDestinationBridge();
        (BridgeToken dToken, DestinationBridge dBridge) =
            destDeployer.deployWithConfig(relayer, SOURCE_CHAIN_ID, address(sBridge), destDeployer.DEFAULT_ANVIL_KEY());
        assertTrue(dToken.isMinter(address(dBridge)));
        assertEq(dBridge.s_relayer(), relayer);
    }
}
