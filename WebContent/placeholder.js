// Placeholder social page: shows what the shell provides and exercises the bridge both ways.
const host = window.alboriaHost;
const bridge = window.alboriaBridge;
const $ = (id) => document.getElementById(id);

$("origin").textContent = location.origin + "/";

if (!host || !bridge) {
  document.body.textContent = "Open this inside the Alboria app.";
} else {
  document.documentElement.dataset.theme = host.theme;

  // Host values, as the social bundle would read them.
  const rows = {
    apiBase: host.apiBase,
    assetBase: host.assetBase,
    lang: host.lang,
    theme: host.theme,
    route: JSON.stringify(host.route),
    capabilities: JSON.stringify(host.capabilities),
  };
  for (const [name, value] of Object.entries(rows)) {
    const dt = document.createElement("dt");
    dt.textContent = name;
    const dd = document.createElement("dd");
    dd.textContent = value;
    $("host").append(dt, dd);
  }

  // Web to native, as a request with an answer.
  $("ask").addEventListener("click", async () => {
    try {
      const info = await bridge.request("shellInfo");
      $("shell").textContent = `${info.name} (${info.bundleIdentifier})`;
    } catch (error) {
      $("shell").textContent = `Error: ${error.message}`;
    }
  });

  // Native to web.
  let pings = 0;
  bridge.subscribe((message) => {
    if (message.type === "ping") $("pings").textContent = String(++pings);
  });

  // The policy at work: an image from alboria.org is allowed, one from elsewhere is blocked.
  const check = (label, ok) => {
    const li = document.createElement("li");
    li.className = ok ? "ok" : "bad";
    li.textContent = label;
    $("csp").append(li);
  };
  document.addEventListener("securitypolicyviolation", (event) => {
    const blocked = event.blockedURI.startsWith("https://example.com");
    check(`Blocked ${event.violatedDirective.split(" ")[0]}: ${event.blockedURI}`, blocked);
  });
  const allowed = new Image();
  allowed.onload = () => check("Loaded an image from https://alboria.org", true);
  allowed.onerror = () => check("Could not load https://alboria.org/assets/favicon.svg (offline?)", false);
  allowed.src = "https://alboria.org/assets/favicon.svg";
  new Image().src = "https://example.com/not-allowed.png";

  bridge.post("ready");
}
