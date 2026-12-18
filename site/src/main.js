// RoninOS website: scroll effects, status line, small helpers. The page works without it.
(() => {
  "use strict";
  const root = document.documentElement;
  const reduced = matchMedia("(prefers-reduced-motion: reduce)").matches;
  const $ = (s, el = document) => el.querySelector(s);
  const $$ = (s, el = document) => [...el.querySelectorAll(s)];
  const clamp = (v, a = 0, b = 1) => Math.min(b, Math.max(a, v));

  // ---- manifesto: one span per word; the last sentence turns red
  const text = $("[data-words]");
  let words = [];
  if (text) {
    const parts = text.textContent.trim().split(/\s+/);
    const hotFrom = parts.lastIndexOf("You");
    text.textContent = "";
    parts.forEach((w, i) => {
      const s = document.createElement("span");
      s.className = "w" + (hotFrom >= 0 && i >= hotFrom ? " hot" : "");
      s.textContent = w;
      text.append(s, i < parts.length - 1 ? " " : "");
    });
    words = $$(".w", text);
  }

  // ---- reveal on scroll
  const revealables = $$(".h2, .lead, .spec-row, .pipe li, .rollback > *, .chips, .dl-card, .step, .reqs, .faq details, .foot-grid");
  if (!reduced && "IntersectionObserver" in window) {
    const io = new IntersectionObserver((entries) => {
      entries.forEach((e) => { if (e.isIntersecting) { e.target.classList.add("is-in"); io.unobserve(e.target); } });
    }, { rootMargin: "0px 0px -8% 0px", threshold: 0.08 });
    revealables.forEach((el, i) => {
      el.classList.add("reveal");
      // rows and list items cascade a little
      const sib = el.parentElement ? [...el.parentElement.children].indexOf(el) : 0;
      if (el.matches(".spec-row, .pipe li, .step, .faq details")) el.style.transitionDelay = `${Math.min(sib, 6) * 60}ms`;
      io.observe(el);
    });
  }

  // ---- status line and nav: which section is on screen
  const sections = $$("section[data-label]");
  const stN = $(".st-n"), stLabel = $(".st-label");
  const navLinks = $$(".nav a");
  function currentSection() {
    const mid = innerHeight * 0.45;
    let cur = sections[0];
    for (const s of sections) if (s.getBoundingClientRect().top <= mid) cur = s;
    return cur;
  }
  let lastSec = null;
  function updateSection() {
    const cur = currentSection();
    if (!cur || cur === lastSec) return;
    lastSec = cur;
    const i = sections.indexOf(cur);
    if (stN) stN.textContent = String(i).padStart(2, "0");
    if (stLabel) stLabel.textContent = cur.dataset.label;
    navLinks.forEach((a) => a.classList.toggle("is-on", a.getAttribute("href") === "#" + cur.id));
  }

  // ---- desktop showcase: tilt flattens, then the shots step A → B → C
  const show = $(".showcase");
  const shots = show ? $$(".shot", show) : [];
  const caps = show ? $$(".shots-captions li", show) : [];
  const stepLabel = show ? $(".screen-step", show) : null;
  let lastStep = -1;
  function setStep(n) {
    if (n === lastStep) return;
    lastStep = n;
    shots.forEach((s, i) => s.classList.toggle("is-on", i === n));
    caps.forEach((c, i) => c.classList.toggle("is-on", i === n));
    if (stepLabel) stepLabel.textContent = `${"ABC"[n]} / 03`;
  }

  const top = $(".top");
  const hero = $(".hero");
  const play = $(".play");
  const manifesto = $(".manifesto");

  function frame() {
    ticking = false;
    const y = scrollY, vh = innerHeight;
    const max = Math.max(1, root.scrollHeight - vh);
    root.style.setProperty("--page-p", (y / max).toFixed(4));
    if (top) top.classList.toggle("is-scrolled", y > 12);
    updateSection();
    if (reduced) return;

    if (hero) root.style.setProperty("--hero-p", clamp(y / vh).toFixed(3));

    if (manifesto && words.length) {
      const r = manifesto.getBoundingClientRect();
      const p = clamp((vh * 0.85 - r.top) / (r.height * 0.9));
      const on = Math.round(p * words.length);
      words.forEach((w, i) => w.classList.toggle("on", i < on));
    }

    if (show) {
      const r = show.getBoundingClientRect();
      const p = clamp(-r.top / Math.max(1, r.height - vh));
      show.style.setProperty("--sp", clamp(p * 3.2).toFixed(3));
      setStep(p < 0.36 ? 0 : p < 0.7 ? 1 : 2);
    }

    if (play) {
      const r = play.getBoundingClientRect();
      play.style.setProperty("--play-p", clamp((vh - r.top) / (vh + r.height)).toFixed(3));
    }
  }
  let ticking = false;
  function onScroll() { if (!ticking) { ticking = true; requestAnimationFrame(frame); } }
  addEventListener("scroll", onScroll, { passive: true });
  addEventListener("resize", onScroll);
  if (reduced) setStep(1);
  frame();

  // ---- clock in the status line
  const clock = $(".st-clock");
  if (clock) {
    const tick = () => { clock.textContent = new Date().toLocaleTimeString("en-GB", { hour12: false }); };
    tick(); setInterval(tick, 1000);
  }

  // ---- copy the SHA-256
  $$("[data-copy]").forEach((b) => b.addEventListener("click", async () => {
    const src = $(b.dataset.copy);
    if (!src) return;
    try {
      await navigator.clipboard.writeText(src.textContent.trim());
      b.textContent = "Copied"; b.classList.add("done");
      setTimeout(() => { b.textContent = "Copy"; b.classList.remove("done"); }, 1800);
    } catch { /* clipboard refused: the text is selectable */ }
  }));
})();
