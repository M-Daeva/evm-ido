// Example: oracle worker signing through the self-hosted signing-guard + Vault.
//
//   bun run guard-example                    # check signer + update price once
//   bun run guard-example --price 101.25     # specific value
//   bun run guard-example --set-worker       # one-time: admin makes the Vault key the worker
//   bun run guard-example --attack-demo      # what a compromised backend would try
//
// Env (.env):
//   WORKER_VAULT={"addr":"https://<guard-host>:8443","keyName":"oracle-worker","address":"0x...",
//                 "roleIdFile":"/etc/oracle/role_id","secretIdFile":"/etc/oracle/secret_id"}
//   ADMIN_KEYSTORE=...   # only for --set-worker on testnets; mainnet admin = Safe / hardware wallet
// Process env (NOT .env — Node reads it before dotenv runs):
//   NODE_EXTRA_CA_CERTS=/etc/oracle/guard-ca.crt
import { formatEther, zeroAddress } from "viem";
import { handleTx, Network } from "../common";
import { initApp } from "./app";
import { loadAdminSigner, loadWorkerSigner } from "./signer.node";

const NETWORK: Network = Network.MonadTestnet;
const argv = process.argv.slice(2);
const flag = (name: string) => argv.includes(name);
const option = (name: string) => {
  const i = argv.indexOf(name);
  return i === -1 ? undefined : argv[i + 1];
};

async function expectRefused(label: string, fn: () => Promise<unknown>) {
  try {
    await fn();
    console.error(`✖ ${label}: was SIGNED — check policy.json!`);
    process.exitCode = 1;
  } catch (e) {
    console.log(`✔ ${label}: refused\n    ${(e as Error).message.split("\n")[0]}`);
  }
}

async function main() {
  // 1. Worker signer: AppRole login → short-lived token → guard. The key stays in the guard.
  const worker = await loadWorkerSigner();
  const app = await initApp(NETWORK, worker);

  const balance = await app.chain.getBalance(worker.address);
  console.log(`worker (Vault key): ${worker.address}`);
  console.log(`balance:            ${formatEther(balance as bigint)} ${app.provider.chain.nativeCurrency.symbol}`);
  if ((balance as bigint) === 0n) {
    console.warn("⚠  fund the worker with a little gas money (keep it small: it's a hot key)");
  }

  // 2. One-time: the ADMIN (never on the server) sets worker = Vault key
  if (flag("--set-worker")) {
    const admin = await loadAdminSigner();
    console.log(`\nadmin ${admin.address} → worker ${worker.address}`);
    await app.oracle.withSender(admin).tryUpdateConfig({ worker: worker.address });
    console.log("✔ worker updated");
  }

  // 3. Normal operation: handleTx builds the tx, the guard checks it against policy.json,
  //    signs, handleTx verifies the signature and broadcasts.
  const price = option("--price") ?? (100 + Math.random()).toFixed(4);
  console.log(`\nupdateRecord("${price}")`);
  const receipt = await app.oracle.tryUpdateRecord({ data: price });
  console.log(`✔ tx ${receipt.transactionHash}`);
  const record = await app.oracle.queryRecord();
  console.log(`record: data=${record.data} ts=${record.ts}`);

  // 4. Demo: a compromised backend has valid Vault credentials, but the guard
  //    still refuses anything that isn't a sane oracle update.
  //    ⚠ Each refusal counts toward the guard's lockdown budget (default 5/hour).
  if (flag("--attack-demo")) {
    console.log("\n--- attack demo (both must be refused) ---");
    await expectRefused("drain native coin", () =>
      handleTx(app.provider, { to: zeroAddress, data: "0x", value: 1_000_000n })
    );
    await expectRefused("push a 100x price", () =>
      app.oracle.tryUpdateRecord({ data: String(Number(price) * 100) })
    );
  }
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
