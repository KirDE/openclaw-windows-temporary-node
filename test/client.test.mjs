import { execFile } from "node:child_process";
import test from "node:test";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";

const script = fileURLToPath(new URL("./result-delivery.ps1", import.meta.url));
const shells = process.platform === "win32" ? ["powershell.exe", "pwsh"] : ["pwsh"];

for (const shell of shells) {
  test(`client retries only the pending result (${shell})`, async (t) => {
    try {
      await promisify(execFile)(shell, ["-NoProfile", "-NonInteractive", "-File", script], {
        timeout: 30_000,
        env: { ...process.env, POWERSHELL_TELEMETRY_OPTOUT: "1", POWERSHELL_UPDATECHECK: "Off" },
      });
    } catch (error) {
      if (error.code === "ENOENT" && shell === "pwsh") return t.skip("pwsh is unavailable");
      throw error;
    }
  });
}
