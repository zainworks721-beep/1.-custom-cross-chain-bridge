# Custom Cross-Chain Token Bridge Without Chainlink (`custom-cross-chain-bridge`)

An educational burn-and-mint cross-chain token bridge built with Solidity, Foundry, and a Node.js (`ethers` v6) backend relayer—without Chainlink or any third-party messaging provider.

## Architecture & Flow

1. **Source Chain (`BridgeToken.sol` + `SourceBridge.sol`)**:
   - User approves `SourceBridge` to spend `BridgeToken`.
   - User calls `initiateTransfer(destinationChainId, destinationBridge, recipient, amount)`.
   - `SourceBridge` pulls tokens from the user, burns them (`BridgeToken.burn`), increments `s_nonce`, computes a deterministic `bytes32 transferId`, and emits `TransferInitiated`.
2. **Backend Relayer (`relayer/relay.mjs`)**:
   - Accepts a source transaction hash (`--tx <hash>` or `SOURCE_TX_HASH`).
   - Fetches the receipt from `SOURCE_RPC_URL` and waits for `SOURCE_CONFIRMATIONS`.
   - Confirms the transaction succeeded and the `TransferInitiated` event was emitted by `SOURCE_BRIDGE_ADDRESS`.
   - Decodes the event and calls `completeTransfer(...)` on `DESTINATION_BRIDGE_ADDRESS` using the dedicated `RELAYER_PRIVATE_KEY` wallet.
   - Reports success only after destination-chain confirmation.
3. **Destination Chain (`BridgeToken.sol` + `DestinationBridge.sol`)**:
   - Restricts `completeTransfer` to `onlyRelayer`.
   - Validates `trustedSourceChainId`, `trustedSourceBridge`, `destinationChainId == block.chainid`, `destinationBridge == address(this)`, non-zero addresses/amount, and recomputes `expectedTransferId`.
   - Checks `processedTransfers[transferId]` to prevent replay attacks, marks it `true` before calling `i_token.mint(recipient, amount)` (reverts roll back state automatically), and emits `TransferCompleted`.

## Trust Model (Important)

This is an **educational centralized-relayer bridge**, NOT a trustless light-client or optimistic/ZK bridge:
- Users trust the authorized backend relayer to accurately verify confirmed source-chain events and submit them honestly on the destination chain.
- Replay protection (`processedTransfers[transferId]`) ensures even a compromised or buggy relayer cannot mint the same `transferId` twice, and source/destination contract binding prevents cross-bridge spoofing.

## Verification

```bash
forge fmt --check
forge build
forge test -vv
```

## Relayer Setup

```bash
cd relayer
npm install
# Configure ../.env from ../.env.example (never commit .env!)
node relay.mjs --tx 0xYOUR_SOURCE_TX_HASH
```
