// Drives the built app on a Windows runner through WebView2's DevTools protocol (Microsoft's documented way to
// automate WebView2 with Playwright): the connection page, sign-in against tests/fake-server.mjs, the session
// cookie, the link policy, closing to the tray and reopening signed in. Usage:
//   node smoke.mjs <app.exe> <server origin> <screenshots dir> <playwright-core dir>
import { execFileSync, spawn } from "node:child_process";
import { mkdirSync, rmSync } from "node:fs";
import { join } from "node:path";
import { pathToFileURL } from "node:url";

const [exe, server, shots, playwrightDir] = process.argv.slice(2);
const { chromium } = await import(pathToFileURL(join(playwrightDir, "node_modules/playwright-core/index.mjs")));
const origin = new URL(server).origin;
const port = 9222;
mkdirSync(shots, { recursive: true });

function check(ok, what) {
  if (!ok) throw new Error(`failed: ${what}`);
  console.log(`ok: ${what}`);
}

// -EncodedCommand keeps a script's quotes intact through Windows' command-line quoting.
const powershell = (script) =>
  execFileSync("powershell", ["-NoProfile", "-EncodedCommand", Buffer.from(`$ProgressPreference = 'SilentlyContinue'; ${script}`, "utf16le").toString("base64")])
    .toString();

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

function launch() {
  // CI opens WebView2's DevTools port with the machine's WebView2 policy key (ci.yml, Windows app).
  const app = spawn(exe, [], { stdio: "inherit" });
  app.on("exit", (code) => console.log(`app exited with ${code}`));
  return app;
}

async function attach() {
  let last;
  for (let i = 0; i < 120; i++) {
    try {
      const version = await (await fetch(`http://127.0.0.1:${port}/json/version`)).json();
      const browser = await chromium.connectOverCDP(`http://127.0.0.1:${port}`);
      console.log(`attached to ${version.Browser}`);
      for (let j = 0; j < 60; j++) {
        const page = browser.contexts().flatMap((context) => context.pages())[0];
        if (page) return { browser, page };
        await sleep(500);
      }
    } catch (error) {
      last = error;
      if (i % 20 === 0) console.log(`waiting for WebView2's DevTools endpoint: ${error.message}`);
      await sleep(500);
    }
  }
  console.log(
    powershell(
      "Get-CimInstance Win32_Process | Where-Object { $_.Name -match 'hypomnema|msedgewebview2' } | " +
        "Format-List ProcessId,ParentProcessId,SessionId,CommandLine; netstat -ano | Select-String LISTENING",
    ),
  );
  throw new Error(`WebView2's DevTools endpoint did not come up: ${last?.message}`);
}

const onServer = (page) => page.waitForURL((url) => url.origin === origin, { timeout: 30_000 });
const state = (page) => page.locator("#state").textContent();

async function stop(app) {
  app.kill();
  await new Promise((resolve) => (app.exitCode === null ? app.once("exit", resolve) : resolve()));
  await sleep(2000);
}

// 1. First start: the bundled connection page.
let app = launch();
let { browser, page } = await attach();
await page.locator("#connect").waitFor({ state: "visible" });
check(new URL(page.url()).hostname === "tauri.localhost", `the connection page is bundled (${page.url()})`);
await page.screenshot({ path: join(shots, "1-connection-page.png") });

// 2. A public plain-http address and a wrong password are refused with a reason.
await page.fill("#server", "http://hypomnema.example.com");
await page.fill("#username", "owner");
await page.fill("#password", "x");
await page.click("#submit");
await page.locator("#problem").waitFor({ state: "visible" });
check((await page.locator("#problem").textContent()).includes("https://"), "public plain http is refused");
await page.fill("#server", server);
await page.click("#submit");
await page.locator("#problem", { hasText: "Wrong name or password" }).waitFor();
check(true, "a wrong password is refused");
await page.screenshot({ path: join(shots, "2-wrong-password.png") });

// 3. Sign in: the server's page opens in the window, carrying the session cookie.
await page.fill("#password", "correct horse");
await page.click("#submit");
await onServer(page);
await page.locator("#state").waitFor();
check((await state(page)) === "signed in", "the server's page opens signed in");
await page.screenshot({ path: join(shots, "3-signed-in.png") });
const desktop = join(shots, "3-desktop.png").replaceAll("'", "''");
powershell(
  "Add-Type -AssemblyName System.Windows.Forms, System.Drawing; " +
    "$b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds; $i = New-Object System.Drawing.Bitmap $b.Width, $b.Height; " +
    "[System.Drawing.Graphics]::FromImage($i).CopyFromScreen($b.Location, [System.Drawing.Point]::Empty, $b.Size); " +
    `$i.Save('${desktop}')`,
);

const cookies = (await page.context().cookies()).filter((cookie) => cookie.name.includes("hypomnema_session"));
console.log(JSON.stringify(cookies.map(({ value, ...rest }) => rest)));
check(cookies.length === 1, "one session cookie");
const [cookie] = cookies;
check(cookie.name === "__Host-hypomnema_session", "the secure cookie name is kept");
check(cookie.domain === new URL(server).hostname, `host-only for ${cookie.domain}, no leading dot`);
check(cookie.httpOnly && cookie.secure && cookie.sameSite === "Lax", "HttpOnly, Secure, SameSite=Lax");
check((await page.context().cookies("https://example.com/")).length === 0, "no cookie for another origin");

// 4. An external link stays out of the window (the app hands it to the default browser).
await page.click("#external");
await sleep(3000);
check(new URL(page.url()).origin === origin, "an external link does not leave the server");

// 5. A GitHub App install stays in the window and returns to the server signed in.
await page.evaluate(() => (location.href = "https://github.com/apps/hypomnema/installations/new"));
await page.waitForURL((url) => url.hostname === "github.com", { timeout: 30_000 });
check(true, `the GitHub App install opens in the window (${page.url()})`);
await page.screenshot({ path: join(shots, "4-github-app-install.png") });
await page.evaluate((back) => (location.href = back), `${origin}/api/v1/integrations/github/app/installed`);
await onServer(page);
await page.locator("#state").waitFor();
check((await state(page)) === "signed in", "the return to the control plane carries the session");
await page.evaluate(() => (location.href = "https://github.com/"));
await sleep(3000);
check(new URL(page.url()).origin === origin, "after the return, github.com is external again");

// 6. Closing the window keeps the app running in the tray.
await browser.close();
const user32 =
  "Add-Type -Name W -Namespace U -MemberDefinition '" +
  '[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindow(string c, string t);' +
  '[DllImport("user32.dll")] public static extern bool IsWindow(IntPtr h);' +
  '[DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);' +
  '[DllImport("user32.dll")] public static extern IntPtr SendMessage(IntPtr h, uint m, IntPtr w, IntPtr l);' +
  "'; ";
// PowerShell passes $null to a string parameter as "", which FindWindow would take as a class name.
const handle = powershell(`${user32}[U.W]::FindWindow([NullString]::Value, 'Hypomnema')`).trim();
check(/^[1-9]\d*$/.test(handle), `the main window is found (${handle})`);
// WM_CLOSE (0x10), what the title bar's close button sends.
powershell(`${user32}[void][U.W]::SendMessage([IntPtr]${handle}, 0x10, [IntPtr]::Zero, [IntPtr]::Zero)`);
await sleep(3000);
check(app.exitCode === null, "closing the window keeps the app running");
const after = powershell(`${user32}"$([U.W]::IsWindow([IntPtr]${handle})) $([U.W]::IsWindowVisible([IntPtr]${handle}))"`);
console.log(`after close, the window exists and is visible: ${after.trim()}`);
check(after.trim() === "True False", "the window is hidden, not destroyed");

// 7. Quit and reopen with WebView2's own data removed: the session comes from the credential store alone.
await stop(app);
rmSync(join(process.env.LOCALAPPDATA, "dev.hypomnema.windows", "EBWebView"), { recursive: true, force: true });
app = launch();
({ browser, page } = await attach());
await onServer(page);
await page.locator("#state").waitFor();
check((await state(page)) === "signed in", "reopened signed in from the credential store");
await page.screenshot({ path: join(shots, "5-reopened-signed-in.png") });
await browser.close();
await stop(app);
console.log("smoke passed");
