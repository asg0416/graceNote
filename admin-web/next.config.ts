import type { NextConfig } from "next";
import path from "node:path";

const standaloneOutput = process.env.GRACENOTE_ADMIN_STANDALONE === "1";

const nextConfig: NextConfig = {
  ...(standaloneOutput ? { output: "standalone" } : {}),
  // Share the canonical policy asset with the Flutter app.
  turbopack: { root: path.resolve(__dirname, "..") },
  outputFileTracingRoot: path.resolve(__dirname, ".."),
  outputFileTracingIncludes: {
    "/*": ["./node_modules/sharp/**/*", "./node_modules/@img/sharp-*/**/*"],
  },
};

export default nextConfig;
