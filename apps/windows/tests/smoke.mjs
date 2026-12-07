// Drives the built app on a Windows runner through WebView2's DevTools protocol (Microsoft's documented way to
// automate WebView2 with Playwright): each tab and status of the Connection window, sign-in against two stand-ins
// for the server (tests/fake-server.mjs), the session cookie, the link policy, closing to the tray and reopening
// signed in. It saves a screenshot of each state. Usage:
//   node smoke.mjs <app.exe> <server.pfx> <pfx passphrase> <screenshots dir> <playwright-core dir>
import { execFileSync, spawn } from "node:child_process";
import { mkdirSync, rmSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const [exe, pfx, passphrase, shots, playwrightDir] = process.argv.slice(2);
const { chromium } = await import(pathToFileURL(join(playwrightDir, "node_modules/playwright-core/index.mjs")));
const here = dirname(fileURLToPath(import.meta.url));
const port = 9222;
const LAB = "https://localhost:8443";
const SECOND = "https://localhost:8444";
const CONNECTION_PAGE = "http://tauri.localhost/index.html#connection";
mkdirSync(shots, { recursive: true });

function check(ok, what) {
  if (!ok) throw new Error(`failed: ${what}`);
  console.log(`ok: ${what}`);
}

// -EncodedCommand keeps a script's quotes intact through Windows' command-line quoting.
const powershell = (script) =>
  execFileSync("powershell", [
    "-NoProfile",
    "-EncodedCommand",
    Buffer.from(`$ProgressPreference = 'SilentlyContinue'; ${script}`, "utf16le").toString("base64"),
  ]).toString();

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

async function startServer(origin) {
  const server = spawn(process.execPath, [join(here, "fake-server.mjs"), pfx, passphrase, new URL(origin).port], {
    stdio: ["ignore", "pipe", "inherit"],
  });
  server.stdout.on("data", (chunk) => process.stdout.write(`[${new URL(origin).port}] ${chunk}`));
  await new Promise((resolve) => server.stdout.once("data", resolve));
  return server;
}

async function stopProcess(child) {
  if (child.exitCode === null) {
    child.kill();
    await new Promise((resolve) => child.once("exit", resolve));
  }
  await sleep(1000);
}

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
  throw new Error(`WebView2's DevTools endpoint did not come up: ${last?.message}`);
}

function desktopShot(name) {
  const path = join(shots, `${name}.png`).replaceAll("'", "''");
  powershell(
    "Add-Type -AssemblyName System.Windows.Forms, System.Drawing; " +
      "$b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds; $i = New-Object System.Drawing.Bitmap $b.Width, $b.Height; " +
      "[System.Drawing.Graphics]::FromImage($i).CopyFromScreen($b.Location, [System.Drawing.Point]::Empty, $b.Size); " +
      `$i.Save('${path}')`,
  );
}

// Right-clicks the app's tray icon through UI Automation, opening the hidden-icons flyout first when the
// taskbar keeps it there, and photographs the menu.
function trayMenuShot(name) {
  powershell(`
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
Add-Type -Name M -Namespace U -MemberDefinition '[DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y); [DllImport("user32.dll")] public static extern void mouse_event(uint f, int x, int y, uint d, System.UIntPtr e);'
$A = [Windows.Automation.AutomationElement]
function Find($pattern) {
  $buttons = $A::RootElement.FindAll([Windows.Automation.TreeScope]::Descendants,
    (New-Object Windows.Automation.PropertyCondition($A::ControlTypeProperty, [Windows.Automation.ControlType]::Button)))
  foreach ($b in $buttons) { if ($b.Current.Name -match $pattern) { return $b } }
}
$icon = Find '^Hypomnema$'
if (-not $icon) {
  $chevron = Find '(?i)show hidden icons'
  if (-not $chevron) { throw 'no tray icon and no hidden-icons button' }
  $chevron.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
  Start-Sleep -Milliseconds 800
  $icon = Find '^Hypomnema$'
}
if (-not $icon) { throw 'the tray icon is not found' }
$r = $icon.Current.BoundingRectangle
[void][U.M]::SetCursorPos([int]($r.X + $r.Width / 2), [int]($r.Y + $r.Height / 2))
[U.M]::mouse_event(0x0008, 0, 0, 0, [System.UIntPtr]::Zero)
[U.M]::mouse_event(0x0010, 0, 0, 0, [System.UIntPtr]::Zero)
Start-Sleep -Milliseconds 800
`);
  desktopShot(name);
  powershell("Add-Type -AssemblyName System.Windows.Forms; [System.Windows.Forms.SendKeys]::SendWait('{ESC}{ESC}')");
}

const shot = (page, name) => page.screenshot({ path: join(shots, `${name}.png`) });
const onServer = (page, origin) =>
  page.waitForURL((url) => url.origin === new URL(origin).origin, { timeout: 30_000 });
const serverState = (page) => page.locator("#state").textContent();
const statusIs = (page, kind) => page.locator(`#status[data-kind="${kind}"]`).waitFor({ timeout: 30_000 });

async function connectionWindow(page) {
  // What the tray's Connection… does.
  await page.evaluate((url) => (location.href = url), CONNECTION_PAGE);
  await page.waitForURL((url) => url.hostname === "tauri.localhost");
  await page.locator("#status:not([data-kind=loading])").waitFor();
}

async function signIn(page, server, name) {
  await page.fill("#server", server);
  await page.fill("#name", name);
  await page.fill("#username", "owner");
  await page.fill("#password", "correct horse");
  await page.click("#submit");
  await onServer(page, server);
  await page.locator("#state").waitFor();
  check((await serverState(page)) === "signed in", `${name} opens signed in`);
}

const lab = await startServer(LAB);
let second = await startServer(SECOND);

// 1. First start: the bundled Connection window, no server yet.
let app = launch();
let { browser, page } = await attach();
await page.waitForURL((url) => url.hostname === "tauri.localhost");
check(true, `the Connection window is bundled (${page.url()})`);
await statusIs(page, "not_configured");
check(true, "status: no server yet");
await shot(page, "01-connection-empty");

// 2. Test: a public plain-http address is refused; a bare host name means https; the stand-in answers as Hypomnema.
await page.fill("#server", "http://hypomnema.example.com");
await page.click("#test");
await page.locator("#result", { hasText: "https://" }).waitFor();
check(true, "Test refuses public plain http");
await page.fill("#server", "localhost:8443");
await page.click("#test");
await page.locator('#result[data-kind="signed_out"]').waitFor();
check(true, "Test of a bare host name reaches https://localhost:8443 as a Hypomnema server");
await shot(page, "02-connection-test-reachable");

// 3. The form filled in, then a wrong password refused with a reason.
await page.fill("#name", "Lab");
await page.fill("#username", "owner");
await page.fill("#password", "x");
await shot(page, "03-connection-filled");
await page.click("#submit");
await page.locator("#result", { hasText: "Wrong name or password" }).waitFor();
check(true, "a wrong password is refused");
await shot(page, "04-connection-error-wrong-password");

// 4. Sign in: the server's page opens in the window, carrying the session cookie for its host alone.
await signIn(page, LAB, "Lab");
await shot(page, "05-web-client-signed-in");
desktopShot("05-desktop");
const cookies = (await page.context().cookies(LAB)).filter((cookie) => cookie.name.includes("hypomnema_session"));
console.log(JSON.stringify(cookies.map(({ value, ...rest }) => rest)));
check(cookies.length === 1, "one session cookie");
const [cookie] = cookies;
check(cookie.name === "__Host-hypomnema_session", "the secure cookie name is kept");
check(cookie.domain === "localhost", `host-only for ${cookie.domain}, no leading dot`);
check(cookie.httpOnly && cookie.secure && cookie.sameSite === "Lax", "HttpOnly, Secure, SameSite=Lax");
check((await page.context().cookies("https://example.com/")).length === 0, "no cookie for another origin");

// 5. An external link stays out of the window (the app hands it to the default browser).
await page.click("#external");
await sleep(3000);
check(new URL(page.url()).origin === LAB, "an external link does not leave the server");

// 6. A GitHub App install stays in the window and returns to the server signed in.
await page.evaluate(() => (location.href = "https://github.com/apps/hypomnema/installations/new"));
await page.waitForURL((url) => url.hostname === "github.com", { timeout: 30_000 });
check(true, `the GitHub App install opens in the window (${page.url()})`);
await shot(page, "06-github-app-install");
await page.evaluate((back) => (location.href = back), `${LAB}/api/v1/integrations/github/app/installed`);
await onServer(page, LAB);
await page.locator("#state").waitFor();
check((await serverState(page)) === "signed in", "the return to the control plane carries the session");
await page.evaluate(() => (location.href = "https://github.com/"));
await sleep(3000);
check(new URL(page.url()).origin === LAB, "after the return, github.com is external again");

// 7. Connection…: connected.
await connectionWindow(page);
await statusIs(page, "connected");
check((await page.locator("#status-detail").textContent()).includes("Lab"), "status: connected to Lab");
await shot(page, "07-connection-connected");

// 8. Servers: add a second server, then the saved list.
await page.click("#tab-servers");
await page.click("#add");
await signIn(page, SECOND, "Second");
await connectionWindow(page);
await page.click("#tab-servers");
await page.locator("#server-list li").nth(1).waitFor();
check((await page.locator("#server-list li").count()) === 2, "two saved servers");
await shot(page, "08-servers-two-saved");

// 9. About: the logo and the version.
await page.click("#tab-about");
check((await page.locator("#version").textContent()) === "Version 0.1.0", "About shows the version");
check(await page.locator("#about img").evaluate((img) => img.naturalWidth > 0), "About shows the logo");
await shot(page, "09-about");

// 10. Sign out: signed out.
await page.click("#tab-connection");
await statusIs(page, "connected");
await page.click("#sign-out");
await statusIs(page, "signed_out");
check(true, "status: signed out");
await shot(page, "10-connection-signed-out");

// 11. Unreachable: the server is down.
await signIn(page, SECOND, "Second");
await connectionWindow(page);
await stopProcess(second);
await page.reload();
await statusIs(page, "unreachable");
check(true, "status: unreachable");
await shot(page, "11-connection-unreachable");

// 12. Session expired: the server is back and no longer knows the session.
second = await startServer(SECOND);
await page.click("#status-action");
await statusIs(page, "expired");
check(true, "status: session expired");
await shot(page, "12-connection-expired");

// 13. Remove a server, then switch to the other one from the list.
await page.click("#tab-servers");
await page.locator('#server-list li[data-origin="https://localhost:8444"] button.danger').click();
await shot(page, "13-servers-remove-confirm");
await page.locator("#server-list .confirm button.danger").click();
await page.locator('#server-list li[data-origin="https://localhost:8444"]').waitFor({ state: "detached" });
check((await page.locator("#server-list li").count()) === 1, "the removed server is gone");
await page.locator('#server-list li[data-origin="https://localhost:8443"] button.secondary').click();
await onServer(page, LAB);
await page.locator("#state").waitFor();
check((await serverState(page)) === "signed in", "Open in the list switches to Lab, signed in");

// 14. Closing the window keeps the app running in the tray.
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
check(after.trim() === "True False", "the window is hidden, not destroyed");
// Taskbar automation differs between Windows images, so a missing picture is reported, not failed.
try {
  trayMenuShot("14-tray-menu");
  console.log("ok: the tray menu photographed");
} catch (error) {
  console.log(`warning: no tray menu picture: ${error.message}`);
}

// 15. Quit and reopen with WebView2's own data removed: the session comes from the credential store alone.
await stopProcess(app);
rmSync(join(process.env.LOCALAPPDATA, "dev.hypomnema.windows", "EBWebView"), { recursive: true, force: true });
app = launch();
({ browser, page } = await attach());
await onServer(page, LAB);
await page.locator("#state").waitFor();
check((await serverState(page)) === "signed in", "reopened signed in to Lab from the credential store");
await shot(page, "15-reopened-signed-in");
await browser.close();
await stopProcess(app);
await stopProcess(lab);
await stopProcess(second);
console.log("smoke passed");
