// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {BridgeToken} from "./BridgeToken.sol";

/// @title SourceBridge
/// @notice Source-chain bridge contract that locks & burns BridgeTokens and emits TransferInitiated.
contract SourceBridge is Ownable, ReentrancyGuard {
    using SafeERC20 for IERC20;

    BridgeToken public immutable i_token;
    uint256 public s_nonce;

    // Optional mapping of trusted destination bridge per destination chain ID.
    mapping(uint256 destinationChainId => address destinationBridge) public s_trustedDestinationBridges;

    error SourceBridge__ZeroAddress();
    error SourceBridge__ZeroAmount();
    error SourceBridge__InvalidDestinationChain();
    error SourceBridge__UntrustedDestinationBridge();

    event TrustedDestinationBridgeUpdated(uint256 indexed destinationChainId, address indexed destinationBridge);

    event TransferInitiated(
        bytes32 indexed transferId,
        uint256 sourceChainId,
        address sourceBridge,
        uint256 indexed destinationChainId,
        address destinationBridge,
        address indexed sender,
        address recipient,
        uint256 amount,
        uint256 nonce
    );

    constructor(address tokenAddress, address initialOwner) Ownable(initialOwner) {
        if (tokenAddress == address(0)) {
            revert SourceBridge__ZeroAddress();
        }
        i_token = BridgeToken(tokenAddress);
    }

    /// @notice Configures the expected DestinationBridge contract on a destination chain.
    function setTrustedDestinationBridge(uint256 destinationChainId, address destinationBridge) external onlyOwner {
        if (destinationChainId == 0 || destinationChainId == block.chainid) {
            revert SourceBridge__InvalidDestinationChain();
        }
        if (destinationBridge == address(0)) {
            revert SourceBridge__ZeroAddress();
        }
        s_trustedDestinationBridges[destinationChainId] = destinationBridge;
        emit TrustedDestinationBridgeUpdated(destinationChainId, destinationBridge);
    }

    /// @notice Pulls tokens from `msg.sender`, burns them, and emits a unique TransferInitiated event.
    function initiateTransfer(uint256 destinationChainId, address destinationBridge, address recipient, uint256 amount)
        external
        nonReentrant
        returns (bytes32 transferId)
    {
        if (destinationChainId == 0 || destinationChainId == block.chainid) {
            revert SourceBridge__InvalidDestinationChain();
        }
        if (destinationBridge == address(0) || recipient == address(0)) {
            revert SourceBridge__ZeroAddress();
        }
        if (amount == 0) {
            revert SourceBridge__ZeroAmount();
        }

        // If a trusted destination bridge was configured for this chain, enforce it.
        address trusted = s_trustedDestinationBridges[destinationChainId];
        if (trusted != address(0) && trusted != destinationBridge) {
            revert SourceBridge__UntrustedDestinationBridge();
        }

        uint256 currentNonce = s_nonce;
        s_nonce = currentNonce + 1;

        // Deterministic unique ID binding source, destination, parties, amount, and nonce.
        transferId = computeTransferId(
            block.chainid,
            address(this),
            destinationChainId,
            destinationBridge,
            msg.sender,
            recipient,
            amount,
            currentNonce
        );

        // Pull tokens from user and permanently burn them on the source chain.
        IERC20(address(i_token)).safeTransferFrom(msg.sender, address(this), amount);
        i_token.burn(amount);

        emit TransferInitiated(
            transferId,
            block.chainid,
            address(this),
            destinationChainId,
            destinationBridge,
            msg.sender,
            recipient,
            amount,
            currentNonce
        );
    }

    /// @notice Helper to compute the deterministic transfer ID for a cross-chain transfer.
    function computeTransferId(
        uint256 sourceChainId,
        address sourceBridge,
        uint256 destinationChainId,
        address destinationBridge,
        address sender,
        address recipient,
        uint256 amount,
        uint256 nonce
    ) public pure returns (bytes32) {
        return keccak256(
            abi.encode(
                sourceChainId, sourceBridge, destinationChainId, destinationBridge, sender, recipient, amount, nonce
            )
        );
    }
}
