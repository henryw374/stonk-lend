import { rm } from "node:fs/promises";
import { resolve } from "node:path";
import { spawn } from "node:child_process";
import { fileURLToPath } from "node:url";

const frontendDir = resolve(fileURLToPath(new URL("..", import.meta.url)));
const outputDir = resolve(frontendDir, "../docs/site");

await rm(outputDir, { recursive: true, force: true });

const viteCommand = process.platform === "win32" ? "vite.cmd" : "vite";
const child = spawn(viteCommand, ["build", "--outDir", outputDir, "--base", "./"], {
  cwd: frontendDir,
  stdio: "inherit",
});

child.on("exit", (code, signal) => {
  if (signal) {
    process.kill(process.pid, signal);
  } else {
    process.exitCode = code ?? 1;
  }
});
