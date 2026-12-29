"use strict";

const canvas = document.querySelector("#game");
const ctx = canvas.getContext("2d", { alpha: false });
const status = document.querySelector("#status");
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
    const audio = new Audio(path + ".wav");
    audio.preload = "auto";
    return {
      play(count) { audio.currentTime = 0; audio.loop = count === 0; audio.play().catch(() => {}); },
      stop() { audio.pause(); audio.currentTime = 0; },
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
document.querySelectorAll("[data-turn]").forEach(button => {
  const turn = () => { if (!suspended) crank += Number(button.dataset.turn); };
  let held;
  const release = () => { clearInterval(held); held = undefined; };
  button.addEventListener("pointerdown", event => {
    button.setPointerCapture(event.pointerId);
    release();
    turn();
    held = setInterval(turn, 135);
  });
  for (const event of ["pointerup", "pointercancel", "lostpointercapture"]) button.addEventListener(event, release);
  button.addEventListener("click", event => { if (event.detail === 0) turn(); });
});
document.addEventListener("keydown", event => {
  if (suspended || event.target.closest("input, textarea, button, a")) return;
  const key = { ArrowUp: "up", ArrowDown: "down", ArrowLeft: "left", ArrowRight: "right",
    a: "a", b: "b", Enter: "a", Escape: "b" }[event.key];
  if (key) { event.preventDefault(); if (!event.repeat) press(key); }
  if (event.key === "[" || event.key === "]") { event.preventDefault(); crank += event.key === "]" ? 36 : -36; }
});
canvas.addEventListener("wheel", event => { event.preventDefault(); crank += Math.sign(event.deltaY) * 36; }, { passive: false });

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
  fengari.load(compat + "\n" + game.replace(/^import\s+"[^"]+"\s*$/gm, "") + "\nmtmStart()", "Minutes to Midnight")();
  status.textContent = "";
}

const repo = "https://github.com/wolfpunk25/Minutes-To-Midnight";
const feedbackStatus = document.querySelector("#feedback-status");
const feedbackList = document.querySelector("#feedback-list");
async function refreshFeedback() {
  feedbackStatus.textContent = "Loading public feedback…";
  try {
    const response = await fetch("https://api.github.com/repos/wolfpunk25/Minutes-To-Midnight/issues?state=all&per_page=100");
    if (!response.ok) throw new Error("GitHub request failed");
    const issues = (await response.json()).filter(issue => !issue.pull_request && issue.title.startsWith("[Playtest] "));
    feedbackList.replaceChildren(...issues.map(issue => {
      const article = document.createElement("article");
      const heading = document.createElement("a");
      heading.href = repo + "/issues/" + Number(issue.number);
      heading.textContent = issue.title.slice(11);
      const body = document.createElement("p");
      body.textContent = issue.body || "";
      article.append(heading, body);
      return article;
    }));
    feedbackStatus.textContent = issues.length ? "" : "No playtest feedback yet.";
  } catch { feedbackStatus.textContent = "Feedback is unavailable here right now. You can read it on GitHub."; }
}
document.querySelector("#refresh-feedback").addEventListener("click", refreshFeedback);
document.querySelector("#feedback-form").addEventListener("submit", event => {
  event.preventDefault();
  const data = new FormData(event.currentTarget);
  const name = data.get("name").trim(), feedback = data.get("feedback").trim();
  if (!name || !feedback) { feedbackStatus.textContent = "Enter your name and feedback first."; return; }
  const params = new URLSearchParams({ title: "[Playtest] " + name, body: feedback });
  window.open(repo + "/issues/new?" + params, "_blank", "noopener,noreferrer");
  feedbackStatus.textContent = "Review and post your feedback in the new GitHub tab, then come back and tap Refresh feedback.";
});
for (const id of ["play", "feedback"]) {
  document.querySelector("#" + id + "-tab").addEventListener("click", () => {
    for (const panel of ["play", "feedback"]) {
      document.querySelector("#" + panel).hidden = panel !== id;
      document.querySelector("#" + panel + "-tab").setAttribute("aria-pressed", String(panel === id));
    }
    syncPause();
    if (id === "feedback") refreshFeedback();
  });
}
boot().catch(report);
