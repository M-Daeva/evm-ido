// Oracle worker loop: pushes a price every minute.
import { li, Network, wait } from "../common";
import { initApp } from "./app";
import { loadWorkerSigner } from "./signer.node";

const NETWORK: Network = Network.MonadTestnet;
const INTERVAL_MS = 60_000;

const PRICE_LIST: number[] = [123, 124, 123, 122];

async function main() {
  const worker = await loadWorkerSigner();
  const app = await initApp(NETWORK, worker);

  let i = 0;
  while (true) {
    const price = PRICE_LIST[i].toString();

    try {
      const receipt = await app.oracle.tryUpdateRecord({ data: price });
      i = (i + 1) % PRICE_LIST.length;
      li({ price, tx: receipt.transactionHash, gasUsed: receipt.gasUsed });
    } catch (error) {
      console.error(error);
    }

    await wait(INTERVAL_MS);
  }
}

main();
