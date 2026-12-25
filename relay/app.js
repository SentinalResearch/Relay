/* ============================================================
   Relay — app.js
   Chat engine (demo mode & API streaming), Sentinal design
   ============================================================ */

// ------------------------------------------------------------
// 1. helpers
// ------------------------------------------------------------
const LEGACY_DEMO = ["aurora", "pulsar", "quasar", "comet"];
const modelLabel = (m) => (m && !LEGACY_DEMO.includes(m)) ? m : "relay";

// ------------------------------------------------------------
// 2. STATE
// ------------------------------------------------------------
const store = {
  get(k, d) { try { return JSON.parse(localStorage.getItem(k)) ?? d; } catch { return d; } },
  set(k, v) { try { localStorage.setItem(k, JSON.stringify(v)); } catch {} },
};

let settings = store.get("relay.settings", store.get("cosmicchat.settings", {}));
// settings: { apiUrl, apiKey, apiModel }

let convos = store.get("relay.convos", store.get("cosmicchat.convos", []));
let activeConvoId = null;
let openTabs = store.get("relay.tabs", []); // ids of chats shown as tabs
let isBusy = false;

const $ = (id) => document.getElementById(id);
const messagesEl = $("messages");
const inputEl = $("input");
const sendBtn = $("sendBtn");

// generation control — the send button becomes a stop button while a reply streams
let activeAbort = null;  // AbortController of the in-flight stream
let userStopped = false; // separates "I pressed stop" from a timeout
function setSendStopMode(on) {
  sendBtn.classList.toggle("stopping", on);
  sendBtn.title = on ? "Stop generation" : "Send";
  sendBtn.setAttribute("aria-label", on ? "Stop" : "Send");
}
function stopGeneration() {
  userStopped = true;
  if (activeAbort) activeAbort.abort();
}
// model picker lives in the rail's Model block — click the name to switch
const railModelPicker = $("railModelPicker");
const railModelBtn = $("railModelBtn");
const railModelMenu = $("railModelMenu");
const railModelLabel = $("railModelLabel");
const convoListEl = $("historyMenu");
const landingEl = $("landing");

// ---- Dynamic island — the header morphs while a model works --------------
const topbarEl = document.querySelector(".topbar");
const islandLabel = $("islandLabel");
const islandTok = $("islandTok");
let islandTimer = null;

function islandBusy(label) {
  clearTimeout(islandTimer);
  islandLabel.textContent = label;
  islandTok.textContent = "";
  topbarEl.classList.remove("settled", "failed", "phase-streaming");
  topbarEl.classList.toggle("phase-streaming", label === "streaming");
  topbarEl.classList.add("busy");
}
function islandSettle(label = "done") {
  islandLabel.textContent = label;
  topbarEl.classList.remove("phase-streaming");
  topbarEl.classList.add("settled");
  topbarEl.classList.toggle("failed", label === "failed");
  if (label === "failed") islandTok.textContent = "";
  // on success the final tok count / t/s stays visible until it collapses
  islandTimer = setTimeout(() => topbarEl.classList.remove("busy", "settled", "failed"), 1700);
}
function islandClear() {
  clearTimeout(islandTimer);
  topbarEl.classList.remove("busy", "settled", "failed", "phase-streaming");
}

function activeConvo() {
  return convos.find((c) => c.id === activeConvoId);
}

function saveState() {
  store.set("relay.convos", convos);
  store.set("relay.settings", settings);
  store.set("relay.tabs", openTabs);
}

function timeLabel() {
  return new Date().toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" });
}

function apiEnabled() {
  return Boolean(settings.apiUrl && settings.apiUrl.trim());
}

function currentModel() {
  return settings.apiModel || "demo";
}

// ------------------------------------------------------------
// 1.5 THEME — Light/Dark, persisted (matches the marketing site)
// ------------------------------------------------------------
function applyTheme(t) {
  document.documentElement.dataset.theme = t;
  document.querySelectorAll("[data-theme-pick]").forEach((b) =>
    b.setAttribute("aria-pressed", String(b.dataset.themePick === t)));
  try { localStorage.setItem("relay-theme", t); } catch {}
}
document.querySelectorAll("[data-theme-pick]").forEach((b) =>
  b.addEventListener("click", () => applyTheme(b.dataset.themePick)));

// ------------------------------------------------------------
// 3. RENDERING
// ------------------------------------------------------------
function renderConvoList() {
  convoListEl.innerHTML = "";
  // only real sessions belong in History — empty drafts are hidden
  convos
    .filter((c) => c.messages.length > 0)
    .forEach((c, idx) => {
    const item = document.createElement("div");
    item.className = "convo-item" + (c.id === activeConvoId ? " active" : "");
    item.style.animationDelay = `${idx * 0.04}s`;
    item.innerHTML = `
      <span class="convo-title"></span>
      <button class="convo-delete" title="Delete">✕</button>`;
    item.querySelector(".convo-title").textContent = c.title || "Untitled transmission";
    item.addEventListener("click", (e) => {
      if (e.target.classList.contains("convo-delete")) return;
      openConvo(c.id);
      closeHistoryMenu();
    });
    item.querySelector(".convo-delete").addEventListener("click", (e) => {
      e.stopPropagation();
      convos = convos.filter((x) => x.id !== c.id);
      openTabs = openTabs.filter((t) => t !== c.id);
      if (activeConvoId === c.id) {
        activeConvoId = openTabs[openTabs.length - 1] ?? convos[0]?.id ?? null;
        if (!activeConvoId) createConvo();
      }
      saveState();
      renderTabs();
      renderConvoList();
      renderAllMessages();
    });
    convoListEl.appendChild(item);
  });
}

function renderAllMessages() {
  clearThoughtFocus(); // focus never survives a tab switch
  messagesEl.innerHTML = "";
  const convo = activeConvo();
  if (convo && convo.messages.length > 0) {
    convo.messages.forEach((m) => messagesEl.appendChild(buildMessageEl(m)));
    scrollToBottom();
  }
  updateLandingView();
  updateMeters();
}

// ---- Context management --------------------------------------------------
// Every turn we send the last N messages (Settings → Context, default 20);
// older ones silently drop out of the request. The rail meters show it live.
function contextWindow() {
  const n = parseInt(settings.ctxLen, 10);
  return Number.isFinite(n) && n >= 2 ? n : 20;
}

const railThoughts = $("railThoughts");
const railDot = $("railDot");
const railLabel = $("railLabel");
const railFocusClose = $("railFocusClose");
const RAIL_PLACEHOLDER = "Reasoning models project their thoughts here, live.";

function railThinking(text, active) {
  railDot.hidden = !active;
  if (text !== undefined) {
    railThoughts.textContent = text || "…";
    railThoughts.scrollTop = railThoughts.scrollHeight;
  }
}

// FOCUS MODE — clicking "thoughts" on a message dissects that turn's
// reasoning in the rail instead of expanding it inline.
let focusedMsg = null;

function clearThoughtFocus() {
  focusedMsg = null;
  railLabel.textContent = "Thinking";
  railFocusClose.hidden = true;
  railThoughts.textContent = RAIL_PLACEHOLDER;
  document.querySelectorAll(".thought-toggle.open").forEach((b) => b.classList.remove("open"));
}

function focusThoughts(m, btn) {
  if (focusedMsg === m) { clearThoughtFocus(); return; } // toggle off
  focusedMsg = m;
  railDot.hidden = true;
  railLabel.textContent = "Focus";
  railFocusClose.hidden = false;
  railThoughts.textContent = m.reasoning;
  railThoughts.scrollTop = 0;
  document.querySelectorAll(".thought-toggle.open").forEach((b) => b.classList.remove("open"));
  btn?.classList.add("open");
}

railFocusClose.addEventListener("click", () => {
  clearThoughtFocus();
  railThinking("", false); // restore the live-feed look
});

function updateMeters(extraChars = 0) {
  const msgs = activeConvo()?.messages || [];
  const win = contextWindow();
  const sent = msgs.slice(-win);
  const chars = sent.reduce((n, m) => n + (m.content?.length || 0), 0) + extraChars;
  const tok = Math.round(chars / 4); // rough token estimate
  $("statTok").textContent = tok >= 1000 ? `${(tok / 1000).toFixed(1)}k` : String(tok);
  $("statMsgs").textContent = String(msgs.length);
  $("statWin").textContent = String(win);
  $("ctxMeterLabel").textContent = msgs.length ? `${sent.length}/${msgs.length} sent` : "idle";
  $("ctxBar").style.width = msgs.length ? `${Math.min(100, (sent.length / win) * 100)}%` : "0%";
}

// Landing (centered intro) shows whenever the active chat has no messages.
// The composer is always visible below — there is only one input.
function updateLandingView(focus = false) {
  const convo = activeConvo();
  const show = !convo || convo.messages.length === 0;
  if (show) {
    landingEl.classList.remove("leaving");
    landingEl.hidden = false;
    if (focus) inputEl.focus();
  } else {
    landingEl.hidden = true;
  }
}

function hideLanding() {
  if (landingEl.hidden) return;
  landingEl.classList.add("leaving");
  setTimeout(() => { landingEl.hidden = true; }, 380);
}

function focusActiveInput() {
  inputEl.focus();
}

function buildMessageEl(m) {
  const el = document.createElement("div");
  el.className = `msg ${m.role === "user" ? "user" : "bot"}${m.failed ? " failed" : ""}`;
  const label = m.role === "user" ? "you" : modelLabel(m.model);
  el.innerHTML = `
    <div class="msg-meta"><span class="who">${label}</span><span>${m.time || ""}</span></div>
    <div class="msg-content"></div>`;
  const body = el.querySelector(".msg-content");
  // bot replies render markdown; user text stays plain
  if (m.role === "user") body.textContent = m.content;
  else body.innerHTML = renderMarkdown(m.content);
  attachThoughts(el, m);
  return el;
}

// If a reply carries saved reasoning, offer a toggle that focuses it
// in the side rail — the chat column stays clean for the answer itself.
function attachThoughts(el, m) {
  if (m.role === "user" || !m.reasoning || !m.reasoning.trim()) return;
  const btn = document.createElement("button");
  btn.className = "thought-toggle mono";
  btn.textContent = "thoughts";
  btn.addEventListener("click", () => focusThoughts(m, btn));
  el.appendChild(btn);
}

function showTypingIndicator() {
  hideTypingIndicator();
  const el = document.createElement("div");
  el.className = "typing-indicator";
  el.id = "typingIndicator";
  el.innerHTML = `
    <div class="who">${modelLabel(currentModel())}</div>
    <div class="typing-dots"><span></span><span></span><span></span></div>`;
  messagesEl.appendChild(el);
  scrollToBottom();
}
function hideTypingIndicator() {
  document.getElementById("typingIndicator")?.remove();
}

function scrollToBottom() {
  messagesEl.scrollTop = messagesEl.scrollHeight;
}

// ------------------------------------------------------------
// 4. CONVERSATIONS
// ------------------------------------------------------------
function createConvo() {
  const convo = { id: Date.now().toString(36), title: "New transmission", messages: [] };
  convos.unshift(convo);
  activeConvoId = convo.id;
  openTab(convo.id);
  saveState();
  renderConvoList();
  renderTabs();
  return convo;
}

// ------------------------------------------------------------
// 4.5 TABS — each open chat is a tab in the strip above messages
// ------------------------------------------------------------
const tabsEl = $("tabs");

// Mouse wheels only send vertical deltas — translate them into horizontal
// scrolling so the tab strip works with any input device.
tabsEl.addEventListener("wheel", (e) => {
  if (tabsEl.scrollWidth <= tabsEl.clientWidth) return;
  const d = Math.abs(e.deltaX) > Math.abs(e.deltaY) ? e.deltaX : e.deltaY;
  if (!d) return;
  e.preventDefault();
  tabsEl.scrollLeft += d;
}, { passive: false });

function openTab(id) {
  if (!openTabs.includes(id)) openTabs.push(id);
}

function openConvo(id) {
  if (!convos.some((c) => c.id === id)) return;
  activeConvoId = id;
  openTab(id);
  saveState();
  renderTabs();
  renderConvoList();
  renderAllMessages();
  focusActiveInput();
}

function closeTab(id) {
  openTabs = openTabs.filter((t) => t !== id);
  if (activeConvoId === id) {
    // fall back to the neighbouring tab, or open a fresh chat
    if (openTabs.length) activeConvoId = openTabs[openTabs.length - 1];
    else { createConvo(); }
  }
  saveState();
  renderTabs();
  renderConvoList();
  renderAllMessages();
}

function renderTabs() {
  tabsEl.innerHTML = "";
  openTabs.forEach((id) => {
    const convo = convos.find((c) => c.id === id);
    if (!convo) return; // tab pointing at a deleted convo
    const tab = document.createElement("div");
    tab.className = "tab" + (id === activeConvoId ? " active" : "");
    tab.setAttribute("role", "tab");
    tab.innerHTML = `<span class="tab-title"></span><button class="tab-close" title="Close tab" aria-label="Close tab">✕</button>`;
    tab.querySelector(".tab-title").textContent = convo.title || "New transmission";
    tab.addEventListener("click", (e) => {
      if (e.target.closest(".tab-close")) return;
      if (id !== activeConvoId) openConvo(id);
    });
    tab.querySelector(".tab-close").addEventListener("click", (e) => {
      e.stopPropagation();
      closeTab(id);
    });
    tabsEl.appendChild(tab);
  });
  // drop stale ids so storage stays clean
  openTabs = openTabs.filter((id) => convos.some((c) => c.id === id));
  // keep the active chip in sight when the strip overflows
  tabsEl.querySelector(".tab.active")?.scrollIntoView({ behavior: "smooth", block: "nearest", inline: "nearest" });
}

function newChat() {
  const convo = activeConvo();
  if (convo && convo.messages.length === 0) return; // already empty
  createConvo();
  renderAllMessages();
  focusActiveInput();
}

// ------------------------------------------------------------
// 5. SENDING MESSAGES
// ------------------------------------------------------------
async function sendMessage(text) {
  if (isBusy || !text.trim()) return;
  isBusy = true;
  userStopped = false;
  setSendStopMode(true);

  let convo = activeConvo();
  if (!convo || convo.messages.length === 0) {
    convo = createConvo();
    messagesEl.innerHTML = "";
  }
  hideLanding();

  const userMsg = { role: "user", content: text.trim(), time: timeLabel() };
  convo.messages.push(userMsg);
  if (convo.title === "New transmission") {
    convo.title = text.trim().slice(0, 38) + (text.trim().length > 38 ? "…" : "");
  }
  saveState();
  renderConvoList();
  renderTabs(); // keep the tab title in sync once it gets its first message
  messagesEl.appendChild(buildMessageEl(userMsg));
  updateMeters();
  scrollToBottom();

  showTypingIndicator();

  const botMsg = { role: "assistant", content: "", model: currentModel(), time: timeLabel() };
  await streamReply(convo, botMsg);

  hideTypingIndicator();
  scrollToBottom();

  convo.messages.push(botMsg);
  saveState();
  updateMeters();
  isBusy = false;
  setSendStopMode(false);
  inputEl.focus();
}

// Streams a reply into a DOM node with a typewriter effect.
// Returns the content element once done.
async function streamReply(convo, botMsg) {
  const el = document.createElement("div");
  el.className = "msg bot";
  el.innerHTML = `
    <div class="msg-meta"><span class="who">${modelLabel(botMsg.model)}</span><span>${botMsg.time}</span></div>
    <div class="msg-content typing"></div>`;
  messagesEl.appendChild(el);
  hideTypingIndicator(); // the streaming row replaces the dots
  scrollToBottom();
  const contentEl = el.querySelector(".msg-content");

  if (apiEnabled()) {
    await streamFromApi(convo, contentEl, botMsg);
  } else {
    islandBusy("typing");
    await typeOut(contentEl, demoResponse(convo), 14, () => userStopped);
    islandSettle(userStopped ? "done" : undefined);
  }
  contentEl.classList.remove("typing");
  attachThoughts(el, botMsg); // the live message gets its thoughts toggle too
  return contentEl;
}

// Typewriter effect for local/demo responses; `stopped` lets the user cut it short
function typeOut(el, fullText, speed = 14, stopped) {
  return new Promise((resolve) => {
    let i = 0;
    const chunk = () => {
      if (stopped && stopped()) { el.textContent = fullText.slice(0, i) + "…"; return resolve(); }
      const step = 2 + Math.floor(Math.random() * 3);
      i = Math.min(fullText.length, i + step);
      el.textContent = fullText.slice(0, i);
      scrollToBottom();
      if (i < fullText.length) setTimeout(chunk, speed);
      else resolve();
    };
    chunk();
  });
}

// Streaming from an OpenAI-compatible endpoint
async function streamFromApi(convo, contentEl, botMsg) {
  islandBusy("connecting");
  let islandPhase = "connecting";
  const headers = { "Content-Type": "application/json" };
  if (settings.apiKey) headers["Authorization"] = `Bearer ${settings.apiKey}`;

  const payload = {
    model: settings.apiModel || "default",
    stream: true,
    messages: [
      { role: "system", content: "You are a helpful local assistant. Be concise and direct." },
      ...convo.messages.slice(-contextWindow()).map((m) => ({ role: m.role, content: m.content })),
    ],
  };

  // Reasoning models stream "thinking" tokens first — projected into the rail
  botMsg.reasoning = "";
  clearThoughtFocus(); // live thinking takes the rail back
  railThinking("", false);

  // ---- run telemetry (the numbers Ollama reports as eval_*/load_* stats) ----
  const t0 = performance.now();
  let tFirstTok = 0;   // when the first answer token landed (includes model load on cold starts)
  let usage = null;    // exact counts, when the endpoint reports them
  // prompt size, for the read-speed metric
  const promptTok = Math.round(
    convo.messages.slice(-contextWindow()).reduce((n, m) => n + (m.content?.length || 0), 0) / 4
  );
  const runTick = () => {
    const now = performance.now();
    const genSec = tFirstTok ? Math.max(0.05, (now - tFirstTok) / 1000) : 0;
    const toks = usage?.completion_tokens ?? Math.round(botMsg.content.length / 4);
    const tokStr = toks >= 1000 ? `${(toks / 1000).toFixed(1)}k tok` : `${toks} tok`;
    // the island mirrors the run: count + live generation speed
    islandTok.textContent = tFirstTok ? `${tokStr} · ${(toks / genSec).toFixed(0)} t/s` : tokStr;
    $("statTps").textContent = tFirstTok ? (toks / genSec).toFixed(1) : "…";
    $("statTtft").textContent = tFirstTok ? `${((tFirstTok - t0) / 1000).toFixed(1)}s` : "…";
    $("statTotal").textContent = `${((now - t0) / 1000).toFixed(1)}s`;
    // how fast it READ the prompt (up to first token) vs how fast it WRITES
    $("statPrompt").textContent = tFirstTok
      ? (promptTok / Math.max(0.1, (tFirstTok - t0) / 1000)).toFixed(0) : "…";
    // reasoning tokens burned on this turn
    $("statThoughts").textContent = botMsg.reasoning
      ? String(Math.round(botMsg.reasoning.length / 4)) : "0";
    // inverse of generation speed, when there are tokens to divide by
    $("statMstok").textContent = tFirstTok && toks > 0
      ? String(Math.round((genSec * 1000) / toks)) : "…";
  };

  const paint = () => {
    contentEl.innerHTML = renderMarkdown(botMsg.content);
    scrollToBottom();
  };

  // Throttled re-render while tokens stream in
  let renderQueued = false;
  const scheduleMdRender = () => {
    if (renderQueued) return;
    renderQueued = true;
    requestAnimationFrame(() => {
      renderQueued = false;
      paint();
    });
  };

  try {
    const controller = new AbortController();
    activeAbort = controller; // the stop button aborts this
    const timer = setTimeout(() => controller.abort(), 120000); // 2 min hard cap per reply
    const res = await fetch(settings.apiUrl, { method: "POST", headers, body: JSON.stringify(payload), signal: controller.signal });
    clearTimeout(timer);
    if (!res.ok) throw new Error(`HTTP ${res.status}`);

    const reader = res.body.getReader();
    const decoder = new TextDecoder();
    let buffer = "";

    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      buffer += decoder.decode(value, { stream: true });

      const lines = buffer.split("\n");
      buffer = lines.pop();
      for (const line of lines) {
        const trimmed = line.trim();
        if (!trimmed.startsWith("data:")) continue;
        const data = trimmed.slice(5).trim();
        if (data === "[DONE]") continue;
        try {
          const json = JSON.parse(data);
          // exact token counts if the server reports them (Ollama does)
          if (json.usage?.completion_tokens) usage = json.usage;
          const choice = json.choices?.[0];
          const delta = choice?.delta?.content ?? choice?.message?.content ?? "";
          const think = choice?.delta?.reasoning ?? "";
          if (delta) {
            if (!tFirstTok) tFirstTok = performance.now();
            botMsg.content += delta;
            if (islandPhase !== "streaming") { islandPhase = "streaming"; islandBusy("streaming"); railThinking(undefined, false); }
            updateMeters(botMsg.content.length);
            runTick();
            scheduleMdRender();
          } else if (think) {
            // reasoning models think before answering — the rail shows their thoughts live
            if (islandPhase === "connecting") { islandPhase = "thinking"; islandBusy("thinking"); }
            botMsg.reasoning += think;
            railThinking(botMsg.reasoning, true);
            scheduleMdRender();
          }
        } catch { /* ignore partial JSON */ }
      }
    }
    if (!botMsg.content) throw new Error("empty response");
    paint(); // final pass
    runTick(); // freeze the final numbers
    refreshRuntimeStats(); // the model is warm now — refresh memory/keep-alive
    islandSettle("done");
  } catch (err) {
    contentEl.classList.remove("typing");
    if (userStopped) {
      // stopped on purpose — keep whatever streamed in, no failure styling
      if (!botMsg.content) botMsg.content = "*(stopped)*";
      paint();
      islandSettle("done");
      activeAbort = null;
      return;
    }
    contentEl.parentElement.classList.add("failed");
    for (const id of ["statTps", "statTtft", "statTotal", "statPrompt", "statThoughts", "statMstok"]) $(id).textContent = "–";
    const reason = err.name === "AbortError" ? "timed out after 2 minutes" : err.message;
    botMsg.content = `Connection failed: ${reason}\n\nCheck the endpoint in Settings, or clear the URL to return to demo mode.`;
    contentEl.textContent = botMsg.content;
    scrollToBottom();
    islandSettle("failed");
  } finally {
    activeAbort = null;
  }
}

// ------------------------------------------------------------
// 6. DEMO MODE RESPONSES
// ------------------------------------------------------------
const DEMO_REPLIES = [
  "This is a demo reply — Relay is running without a connected model, so responses are pre-written.\n\nOpen Settings and auto-detect a local server (Ollama on port 11434, LM Studio on 1234) to chat with a real model.",
  "No model is connected, so I'm simulating replies with canned text.\n\nRun `ollama serve` or start the LM Studio server, then use Settings → Auto-detect to connect in one click.",
  "While I wait: greedy decoding should be bit-reproducible, but small numerical differences can still change generations between runs.\n\nTo get real answers, connect a model in Settings — Ollama and LM Studio are detected automatically.",
  "Demo mode: these words are hand-written, not generated. Point Relay at any OpenAI-compatible endpoint in Settings and I'll stream genuine responses instead.",
  "I'm an offline simulation at the moment. Connect Ollama, LM Studio, or any OpenAI-compatible API in Settings, and this conversation gets a real mind behind it.",
];

function demoResponse(convo) {
  const last = convo.messages[convo.messages.length - 2]?.content?.toLowerCase() || "";
  if (/hello|hi |hey|greet/.test(last)) {
    return "Hello. I'm currently running in demo mode with pre-written replies. Connect a local model in Settings — Ollama and LM Studio are detected automatically — and I'll respond for real.";
  }
  if (/black hole/.test(last)) {
    return "A black hole is a region where gravity is so intense that nothing — not even light — can escape once it crosses the event horizon. They form when massive stars collapse at the end of their lives. Supermassive black holes anchor the centers of most galaxies, including ours: Sagittarius A* at the heart of the Milky Way.\n\nThis is a demo reply — connect a model in Settings for genuine answers.";
  }
  if (/poem/.test(last)) {
    return "A poem would be a demo verse, and demo verses are canned.\n\nConnect a model in Settings for anything genuine.";
  }
  return DEMO_REPLIES[Math.floor(Math.random() * DEMO_REPLIES.length)];
}

// ------------------------------------------------------------
// 6.5 AUTO-DISCOVERY (Ollama & LM Studio)
// ------------------------------------------------------------
const DISCOVERY_TARGETS = [
  {
    name: "Ollama",
    probeUrl: "http://localhost:11434/api/tags",
    chatUrl: "http://localhost:11434/v1/chat/completions",
    extract: (json) => json.models?.[0]?.name || "",
    list: (json) => (json.models || []).map((m) => m.name),
    // Ollama reports quantization, param count and on-disk size per model
    meta: (json) => {
      const out = {};
      for (const m of json.models || []) {
        out[m.name] = {
          quant: m.details?.quantization_level || "",
          params: m.details?.parameter_size || "",
          bytes: m.size || 0,
        };
      }
      return out;
    },
  },
  {
    name: "LM Studio",
    probeUrl: "http://localhost:1234/v1/models",
    chatUrl: "http://localhost:1234/v1/chat/completions",
    extract: (json) => json.data?.[0]?.id || "",
    list: (json) => (json.data || []).map((m) => m.id),
  },
];

// name -> { quant, params, bytes }, filled by discovery
const modelMeta = {};

function mergeModelMeta(meta) {
  if (!meta) return;
  Object.assign(modelMeta, meta);
}

// "2.5 GB" style human size
function humanBytes(n) {
  if (!n) return "";
  if (n >= 1e9) return `${(n / 1e9).toFixed(1)} GB`;
  return `${Math.round(n / 1e6)} MB`;
}

// "q4_K_M · 2.5 GB" for the picker; empty when we know nothing
function modelMetaLabel(name) {
  const m = modelMeta[name];
  if (!m) return "";
  return [m.quant, humanBytes(m.bytes)].filter(Boolean).join(" · ");
}

// Probe one server; returns { name, model, models, chatUrl } or null.
async function probeServer(target) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 1800);
  try {
    const res = await fetch(target.probeUrl, { signal: controller.signal });
    if (!res.ok) return null;
    const json = await res.json();
    return {
      name: target.name,
      model: target.extract(json) || "(default)",
      models: target.list(json) || [],
      chatUrl: target.chatUrl,
      meta: target.meta ? target.meta(json) : null,
    };
  } catch {
    return null; // not running / CORS blocked / timeout
  } finally {
    clearTimeout(timer);
  }
}

async function discoverServers() {
  const results = await Promise.all(DISCOVERY_TARGETS.map(probeServer));
  return results.filter(Boolean);
}

function applyDiscovered(found) {
  settings.apiUrl = found.chatUrl;
  settings.apiModel = found.model;
  settings.provider = found.name;
  settings.availableModels = found.models || [];
  mergeModelMeta(found.meta);
  saveState();
  updateStatusUI();
  populateModelOptions(settings.availableModels);
  refreshRuntimeStats();
}

// Fill the rail's model menu with every model the server offers
// (plus the Settings datalist, which shares the same list)
function populateModelOptions(models) {
  const list = (models && models.length) ? models.slice() : [];
  // keep the active model in the list even if the server list changed under us
  if (settings.apiModel && !list.includes(settings.apiModel)) list.unshift(settings.apiModel);

  const dl = $("modelOptions");
  if (dl) dl.innerHTML = list.map((m) => `<option value="${m}">${m}</option>`).join("");

  if (!railModelMenu) return;

  const all = ["__demo", ...list];
  const current = settings.apiModel || "__demo";
  railModelMenu.innerHTML = all
    .map((v) => {
      const label = v === "__demo" ? "demo" : v;
      const meta = v === "__demo" ? "" : modelMetaLabel(v);
      return `<button class="model-option${v === current ? " active" : ""}" role="option" data-model="${v}">` +
        `<span class="model-opt-name">${label}</span>` +
        (meta ? `<span class="model-opt-sub">${meta}</span>` : "") +
        `</button>`;
    })
    .join("");
  railModelLabel.textContent = current === "__demo" ? "demo" : current;
}

// ------------------------------------------------------------
// 6.6 RUNTIME STATS — Ollama's /api/ps: loaded model, memory, keep-alive
// ------------------------------------------------------------
async function refreshRuntimeStats() {
  const block = $("railRuntime");
  const base = (settings.apiUrl || "").replace(/\/v1\/.*$/, "");
  if (!base || base === settings.apiUrl) { block.hidden = true; return; } // not an Ollama-style endpoint
  try {
    const res = await fetch(`${base}/api/ps`);
    if (!res.ok) throw new Error();
    const json = await res.json();
    const models = json.models || [];
    if (!models.length) {
      block.hidden = false;
      $("railRuntimeSub").textContent = "nothing loaded — the next reply pays the load cost";
      return;
    }
    // the name lives in the picker above; this line is just footprint + keep-alive
    const m = models[0];
    const extra = models.length > 1 ? ` · +${models.length - 1} more loaded` : "";
    let sub = humanBytes(m.size);
    if (m.expires_at) {
      const mins = Math.max(0, Math.round((new Date(m.expires_at) - Date.now()) / 60000));
      sub += mins > 0 ? ` · unloads in ${mins}m` : " · unloading…";
    }
    $("railRuntimeSub").textContent = sub + extra;
    block.hidden = false;
  } catch {
    block.hidden = true; // LM Studio & friends don't speak /api/ps
  }
}
setInterval(refreshRuntimeStats, 20000);

// Refresh the model list from whatever local servers are running.
// Silent: no UI feedback beyond the dropdown filling in.
async function refreshModelList() {
  const found = await discoverServers();
  if (!found.length) return;
  // prefer the server that's already configured; otherwise the first one up
  const target = found.find((f) => f.name === settings.provider) || found[0];
  settings.availableModels = target.models;
  if (!settings.apiUrl || settings.provider === target.name) {
    settings.apiUrl = target.chatUrl;
    settings.provider = target.name;
  }
  if (!settings.apiModel && target.model) settings.apiModel = target.model;
  mergeModelMeta(target.meta);
  saveState();
  populateModelOptions(settings.availableModels);
  updateStatusUI();
  refreshRuntimeStats();
}

// "Auto-detect" button in Settings
const autoDetectBtn = $("autoDetectBtn");
const detectStatus = $("detectStatus");

autoDetectBtn.addEventListener("click", async () => {
  autoDetectBtn.disabled = true;
  autoDetectBtn.classList.add("scanning");
  detectStatus.hidden = false;
  detectStatus.textContent = "Scanning for local servers…";

  const found = await discoverServers();

  autoDetectBtn.disabled = false;
  autoDetectBtn.classList.remove("scanning");

  if (found.length === 0) {
    detectStatus.innerHTML =
      `<span class="miss">No servers found.</span><br/>` +
      `Make sure Ollama (<code>ollama serve</code>, port 11434) or LM Studio ` +
      `(Server tab, port 1234) is running, then try again.`;
    return;
  }

  // Show every result, apply the first one
  detectStatus.innerHTML = found
    .map((f) => `<span class="ok">${f.name} detected</span> — ${f.model}`)
    .join("<br/>") +
    (DISCOVERY_TARGETS.length > found.length
      ? `<br/><span class="miss">${DISCOVERY_TARGETS.filter((t) => !found.some((f) => f.name === t.name)).map((t) => t.name).join(", ")} — not running</span>`
      : "");

  applyDiscovered(found[0]);
  populateModelOptions(found[0].models);
  $("apiUrl").value = settings.apiUrl;
  $("apiModel").value = settings.apiModel;
});

// Silent background scan on page load — auto-connects if nothing is configured yet
(async function silentDiscovery() {
  if (apiEnabled()) return; // user already configured something
  const found = await discoverServers();
  if (found.length > 0) {
    applyDiscovered(found[0]);
  }
})();

// ------------------------------------------------------------
// 7. UI WIRING
// ------------------------------------------------------------
function updateModelUI() {
  // model shown in the header picker; nothing else to sync
}

function updateStatusUI() {
  const online = apiEnabled();
  $("modeHint").textContent = online ? `connected · ${settings.provider || "endpoint"}` : "demo";
  $("headerDot")?.classList.toggle("live", online);
}

// Input: auto-resize + Enter to send
function autoGrow(el) {
  el.style.height = "auto";
  el.style.height = Math.min(el.scrollHeight, 160) + "px";
}
inputEl.addEventListener("input", () => autoGrow(inputEl));
inputEl.addEventListener("keydown", (e) => {
  if (e.key === "Enter" && !e.shiftKey) {
    e.preventDefault();
    doSend();
  }
});
sendBtn.addEventListener("click", () => {
  if (isBusy) stopGeneration(); // the button is a stop control mid-reply
  else doSend();
});

function doSend() {
  const text = inputEl.value;
  if (!text.trim()) return;
  inputEl.value = "";
  inputEl.style.height = "auto";
  sendMessage(text);
}

// Suggestions
document.querySelectorAll(".suggestion").forEach((btn) => {
  btn.addEventListener("click", () => {
    inputEl.value = btn.textContent.replace(/^\s*\d+/, "").trim();
    doSend();
  });
});

// New chat + history menu
// tab "+" always opens a fresh tab, even when the current one is empty
$("tabNewBtn").addEventListener("click", () => {
  createConvo();
  renderAllMessages();
  focusActiveInput();
});

const historyPicker = $("historyPicker");
const historyBtn = $("historyBtn");
const historyMenu = $("historyMenu");
function closeHistoryMenu() {
  historyMenu.hidden = true;
  historyPicker.classList.remove("open");
  historyBtn.setAttribute("aria-expanded", "false");
}
historyBtn.addEventListener("click", () => {
  if (!historyMenu.hidden) return closeHistoryMenu();
  renderConvoList(); // rebuild with fresh active state each time it opens
  historyMenu.hidden = false;
  historyPicker.classList.add("open");
  historyBtn.setAttribute("aria-expanded", "true");
});
// Rail model picker: click the model name to switch models
function closeModelMenu() {
  if (!railModelMenu) return;
  railModelMenu.hidden = true;
  railModelPicker.classList.remove("open");
  railModelBtn.setAttribute("aria-expanded", "false");
}

railModelBtn?.addEventListener("click", () => {
  if (!railModelMenu.hidden) return closeModelMenu();
  populateModelOptions(settings.availableModels); // fresh list + active state each open
  railModelMenu.hidden = false;
  railModelPicker.classList.add("open");
  railModelBtn.setAttribute("aria-expanded", "true");
});

document.addEventListener("click", (e) => {
  if (railModelPicker && !railModelPicker.contains(e.target)) closeModelMenu();
  if (!historyPicker.contains(e.target)) closeHistoryMenu();
});
document.addEventListener("keydown", (e) => {
  if (e.key === "Escape") { closeModelMenu(); closeHistoryMenu(); }
});

railModelMenu?.addEventListener("click", async (e) => {
  const btn = e.target.closest(".model-option");
  if (!btn) return;
  const value = btn.dataset.model;
  closeModelMenu();

  if (value === "__demo") {
    settings.apiUrl = "";
    settings.apiModel = "";
  } else {
    settings.apiModel = value;
    // if no endpoint is configured, find which local server hosts this model
    if (!apiEnabled()) {
      const found = await discoverServers();
      const host = found.find((f) => f.models.includes(value)) || found[0];
      if (host) {
        settings.apiUrl = host.chatUrl;
        settings.provider = host.name;
        settings.availableModels = host.models;
      }
    }
  }
  saveState();
  populateModelOptions(settings.availableModels);
  updateModelUI();
  updateStatusUI();
});

// Settings modal
const modal = $("settingsModal");
$("settingsBtn").addEventListener("click", () => {
  $("apiUrl").value = settings.apiUrl || "";
  $("apiKey").value = settings.apiKey || "";
  $("apiModel").value = settings.apiModel || "";
  $("ctxLen").value = contextWindow();
  populateModelOptions(settings.availableModels);
  modal.hidden = false;
  refreshModelList();
  $("apiUrl").focus();
});
$("settingsCancel").addEventListener("click", () => (modal.hidden = true));
modal.addEventListener("click", (e) => { if (e.target === modal) modal.hidden = true; });
document.addEventListener("keydown", (e) => { if (e.key === "Escape") modal.hidden = true; });

$("settingsSave").addEventListener("click", () => {
  settings.apiUrl = $("apiUrl").value.trim();
  settings.apiKey = $("apiKey").value.trim();
  settings.apiModel = $("apiModel").value.trim();
  settings.ctxLen = Math.min(200, Math.max(2, parseInt($("ctxLen").value, 10) || 20));
  saveState();
  updateStatusUI();
  updateMeters();
  modal.hidden = true;
});

// ------------------------------------------------------------
// 8. INIT
// ------------------------------------------------------------
(function init() {
  let savedTheme = "light";
  try { savedTheme = localStorage.getItem("relay-theme") || "light"; } catch {}
  applyTheme(savedTheme);
  if (settings.availableModels && settings.availableModels.length) populateModelOptions(settings.availableModels);
  refreshModelList(); // keep the dropdown in sync with live Ollama/LM Studio models
  updateModelUI();
  updateStatusUI();

  // restore tabs; open the first chat if there are none
  openTabs = openTabs.filter((id) => convos.some((c) => c.id === id));
  // sweep empty drafts — only sessions with real messages survive
  const keepId = openTabs[openTabs.length - 1] ?? null;
  convos = convos.filter((c) => c.messages.length > 0 || c.id === keepId);
  if (!openTabs.length && convos.length) openTabs = [convos[0].id];
  if (convos.length === 0) createConvo();
  activeConvoId = openTabs[openTabs.length - 1] ?? convos[0]?.id ?? null;
  renderTabs();
  renderConvoList();
  renderAllMessages();
  focusActiveInput();
})();