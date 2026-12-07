"use strict";

const invoke = window.__TAURI__.core.invoke;
const $ = (id) => document.getElementById(id);

function showProblem(text) {
  $("problem").textContent = text || "";
  $("problem").hidden = !text;
}

function showForm(resumed) {
  $("opening").hidden = true;
  $("connect").hidden = false;
  if (resumed && resumed.server && !$("server").value) $("server").value = resumed.server;
  $("retry").hidden = !(resumed && resumed.server && resumed.problem);
  showProblem(resumed && resumed.problem);
  ($("server").value ? $("username") : $("server")).focus();
}

async function resume() {
  $("opening").hidden = false;
  $("connect").hidden = true;
  const resumed = await invoke("resume");
  if (!resumed.opened) showForm(resumed);
}

$("connect").addEventListener("submit", async (event) => {
  event.preventDefault();
  showProblem("");
  $("submit").disabled = true;
  $("submit").textContent = "Signing in…";
  try {
    await invoke("sign_in", {
      server: $("server").value,
      username: $("username").value,
      password: $("password").value,
    });
    $("password").value = "";
  } catch (problem) {
    showProblem(String(problem));
    $("submit").disabled = false;
    $("submit").textContent = "Sign in";
  }
});

$("retry").addEventListener("click", () => resume());

resume();
