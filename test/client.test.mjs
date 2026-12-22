import { execFile } from "node:child_process";
import test from "node:test";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";

const scripts = {
  "client retries only the pending result": "./result-delivery.ps1",
  "client offers readable prompts and a plain manual shortcut": "./easy-reconnect.ps1",
};
const shells = process.platform === "win32" ? ["powershell.exe", "pwsh"] : ["pwsh"];

for (const [name, file] of Object.entries(scripts)) for (const shell of shells) {
  test(`${name} (${shell})`, async (t) => {
    const script = fileURLToPath(new URL(file, import.meta.url));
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
