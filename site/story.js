// The home, Today, Mac and iPhone pages tell their story by scrolling. Nothing
// here is needed to read them: without it, every scene rests in full.
const still = matchMedia("(prefers-reduced-motion: reduce)");
const clamp = (value) => Math.max(0, Math.min(1, value));
const part = (value, from, to) => clamp((value - from) / (to - from));
const ease = (value) => value * value * (3 - 2 * value);

// Each scene measures itself in layout() and draws itself in draw().
const scenes = [];
function drawAll() {
  for (const scene of scenes) scene.draw();
}
function layoutAll() {
  for (const scene of scenes) scene.layout?.();
  drawAll();
}

// How far an element has come up the screen: 0 as it appears, 1 at the top.
const arrived = (element) => 1 - element.getBoundingClientRect().top / innerHeight;
// The same for something inside a sheet, where 1 is the place it comes to rest.
function settled(element) {
  const sheet = element.closest(".sheet");
  const top = element.getBoundingClientRect().top;
  const offset = top - sheet.getBoundingClientRect().top;
  const rest = Math.max(innerHeight * 0.1, offset + innerHeight - sheet.offsetHeight);
  return clamp((innerHeight - top) / Math.max(1, innerHeight - rest));
}
// How far a held scene has been scrolled through.
function through(section, pin) {
  const distance = section.offsetHeight - pin.offsetHeight;
  return distance > 0 ? clamp(-section.getBoundingClientRect().top / distance) : 0;
}

const CIPHER = "k7Qz9fW+x2/Lb8Rt0PqVn4sYc6HjU3eMw5TgA1dKo";
const scramble = (length, seed) =>
  Array.from({ length }, (_, i) => CIPHER[(i * 7 + seed * (i + 3)) % CIPHER.length]).join("");

// A line between two screens with the relay on it. The relay covers the
// readable chip and shows a scrambled one in the same place, so the text
// changes exactly as it crosses the edge.
function makeLine(line) {
  const relay = line.querySelector(".relay");
  const chips = {};
  for (const name of ["out", "back"]) {
    const plain = line.querySelector(`:scope > .${name}`);
    if (plain) chips[name] = { plain, secret: relay.querySelector(`.${name}`), length: plain.textContent.length };
  }
  relay.querySelector(".noise").textContent = scramble(200, 5);
  // The line runs left to right, or top to bottom where the page is narrow.
  let down = false;
  let length = 0;
  let edge = 0;
  const size = (element) => (down ? element.offsetHeight : element.offsetWidth);
  const put = ({ plain, secret }, at) => {
    plain.style.setProperty("--at", at + "px");
    secret.style.setProperty("--at", at - edge + "px");
  };
  const trail = (from, to) => {
    line.style.setProperty("--from", (clamp(from) * 100).toFixed(2) + "%");
    line.style.setProperty("--to", (clamp(to) * 100).toFixed(2) + "%");
  };
  return {
    measure() {
      down = line.clientHeight > line.clientWidth;
      length = down ? line.clientHeight : line.clientWidth;
      edge = (length - size(relay)) / 2 + relay.clientTop;
    },
    // Both chips start and end hidden behind the screens they travel between.
    move(out, back = 0, seed = 1) {
      const outSize = size(chips.out.plain);
      const outAt = -outSize - 8 + (length + outSize + 16) * out;
      put(chips.out, outAt);
      chips.out.secret.textContent = scramble(chips.out.length, seed);
      if (chips.back) {
        const backAt = length + 8 - (length + size(chips.back.plain) + 16) * back;
        put(chips.back, backAt);
        chips.back.secret.textContent = scramble(chips.back.length, seed + 3);
        if (back > 0) return trail(backAt / length, back < 1 ? 1 : 0);
      }
      trail(0, outAt / length);
    },
    rest() {
      put(chips.out, (length - size(chips.out.plain)) / 2);
      trail(0, 0.5);
    },
  };
}

// How it works. The section is taller than the screen and its scene stays in
// view, so scrolling moves one request from the terminal to the phone and back.
const tour = document.querySelector(".tour");
if (tour) {
  const pin = tour.querySelector(".pin");
  const scene = tour.querySelector(".scene");
  const track = tour.querySelector(".track");
  const term = tour.querySelector(".term");
  const line = tour.querySelector(".line");
  const cell = tour.querySelector(".cell");
  const typed = tour.querySelector(".typed");
  const caret = document.createElement("i");
  caret.className = "caret";
  const clock = tour.querySelector("[data-clock]");
  const shortClock = tour.querySelector("[data-clock-short]");
  const count = tour.querySelector("[data-count]");
  const steps = [...tour.querySelectorAll(".step")];
  const task = typed.textContent;
  const wire = makeLine(line);

  // Where each step starts, and when each message is on its way.
  const STARTS = [0, 0.36, 0.7];
  const OUT = [0.39, 0.54];
  const BACK = [0.76, 0.87];

  // "a-b c-d": the parts of the scroll during which something is on screen.
  const timed = [...tour.querySelectorAll("[data-on], [data-press]")].map((element) => ({
    element,
    spans: (element.dataset.on ?? element.dataset.press).split(" ").map((span) => span.split("-").map(Number)),
  }));

  let live = false;
  let pan = null;

  scenes.push({
    layout() {
      tour.classList.add("live");
      // Too short to hold the scene: show it once, at rest, with every step.
      const em = parseFloat(getComputedStyle(scene).fontSize);
      live = !still.matches && scene.clientHeight >= em * 21;
      tour.classList.toggle("live", live);
      wire.measure();
      if (!live) {
        tour.removeAttribute("data-typed");
        typed.textContent = task;
        delete typed.dataset.letters;
        clock.textContent = "8m 20s";
        count.textContent = "3";
        wire.rest();
        return;
      }
      const view = scene.clientWidth;
      pan = matchMedia("(max-width: 930px)").matches && [
        (view - term.offsetWidth) / 2,
        (view - cell.offsetWidth) / 2 - term.offsetWidth - line.offsetWidth,
      ];
      if (!pan) track.style.removeProperty("--pan");
    },
    draw() {
      if (!live) return;
      const p = through(tour, pin);
      for (const { element, spans } of timed) {
        element.classList.toggle("on", spans.some(([from, to]) => p >= from && p < to));
      }

      // The task is typed, then the clock runs while the agent works.
      const letters = Math.round(task.length * part(p, 0.02, 0.16));
      if (typed.dataset.letters !== String(letters)) {
        typed.dataset.letters = letters;
        const rest = document.createElement("span");
        rest.className = "rest";
        rest.textContent = task.slice(letters);
        typed.replaceChildren(task.slice(0, letters), caret, rest);
      }
      tour.toggleAttribute("data-typed", letters === task.length);
      const seconds = Math.round(500 * part(p, 0.17, 0.31));
      clock.textContent = seconds < 60 ? `${seconds}s` : `${Math.floor(seconds / 60)}m ${seconds % 60}s`;
      shortClock.textContent = seconds < 60 ? "now" : `${Math.floor(seconds / 60)}m`;
      count.textContent = (p >= 0.53 && p < 0.76) || p >= 0.93 ? "3" : "4";
      wire.move(ease(part(p, ...OUT)), ease(part(p, ...BACK)), Math.round(p * 160));

      const current = STARTS.findLastIndex((start) => p >= start);
      steps.forEach((step, i) => step.classList.toggle("current", i === current));
      const next = STARTS[current + 1] ?? 1;
      tour.style.setProperty("--fill-to", ((current + part(p, STARTS[current], next)) / 3).toFixed(4));

      // On narrow screens the view follows the request across.
      if (pan) {
        const across = ease(part(p, OUT[0], OUT[1] + 0.01)) - ease(part(p, BACK[0], BACK[1] + 0.02));
        track.style.setProperty("--pan", pan[0] + (pan[1] - pan[0]) * across + "px");
      }
    },
  });
}

// Sheets: each one waits with its foot on the bottom of the screen while the
// next slides over it.
for (const stack of document.querySelectorAll(".sheets")) {
  const sheets = [...stack.children];
  scenes.push({
    layout() {
      stack.classList.toggle("live", !still.matches);
      for (const sheet of sheets) {
        sheet.style.setProperty("--stick", innerHeight - sheet.offsetHeight + "px");
      }
    },
    draw() {},
  });
  // Tabbing backwards can land on something a later sheet still covers, and the
  // browser sees no need to scroll. Go back to where it was in full view.
  stack.addEventListener("focusin", ({ target }) => {
    if (!target.matches(":focus-visible")) return;
    requestAnimationFrame(() => {
      const index = sheets.findIndex((sheet) => sheet.contains(target));
      const cover = sheets[index + 1]?.getBoundingClientRect().top ?? Infinity;
      const box = target.getBoundingClientRect();
      if (still.matches || cover >= Math.min(box.bottom, innerHeight)) return;
      const sheet = sheets[index];
      const inside = box.top - sheet.getBoundingClientRect().top;
      const before = sheets
        .slice(0, index)
        .reduce((sum, item) => sum + item.offsetHeight + parseFloat(getComputedStyle(item).marginBottom), 0);
      const start = scrollY + stack.getBoundingClientRect().top + before;
      const rest = start + sheet.offsetHeight - innerHeight;
      scrollTo({ top: Math.min(rest, start + inside - innerHeight * 0.12), behavior: "instant" });
    });
  });
}

// Search: the name is typed as the sheet arrives, and the list narrows.
for (const palette of document.querySelectorAll(".palette")) {
  const query = palette.querySelector("[data-query]");
  const echoes = palette.querySelectorAll("[data-echo]");
  const rows = [...palette.querySelectorAll("[data-task]")];
  const word = query.textContent;
  const matches = rows.filter((row) => row.dataset.task.includes(word)).length;
  let shown = -1;
  scenes.push({
    layout() {
      palette.classList.toggle("live", !still.matches);
      shown = -1;
    },
    draw() {
      const letters = still.matches ? word.length : Math.round(word.length * part(settled(palette), 0.45, 0.92));
      if (letters === shown) return;
      shown = letters;
      const text = word.slice(0, letters);
      query.textContent = text;
      echoes.forEach((echo) => (echo.textContent = text));
      const found = rows.filter((row) => row.dataset.task.includes(text));
      palette.style.setProperty("--extra", still.matches ? 0 : found.length - matches);
      rows.forEach((row) => {
        row.classList.toggle("on", found.includes(row));
        row.classList.toggle("first", row === found[0]);
      });
    },
  });
}

// Usage: the chart appears from left to right.
for (const wipe of document.querySelectorAll(".wipe")) {
  const shot = wipe.parentElement;
  scenes.push({
    draw() {
      wipe.style.setProperty("--hide", still.matches ? 0 : 1 - part(settled(shot), 0.4, 0.96));
    },
  });
}

// Today: every question gets its answer, and the count comes down with it.
const clear = document.querySelector(".clear");
if (clear) {
  const pin = clear.querySelector(".pin");
  const tally = clear.querySelector("[data-tally]");
  const cards = [...clear.querySelectorAll(".need")];
  const heading = clear.querySelector(".all-needs");
  const resumed = [...clear.querySelectorAll(".rows .fold")];
  const left = clear.querySelector("[data-left]");
  const busy = clear.querySelector("[data-busy]");
  const FIRST = 0.12;
  const EACH = 0.19;
  let live = false;
  scenes.push({
    layout() {
      live = !still.matches && innerHeight >= 480;
      clear.classList.toggle("live", live);
      if (!live) for (const fold of [heading, ...cards]) fold.classList.remove("gone");
    },
    draw() {
      const p = live ? through(clear, pin) : 0;
      let open = 0;
      cards.forEach((card, i) => {
        const at = FIRST + EACH * i;
        card.querySelector("[data-pick]").classList.toggle("picked", live && p >= at);
        const gone = live && p >= at + 0.09;
        card.classList.toggle("gone", gone);
        resumed[i].classList.toggle("gone", !gone);
        if (!gone) open += 1;
      });
      heading.classList.toggle("gone", open === 0);
      const words = open === 0 ? ["Nothing", "needs you"] : open === 1 ? ["1 agent", "needs you"] : [`${open} agents`, "need you"];
      if (tally.dataset.open !== String(open)) {
        tally.dataset.open = open;
        tally.replaceChildren(words[0], document.createElement("br"), words[1]);
      }
      left.textContent = open;
      busy.textContent = 10 + cards.length - open;
      for (const text of clear.querySelectorAll("[data-phase]")) {
        text.classList.toggle("on", (text.dataset.phase === "done") === (open === 0));
      }
    },
  });
}

// Ask Agentman: the answer is written word by word.
for (const answer of document.querySelectorAll("[data-stream]")) {
  const words = [];
  for (const node of [...answer.childNodes]) {
    const pieces = node.textContent.split(/(?<=\s)/).map((text) => {
      const word = document.createElement("span");
      word.className = "word";
      word.textContent = text;
      words.push(word);
      return word;
    });
    if (node.nodeType === Node.TEXT_NODE) node.replaceWith(...pieces);
    else node.replaceChildren(...pieces);
  }
  scenes.push({
    draw() {
      const written = still.matches ? words.length : Math.round(words.length * part(settled(answer), 0.35, 0.96));
      words.forEach((word, i) => word.classList.toggle("off", i >= written));
    },
  });
}

// iPhone: a reply crosses the page.
for (const crossing of document.querySelectorAll(".crossing")) {
  const wire = makeLine(crossing.querySelector(".line"));
  scenes.push({
    layout: () => wire.measure(),
    draw() {
      if (still.matches) return wire.rest();
      const p = part(arrived(crossing), 0.28, 1.08);
      wire.move(p, 0, Math.round(p * 60));
    },
  });
}

// iPhone: one phone stays in place and changes screens as the text goes by.
for (const follow of document.querySelectorAll(".follow")) {
  const articles = [...follow.querySelectorAll("article")];
  const wide = matchMedia("(min-width: 931px)");
  const held = document.createElement("div");
  held.className = "held device";
  held.setAttribute("aria-hidden", "true");
  const screen = document.createElement("div");
  screen.className = "screen";
  const images = articles.map((article) => {
    const image = article.querySelector(".device img").cloneNode();
    image.alt = "";
    image.loading = "eager";
    screen.append(image);
    return image;
  });
  held.append(screen);
  scenes.push({
    layout() {
      const live = wide.matches && !still.matches;
      follow.classList.toggle("live", live);
      if (live) articles[0].parentElement.append(held);
      else held.remove();
    },
    draw() {
      const middle = innerHeight * 0.55;
      const current = Math.max(0, articles.findLastIndex((article) => article.getBoundingClientRect().top < middle));
      images.forEach((image, i) => (image.style.transform = `translateX(${(i - current) * 100}%)`));
    },
  });
}

// The ending: the agents roll in from both sides and stop beside the mascot.
const crew = document.querySelector(".crew");
if (crew && !still.matches) {
  const members = [...crew.children];
  const middle = members.findIndex((child) => child.matches("canvas"));
  const watcher = new IntersectionObserver(
    ([entry]) => {
      if (!entry.isIntersecting) return;
      watcher.disconnect();
      members.forEach((child, index) => {
        if (index === middle) return;
        const away = (index < middle ? -1 : 1) * innerWidth * 0.55;
        const turns = (away / (Math.PI * child.offsetWidth)) * 360;
        child.animate([{ transform: `translateX(${away}px) rotate(${turns}deg)` }, { transform: "none" }], {
          duration: 1500,
          delay: 90 * (Math.abs(index - middle) - 1),
          easing: "cubic-bezier(.16,.8,.24,1)",
          fill: "backwards",
        });
      });
    },
    { threshold: 0.35 },
  );
  watcher.observe(crew);
}

let pending = false;
addEventListener(
  "scroll",
  () => {
    if (pending) return;
    pending = true;
    requestAnimationFrame(() => {
      pending = false;
      drawAll();
    });
  },
  { passive: true },
);
addEventListener("resize", layoutAll);
still.addEventListener("change", layoutAll);
document.fonts.ready.then(layoutAll);
layoutAll();
