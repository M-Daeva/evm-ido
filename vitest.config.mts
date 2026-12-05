import { defineConfig } from "vitest/config";

export default defineConfig({
  test: {
    globals: false,
    environment: "node",
    include: ["scripts/tests/**/*.test.ts"],
    // every test file starts its own anvil, so files can run in parallel
    fileParallelism: true,
    testTimeout: 30_000,
    hookTimeout: 60_000,
    slowTestThreshold: 2_000,
  },
});
