"use strict";

const canvas = document.querySelector("#game");
const ctx = canvas.getContext("2d", { alpha: false });
const status = document.querySelector("#status");
const audioButton = document.querySelector("#enable-audio");
const blockedLoops = new Map();
const uiSounds = ["option", "select", "dial-move", "dial-click", "crank-tick", "pickup"];
const decodedSounds = new Map();
let uiAudio;
const images = new Map();
const sounds = new Set();
const colors = ["#171713", "#f3efe3"];
const lineHeight = 20;
let color = 0, mode = 0, width = 1, clips = false, measuring = 0;
let crank = 0, offsetX = 0, offsetY = 0;
let sendButton, pauseGame, resumeGame, lastFrame = 0;
let suspended = document.hidden;

ctx.font = "16px system-ui, sans-serif";
ctx.textBaseline = "top";

function plain(text) { return String(text).replace(/\*([^*]+)\*/g, "$1").replace(/_([^_]+)_/g, "$1"); }
function lines(text) { return String(text).split("\n"); }
function measure(text) { return Math.ceil(ctx.measureText(plain(text)).width); }
function wrap(text, maxWidth) {
  return lines(text).flatMap(paragraph => {
    const result = [];
    let line = "";
    for (const word of paragraph.trim().split(/\s+/)) {
      const next = line ? line + " " + word : word;
      if (line && measure(next) > maxWidth) { result.push(line); line = word; }
      else line = next;
    }
    result.push(line);
    return result;
  });
}
function drawText(text, x, y, align) {
  if (measuring) return;
  ctx.fillStyle = colors[mode === 1 ? 1 : 0];
  for (const line of lines(text)) {
    const shift = align === 1 ? measure(line) / 2 : align === 2 ? measure(line) : 0;
    ctx.fillText(plain(line), x - shift, y);
    y += lineHeight;
  }
}
function stroke() {
  ctx.strokeStyle = colors[color];
  ctx.lineWidth = width;
  ctx.stroke();
}
function report(error) {
  console.error(error);
  status.textContent = "The game stopped: " + (error.message || String(error));
}

function retryAudio() {
  if (suspended) return;
  if (uiAudio && uiAudio.state !== "running") uiAudio.resume().catch(() => {});
  for (const retry of [...blockedLoops.values()]) retry();
}
document.addEventListener("click", retryAudio, true);
document.addEventListener("keydown", retryAudio, true);
document.addEventListener("pointerup", retryAudio, true);

async function preloadUiSounds() {
  const AudioContext = window.AudioContext || window.webkitAudioContext;
  if (!AudioContext) return;
  try { uiAudio = new AudioContext({ latencyHint: "interactive" }); }
  catch { return; }

  await Promise.all(uiSounds.map(async name => {
    const path = "assets/" + name;
    if (!sounds.has(path)) return;
    try {
      const response = await fetchFile(path + ".wav");
      const buffer = await uiAudio.decodeAudioData(await response.arrayBuffer());
      decodedSounds.set(path, buffer);
    } catch {
      // Use the normal audio player for any clip that cannot be decoded.
    }
  }));
}

function makeUiPlayer(buffer) {
  const gain = uiAudio.createGain();
  gain.connect(uiAudio.destination);
  let source;
  function stop() {
    if (!source) return;
    source.onended = null;
    source.stop();
    source.disconnect();
    source = undefined;
  }
  return {
    play(count) {
      stop();
      const next = uiAudio.createBufferSource();
      next.buffer = buffer;
      next.loop = count === 0;
      next.connect(gain);
      next.onended = () => {
        next.disconnect();
        if (source === next) source = undefined;
      };
      source = next;
      next.start();
    },
    stop,
    isPlaying: () => source !== undefined && uiAudio.state === "running",
    setVolume(volume) { gain.gain.value = volume; },
    getLength: () => buffer.duration
  };
}

window.mtmHost = {
  now: () => Math.floor(performance.now()),
  date() {
    const d = new Date();
    return { year: d.getFullYear(), month: d.getMonth() + 1, day: d.getDate(), timestamp: d.getTime() };
  },
  readCrank() { const change = crank; crank = 0; return change; },
  setOffset(x, y) { offsetX = x; offsetY = y; },
  beginFrame() {
    this.unclip();
    ctx.setTransform(1, 0, 0, 1, 0, 0);
    this.clear();
    ctx.translate(offsetX, offsetY);
  },
  clear() { ctx.fillStyle = colors[1]; ctx.fillRect(-8, -8, 416, 256); },
  setColor(c) { color = c; },
  setMode(m) { mode = m; },
  setLineWidth(w) { width = w; },
  rect(x, y, w, h, fill) {
    if (fill) { ctx.fillStyle = colors[color]; ctx.fillRect(x, y, w, h); }
    else { ctx.strokeStyle = colors[color]; ctx.lineWidth = width; ctx.strokeRect(x, y, w, h); }
  },
  line(x, y, x2, y2) {
    ctx.beginPath(); ctx.moveTo(x, y); ctx.lineTo(x2, y2); stroke();
  },
  circle(x, y, radius, fill) {
    ctx.beginPath(); ctx.arc(x, y, radius, 0, 2 * Math.PI);
    if (fill) { ctx.fillStyle = colors[color]; ctx.fill(); } else stroke();
  },
  clip(x, y, w, h) {
    this.unclip();
    ctx.save(); clips = true; ctx.beginPath(); ctx.rect(x, y, w, h); ctx.clip();
  },
  unclip() { if (clips) { ctx.restore(); clips = false; } },
  pushMeasure() { measuring++; },
  popMeasure() { measuring--; },
  textWidth: text => Math.max(...lines(text).map(measure)),
  textHeight: text => lines(text).length * lineHeight,
  text: drawText,
  wrapped(text, x, y, w, h, draw) {
    const rows = wrap(text, w);
    if (draw) {
      rows.slice(0, Math.floor(h / lineHeight)).forEach((row, index) => drawText(row, x, y + index * lineHeight, 0));
      return rows.length * lineHeight;
    }
    return Math.max(...rows.map(measure));
  },
  hasImage: path => images.has(path),
  drawImage(path, x, y) {
    const image = images.get(path);
    if (image?.complete && image.naturalWidth) ctx.drawImage(image, x, y);
  },
  hasSound: path => sounds.has(path),
  newSound(path) {
    if (!sounds.has(path)) return undefined;
    if (decodedSounds.has(path)) return makeUiPlayer(decodedSounds.get(path));
    const audio = new Audio(path + ".wav");
    audio.preload = "auto";
    let playback = 0;
    function attempt(id) {
      audio.play().then(() => {
        if (id !== playback) return;
        blockedLoops.delete(audio);
        audioButton.hidden = blockedLoops.size === 0;
      }).catch(error => {
        if (id === playback && audio.loop && error.name === "NotAllowedError") {
          blockedLoops.set(audio, () => attempt(id));
          audioButton.hidden = false;
        }
      });
    }
    return {
      play(count) {
        audio.currentTime = 0;
        audio.loop = count === 0;
        attempt(++playback);
      },
      stop() {
        playback++;
        blockedLoops.delete(audio);
        audioButton.hidden = blockedLoops.size === 0;
        audio.pause();
        audio.currentTime = 0;
      },
      isPlaying: () => !audio.paused && !audio.ended,
      setVolume(volume) { audio.volume = volume; },
      getLength: () => Number.isFinite(audio.duration) ? audio.duration : 0
    };
  },
  newRecord: () => Object.create(null),
  isRecord: value => value !== null && typeof value === "object",
  keys: Object.keys,
  save(name, value) {
    try { localStorage.setItem("mtm:" + name, JSON.stringify(value)); return true; }
    catch { return false; }
  },
  loadSave(name) {
    try { return JSON.parse(localStorage.getItem("mtm:" + name)) ?? undefined; }
    catch { return undefined; }
  },
  start(update, input, pause, resume) {
    sendButton = input;
    pauseGame = pause;
    resumeGame = resume;
    if (suspended) pause();
    const frame = now => {
      try {
        if (!suspended && now - lastFrame >= 32) { update(); lastFrame = now; }
        requestAnimationFrame(frame);
      } catch (error) { report(error); }
    };
    requestAnimationFrame(frame);
  }
};

function syncPause() {
  const next = document.hidden || document.querySelector("#play").hidden;
  if (next === suspended) return;
  suspended = next;
  if (next) pauseGame?.(); else resumeGame?.();
}

function press(key) {
  if (!suspended && sendButton) {
    try { sendButton(key); } catch (error) { report(error); }
  }
}
document.addEventListener("visibilitychange", syncPause);
document.querySelectorAll("[data-key]").forEach(button => button.addEventListener("click", () => press(button.dataset.key)));
const wheel = document.querySelector("#crank-wheel");
const ring = wheel.querySelector(".crank-ring");
let pointerId = null, lastAngle = null, wheelAngle = 0;
function rotateCrank(degrees) {
  if (suspended) return;
  crank += degrees;
  wheelAngle = (wheelAngle + degrees) % 360;
  ring.style.transform = "rotate(" + wheelAngle + "deg)";
}
function pointerAngle(event) {
  const bounds = wheel.getBoundingClientRect();
  const dx = event.clientX - bounds.left - bounds.width / 2;
  const dy = event.clientY - bounds.top - bounds.height / 2;
  return Math.hypot(dx, dy) < bounds.width * 0.2 ? null : Math.atan2(dy, dx) * 180 / Math.PI;
}
wheel.addEventListener("pointerdown", event => {
  if (pointerId !== null || event.button !== 0) return;
  lastAngle = pointerAngle(event);
  if (lastAngle === null) return;
  pointerId = event.pointerId;
  wheel.setPointerCapture(pointerId);
  wheel.setAttribute("data-turning", "");
});
wheel.addEventListener("pointermove", event => {
  if (event.pointerId !== pointerId) return;
  const angle = pointerAngle(event);
  if (angle !== null && lastAngle !== null) rotateCrank((angle - lastAngle + 540) % 360 - 180);
  lastAngle = angle;
});
for (const type of ["pointerup", "pointercancel", "lostpointercapture"]) {
  wheel.addEventListener(type, event => {
    if (event.pointerId !== pointerId) return;
    pointerId = lastAngle = null;
    wheel.removeAttribute("data-turning");
  });
}
wheel.addEventListener("keydown", event => {
  if (event.key !== "ArrowLeft" && event.key !== "ArrowRight") return;
  event.preventDefault();
  event.stopPropagation();
  rotateCrank(event.key === "ArrowRight" ? 36 : -36);
});
document.addEventListener("keydown", event => {
  if (suspended || event.target.closest("input, textarea, select")) return;
  const key = { ArrowUp: "up", ArrowDown: "down", ArrowLeft: "left", ArrowRight: "right",
    a: "a", b: "b", Enter: "a", Escape: "b" }[event.key];
  if (key && !(event.key === "Enter" && event.target.closest("button, a"))) {
    event.preventDefault();
    if (!event.repeat) press(key);
  }
  if (event.key === "[" || event.key === "]") { event.preventDefault(); rotateCrank(event.key === "]" ? 36 : -36); }
});

async function fetchFile(path) {
  const response = await fetch(path, { cache: "no-cache" });
  if (!response.ok) throw new Error("Could not load " + path);
  return response;
}
async function boot() {
  const [manifest, compat, game] = await Promise.all([
    fetchFile("web/assets.json").then(r => r.json()),
    fetchFile("web/compat.lua").then(r => r.text()),
    fetchFile("main.lua").then(r => r.text())
  ]);
  for (const filename of manifest) {
    if (filename.endsWith(".png")) {
      const path = "assets/" + filename.slice(0, -4);
      const image = new Image();
      image.src = path + ".png";
      images.set(path, image);
    } else if (filename.endsWith(".wav")) sounds.add("assets/" + filename.slice(0, -4));
  }
  await preloadUiSounds();
  fengari.load(compat + "\n" + game.replace(/^import\s+"[^"]+"\s*$/gm, "") + "\nmtmStart()", "Minutes to Midnight")();
  status.textContent = "";
}

const feedbackEndpoint = "https://minutes-to-midnight-playtest-feedback.fangrock.chatgpt.site/feedback";
const feedbackStatus = document.querySelector("#feedback-status");
const feedbackList = document.querySelector("#feedback-list");
const feedbackForm = document.querySelector("#feedback-form");
const loadEarlier = document.querySelector("#earlier-feedback");
let feedbackCursor = null;
let feedbackRequest = 0;

function renderFeedback(entry) {
  const article = document.createElement("article");
  const heading = document.createElement("strong");
  heading.textContent = entry.name;
  const body = document.createElement("p");
  body.textContent = entry.message;
  article.append(heading, body);
  return article;
}

async function readFeedback(cursor = null) {
  const request = ++feedbackRequest;
  feedbackStatus.textContent = "Loading public feedback…";
  loadEarlier.disabled = true;
  try {
    const url = new URL(feedbackEndpoint);
    if (cursor !== null) url.searchParams.set("before", cursor);
    const response = await fetch(url);
    if (!response.ok) throw new Error("Could not load feedback.");
    const data = await response.json();
    if (request !== feedbackRequest) return;
    const entries = data.entries.map(renderFeedback);
    if (cursor === null) feedbackList.replaceChildren(...entries);
    else feedbackList.append(...entries);
    feedbackCursor = data.next;
    loadEarlier.hidden = feedbackCursor === null;
    feedbackStatus.textContent = feedbackList.childElementCount ? "" : "No playtest feedback yet.";
  } catch {
    if (request === feedbackRequest) feedbackStatus.textContent = "Could not load feedback. Try refreshing.";
  } finally {
    if (request === feedbackRequest) loadEarlier.disabled = false;
  }
}

document.querySelector("#refresh-feedback").addEventListener("click", () => readFeedback());
loadEarlier.addEventListener("click", () => {
  if (feedbackCursor !== null) readFeedback(feedbackCursor);
});
feedbackForm.addEventListener("submit", async event => {
  event.preventDefault();
  const data = new FormData(feedbackForm);
  const name = data.get("name").trim(), feedback = data.get("feedback").trim();
  if (!name || !feedback) { feedbackStatus.textContent = "Enter your name and feedback first."; return; }
  const submit = feedbackForm.querySelector("button[type=submit]");
  submit.disabled = true;
  feedbackRequest++;
  feedbackStatus.textContent = "Posting feedback…";
  try {
    const response = await fetch(feedbackEndpoint, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ name, feedback, website: data.get("website") })
    });
    const result = await response.json();
    if (!response.ok) throw new Error(result.error || "Could not post feedback. Try again.");
    feedbackForm.elements.feedback.value = "";
    await readFeedback();
    feedbackStatus.textContent = "Your feedback was posted publicly.";
  } catch (error) {
    feedbackStatus.textContent = error.message || "Could not post feedback. Try again.";
  } finally {
    submit.disabled = false;
  }
});
for (const id of ["play", "feedback"]) {
  document.querySelector("#" + id + "-tab").addEventListener("click", () => {
    for (const panel of ["play", "feedback"]) {
      document.querySelector("#" + panel).hidden = panel !== id;
      document.querySelector("#" + panel + "-tab").setAttribute("aria-pressed", String(panel === id));
    }
    syncPause();
    if (id === "feedback") readFeedback();
  });
}
boot().catch(report);
