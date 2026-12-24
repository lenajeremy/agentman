const menu = document.querySelector(".menu");
const pages = document.getElementById("pages");
const narrow = matchMedia("(max-width: 930px)");
function setMenu(open) {
  pages.hidden = narrow.matches && !open;
  menu.hidden = !narrow.matches;
  menu.setAttribute("aria-expanded", String(open));
}
setMenu(false);
narrow.addEventListener("change", () => setMenu(false));
menu.addEventListener("click", () => setMenu(pages.hidden));
document.addEventListener("click", (event) => {
  if (!menu.contains(event.target)) setMenu(false);
});
document.addEventListener("focusin", (event) => {
  if (!event.target.closest(".top")) setMenu(false);
});
document.addEventListener("keydown", (event) => {
  if (event.key === "Escape" && menu.getAttribute("aria-expanded") === "true") {
    setMenu(false);
    menu.focus();
  }
});

for (const block of document.querySelectorAll(".command")) {
  const code = block.querySelector("code");
  if (block.hasAttribute("data-origin-cmd") && location.protocol === "https:") {
    code.textContent = code.textContent.replace(/https:\/\/[^/]+\/install/, location.origin + "/install");
  }
  const button = block.querySelector("button");
  const label = button.querySelector("span");
  button.hidden = false;
  let reset;
  button.addEventListener("click", async () => {
    try {
      await navigator.clipboard.writeText(code.textContent.trim());
      label.textContent = "Copied";
    } catch {
      const selection = window.getSelection();
      selection.selectAllChildren(code);
      label.textContent = "Selected";
    }
    clearTimeout(reset);
    reset = setTimeout(() => {
      label.textContent = "Copy";
    }, 1800);
  });
}

// Link straight to the original image as a fallback for older browsers.
if (window.HTMLDialogElement && document.querySelector(".shot")) {
  const dialog = document.createElement("dialog");
  dialog.setAttribute("aria-label", "Screenshot viewer");
  dialog.innerHTML =
    '<div class="tools"><button class="zoom">Zoom in</button><button class="dismiss" autofocus>Close</button></div><div class="viewer" tabindex="0"><img alt=""></div>';
  document.body.append(dialog);
  const viewer = dialog.querySelector(".viewer");
  const image = viewer.querySelector("img");
  const zoom = dialog.querySelector(".zoom");
  function changeZoom(large) {
    viewer.classList.toggle("large", large);
    zoom.textContent = large ? "Fit to screen" : "Zoom in";
    viewer.scrollLeft = (viewer.scrollWidth - viewer.clientWidth) / 2;
    viewer.scrollTop = 0;
  }
  for (const shot of document.querySelectorAll(".shot")) {
    shot.addEventListener("click", (event) => {
      if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
      event.preventDefault();
      // A narrow page can show a different picture: enlarge the one on the page.
      const shown = shot.querySelector("img");
      image.src = shown.currentSrc || shot.href;
      image.alt = shown.alt;
      dialog.showModal();
      changeZoom(false);
    });
  }
  zoom.addEventListener("click", () => changeZoom(!viewer.classList.contains("large")));
  image.addEventListener("click", () => zoom.click());
  dialog.querySelector(".dismiss").addEventListener("click", () => dialog.close());
  dialog.addEventListener("click", (event) => {
    if (event.target === viewer || event.target === dialog) dialog.close();
  });
}

const contents = [...document.querySelectorAll(".sections a")];
if (contents.length) {
  const sections = contents.map((link) => document.querySelector(link.hash));
  function markSection() {
    const last = window.scrollY + innerHeight >= document.documentElement.scrollHeight - 2;
    const index = last
      ? sections.length - 1
      : Math.max(
          0,
          sections.findLastIndex((section) => section.getBoundingClientRect().top <= 100),
        );
    contents.forEach((link, i) => {
      if (i === index) link.setAttribute("aria-current", "location");
      else link.removeAttribute("aria-current");
    });
  }
  window.addEventListener("scroll", markSection, { passive: true });
  window.addEventListener("resize", markSection);
  markSection();
}
