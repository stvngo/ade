// Highlights the sidebar link for the section in view, opens screenshots full size,
// and toggles the sidebar on small screens.
(function () {
  const links = Array.from(document.querySelectorAll(".nav-group a[href^='#']"));
  const sections = links
    .map((a) => document.getElementById(a.getAttribute("href").slice(1)))
    .filter(Boolean);

  function setActive(id) {
    links.forEach((a) => a.classList.toggle("active", a.getAttribute("href") === "#" + id));
  }

  // The active section is the last one whose top has passed 30% of the viewport.
  function onScroll() {
    const line = window.innerHeight * 0.3;
    let current = sections[0];
    for (const s of sections) {
      if (s.getBoundingClientRect().top - line <= 0) current = s;
    }
    if (window.innerHeight + window.scrollY >= document.body.scrollHeight - 4) {
      current = sections[sections.length - 1];
    }
    if (current) setActive(current.id);
  }
  window.addEventListener("scroll", onScroll, { passive: true });
  window.addEventListener("resize", onScroll);
  onScroll();

  // Close the mobile menu after choosing a section.
  const toggle = document.querySelector(".menu-toggle");
  if (toggle) {
    toggle.addEventListener("click", () => document.body.classList.toggle("nav-open"));
    links.forEach((a) => a.addEventListener("click", () => document.body.classList.remove("nav-open")));
  }

  // Lightbox for screenshots.
  const box = document.createElement("div");
  box.className = "lightbox";
  box.innerHTML = '<img alt="">';
  document.body.appendChild(box);
  const boxImg = box.querySelector("img");
  document.querySelectorAll("figure img").forEach((img) => {
    img.addEventListener("click", () => {
      boxImg.src = img.src;
      boxImg.alt = img.alt;
      box.classList.add("open");
    });
  });
  box.addEventListener("click", () => box.classList.remove("open"));
  document.addEventListener("keydown", (e) => { if (e.key === "Escape") box.classList.remove("open"); });
})();
