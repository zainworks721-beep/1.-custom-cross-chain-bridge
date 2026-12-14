import "dotenv/config";
import { ethers } from "ethers";

// Minimal ABIs required by the relayer.
const SOURCE_BRIDGE_ABI = [
  "event TransferInitiated(bytes32 indexed transferId, uint256 sourceChainId, address sourceBridge, uint256 indexed destinationChainId, address destinationBridge, address indexed sender, address recipient, uint256 amount, uint256 nonce)"
];

const DESTINATION_BRIDGE_ABI = [
  "function completeTransfer(bytes32 transferId, uint256 sourceChainId, address sourceBridge, uint256 destinationChainId, address destinationBridge, address sender, address recipient, uint256 amount, uint256 nonce) external",
  "function processedTransfers(bytes32 transferId) external view returns (bool)"
];

function getTxHashFromArgs() {
  const txFlagIndex = process.argv.indexOf("--tx");
  if (txFlagIndex !== -1 && process.argv[txFlagIndex + 1]) {
    return process.argv[txFlagIndex + 1];
  }
  if (process.argv[2] && process.argv[2].startsWith("0x")) {
    return process.argv[2];
  }
  return process.env.SOURCE_TX_HASH;
}

function requireEnv(name) {
  const value = process.env[name];
  if (!value) {
    throw new Error(`Missing required environment variable: ${name}`);
  }
  return value;
}

async function main() {
  const sourceTxHash = getTxHashFromArgs();
  if (!sourceTxHash) {
    throw new Error("Provide a source tx hash via --tx <0x...> or SOURCE_TX_HASH env var");
  }

  const sourceRpcUrl = requireEnv("SOURCE_RPC_URL");
  const destinationRpcUrl = requireEnv("DESTINATION_RPC_URL");
  const relayerPrivateKey = requireEnv("RELAYER_PRIVATE_KEY");
  const sourceBridgeAddress = ethers.getAddress(requireEnv("SOURCE_BRIDGE_ADDRESS"));
  const destinationBridgeAddress = ethers.getAddress(requireEnv("DESTINATION_BRIDGE_ADDRESS"));
  const requiredConfirmations = Number(process.env.SOURCE_CONFIRMATIONS || "2");

  const sourceProvider = new ethers.JsonRpcProvider(sourceRpcUrl);
  const destinationProvider = new ethers.JsonRpcProvider(destinationRpcUrl);
  const relayerWallet = new ethers.Wallet(relayerPrivateKey, destinationProvider);

  console.log(`1. Fetching source transaction receipt: ${sourceTxHash}`);
  const tx = await sourceProvider.getTransaction(sourceTxHash);
  if (!tx) {
    throw new Error(`Source transaction not found: ${sourceTxHash}`);
  }

  console.log(`2. Waiting for ${requiredConfirmations} source-chain confirmation(s)...`);
  const receipt = await tx.wait(requiredConfirmations);
  if (!receipt || receipt.status !== 1) {
    throw new Error("Source transaction reverted or receipt unavailable");
  }

  const iface = new ethers.Interface(SOURCE_BRIDGE_ABI);
  let decodedEvent = null;

  for (const log of receipt.logs) {
    // Only trust logs emitted by the configured SourceBridge contract.
    if (ethers.getAddress(log.address) !== sourceBridgeAddress) {
      continue;
    }
    try {
      const parsed = iface.parseLog({ topics: log.topics, data: log.data });
      if (parsed && parsed.name === "TransferInitiated") {
        decodedEvent = parsed;
        break;
      }
    } catch {
      // Ignore unrelated logs.
    }
  }

  if (!decodedEvent) {
    throw new Error(`No TransferInitiated event found from SourceBridge (${sourceBridgeAddress})`);
  }

  const {
    transferId,
    sourceChainId,
    sourceBridge,
    destinationChainId,
    destinationBridge,
    sender,
    recipient,
    amount,
    nonce
  } = decodedEvent.args;

  console.log("3. Decoded TransferInitiated:");
  console.log(`   - Transfer ID:        ${transferId}`);
  console.log(`   - Source Chain ID:    ${sourceChainId}`);
  console.log(`   - Destination Chain:  ${destinationChainId}`);
  console.log(`   - Destination Bridge: ${destinationBridge}`);
  console.log(`   - Sender:             ${sender}`);
  console.log(`   - Recipient:          ${recipient}`);
  console.log(`   - Amount (wei):       ${amount}`);
  console.log(`   - Nonce:              ${nonce}`);

  if (ethers.getAddress(destinationBridge) !== destinationBridgeAddress) {
    throw new Error(
      `Event destinationBridge (${destinationBridge}) does not match configured DESTINATION_BRIDGE_ADDRESS (${destinationBridgeAddress})`
    );
  }

  const destBridge = new ethers.Contract(destinationBridgeAddress, DESTINATION_BRIDGE_ABI, relayerWallet);

  const alreadyProcessed = await destBridge.processedTransfers(transferId);
  if (alreadyProcessed) {
    throw new Error(`Transfer ${transferId} has already been processed on destination bridge`);
  }

  console.log(`4. Submitting completeTransfer from relayer ${relayerWallet.address}...`);
  const destTx = await destBridge.completeTransfer(
    transferId,
    sourceChainId,
    sourceBridge,
    destinationChainId,
    destinationBridge,
    sender,
    recipient,
    amount,
    nonce
  );
  console.log(`   - Submitted destination tx: ${destTx.hash}`);

  const destReceipt = await destTx.wait(1);
  if (!destReceipt || destReceipt.status !== 1) {
    throw new Error(`Destination transaction failed: ${destTx.hash}`);
  }

  console.log(`5. Relay complete! Confirmed destination tx hash: ${destReceipt.hash}`);
}

main().catch((err) => {
  console.error("Relay failed:", err.message || err);
  process.exit(1);
});
