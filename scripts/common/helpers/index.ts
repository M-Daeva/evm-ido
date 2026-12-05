// Wires helpers for a provider.
import type { Address } from "viem";
import {
  CONTRACT,
  getContractAddress,
  getTokenAddressSet,
  type AppToken,
  type Network,
} from "../config";
import type { Provider } from "../provider";
import { ChainHelpers } from "./chain";
import { MinterHelpers } from "./minter";
import { DeployHelpers, OracleHelpers } from "./oracle";

export * from "./base";
export * from "./chain";
export * from "./create2";
export * from "./minter";
export * from "./oracle";

export interface ContractAddresses {
  oracle: Address;
  /** Optional: the Minter isn't deployed on every network yet */
  minter?: Address;
}

export interface App {
  provider: Provider;
  chain: ChainHelpers;
  deploy: DeployHelpers;
  oracle: OracleHelpers;
  minter?: MinterHelpers;
  token: Partial<Record<AppToken, Address>>;
}

export function getContractAddresses(network: Network): ContractAddresses {
  const minter = CONTRACT.MINTER.ADDRESS[network];
  return {
    oracle: getContractAddress("ORACLE", network),
    ...(minter ? { minter } : {}),
  };
}

export function getHelperSet(provider: Provider, addresses: ContractAddresses): App {
  return {
    provider,
    chain: new ChainHelpers(provider),
    deploy: new DeployHelpers(provider),
    oracle: new OracleHelpers(provider, addresses.oracle),
    minter: addresses.minter ? new MinterHelpers(provider, addresses.minter) : undefined,
    token: getTokenAddressSet(provider.network),
  };
}
