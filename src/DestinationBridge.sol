// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {BridgeToken} from "./BridgeToken.sol";

/// @title DestinationBridge
/// @notice Destination-chain bridge contract controlled by an authorized backend relayer.
/// @dev Enforces trusted source chain, trusted source bridge, deterministic transfer ID verification,
///      and replay protection via `processedTransfers`.
contract DestinationBridge is Ownable, ReentrancyGuard {
    BridgeToken public immutable i_token;

    address public s_relayer;
    uint256 public s_trustedSourceChainId;
    address public s_trustedSourceBridge;

    mapping(bytes32 transferId => bool processed) public processedTransfers;

    error DestinationBridge__NotAuthorizedRelayer();
    error DestinationBridge__ZeroAddress();
    error DestinationBridge__ZeroAmount();
    error DestinationBridge__UntrustedSourceChain();
    error DestinationBridge__UntrustedSourceBridge();
    error DestinationBridge__WrongDestinationChain();
    error DestinationBridge__WrongDestinationBridge();
    error DestinationBridge__InvalidTransferId();
    error DestinationBridge__TransferAlreadyProcessed();
    error DestinationBridge__MintFailed();

    event RelayerUpdated(address indexed oldRelayer, address indexed newRelayer);
    event TrustedSourceUpdated(uint256 indexed sourceChainId, address indexed sourceBridge);

    event TransferCompleted(
        bytes32 indexed transferId,
        uint256 sourceChainId,
        address sourceBridge,
        address indexed sender,
        address indexed recipient,
        uint256 amount,
        uint256 nonce
    );

    modifier onlyRelayer() {
        if (msg.sender != s_relayer) {
            revert DestinationBridge__NotAuthorizedRelayer();
        }
        _;
    }

    constructor(
        address tokenAddress,
        address relayerAddress,
        uint256 trustedSourceChainId,
        address trustedSourceBridge,
        address initialOwner
    ) Ownable(initialOwner) {
        if (tokenAddress == address(0) || relayerAddress == address(0) || trustedSourceBridge == address(0)) {
            revert DestinationBridge__ZeroAddress();
        }
        if (trustedSourceChainId == 0) {
            revert DestinationBridge__UntrustedSourceChain();
        }

        i_token = BridgeToken(tokenAddress);
        s_relayer = relayerAddress;
        s_trustedSourceChainId = trustedSourceChainId;
        s_trustedSourceBridge = trustedSourceBridge;
    }

    function setRelayer(address newRelayer) external onlyOwner {
        if (newRelayer == address(0)) {
            revert DestinationBridge__ZeroAddress();
        }
        address oldRelayer = s_relayer;
        s_relayer = newRelayer;
        emit RelayerUpdated(oldRelayer, newRelayer);
    }

    function setTrustedSource(uint256 sourceChainId, address sourceBridge) external onlyOwner {
        if (sourceChainId == 0) {
            revert DestinationBridge__UntrustedSourceChain();
        }
        if (sourceBridge == address(0)) {
            revert DestinationBridge__ZeroAddress();
        }
        s_trustedSourceChainId = sourceChainId;
        s_trustedSourceBridge = sourceBridge;
        emit TrustedSourceUpdated(sourceChainId, sourceBridge);
    }

    /// @notice Completes a bridged transfer on the destination chain by minting `amount` to `recipient`.
    /// @dev Marks `processedTransfers[transferId] = true` before the external mint call.
    ///      If `mint` reverts, EVM rolls back `processedTransfers[transferId]` automatically.
    function completeTransfer(
        bytes32 transferId,
        uint256 sourceChainId,
        address sourceBridge,
        uint256 destinationChainId,
        address destinationBridge,
        address sender,
        address recipient,
        uint256 amount,
        uint256 nonce
    ) external nonReentrant onlyRelayer {
        if (sourceChainId != s_trustedSourceChainId) {
            revert DestinationBridge__UntrustedSourceChain();
        }
        if (sourceBridge != s_trustedSourceBridge) {
            revert DestinationBridge__UntrustedSourceBridge();
        }
        if (destinationChainId != block.chainid) {
            revert DestinationBridge__WrongDestinationChain();
        }
        if (destinationBridge != address(this)) {
            revert DestinationBridge__WrongDestinationBridge();
        }
        if (sender == address(0) || recipient == address(0)) {
            revert DestinationBridge__ZeroAddress();
        }
        if (amount == 0) {
            revert DestinationBridge__ZeroAmount();
        }

        // Recompute transfer ID on-chain so a tampered or mismatched ID cannot be accepted.
        bytes32 expectedTransferId = keccak256(
            abi.encode(
                sourceChainId, sourceBridge, destinationChainId, destinationBridge, sender, recipient, amount, nonce
            )
        );
        if (transferId != expectedTransferId) {
            revert DestinationBridge__InvalidTransferId();
        }

        if (processedTransfers[transferId]) {
            revert DestinationBridge__TransferAlreadyProcessed();
        }

        // Effects before interactions: replay state is written before calling token.mint.
        // Any revert inside mint rolls back this state change atomically.
        processedTransfers[transferId] = true;

        bool minted = i_token.mint(recipient, amount);
        if (!minted) {
            revert DestinationBridge__MintFailed();
        }

        emit TransferCompleted(transferId, sourceChainId, sourceBridge, sender, recipient, amount, nonce);
    }
}
