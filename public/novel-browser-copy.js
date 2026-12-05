document.querySelectorAll("[data-copy-target]").forEach((button) => {
  button.addEventListener("click", async () => {
    const source = document.getElementById(button.dataset.copyTarget);
    const status = button.closest("[data-copy-controls]").querySelector("[role='status']");
    status.textContent = "";

    try {
      await navigator.clipboard.writeText(source.textContent);
      status.textContent = "已复制";
    } catch {
      status.textContent = "复制失败";
    }
  });
});
