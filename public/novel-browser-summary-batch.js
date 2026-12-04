const batchPanel = document.getElementById("summary-batch-panel");
if (batchPanel) {
  const progress = document.getElementById("summary-batch-progress");
  const count = document.getElementById("summary-batch-count");
  const chapters = document.getElementById("summary-batch-chapters");

  async function refreshBatch() {
    try {
      const response = await fetch(window.location.href, { cache: "no-store" });
      if (response.ok) {
        const page = new DOMParser().parseFromString(await response.text(), "text/html");
        const nextPanel = page.getElementById("summary-batch-panel");
        if (nextPanel) {
          const nextStatus = nextPanel.dataset.status;
          if (nextStatus !== batchPanel.dataset.status) {
            document.getElementById("summary-batch-message").replaceWith(page.getElementById("summary-batch-message"));
            batchPanel.dataset.status = nextStatus;
          }

          progress.value = page.getElementById("summary-batch-progress").value;
          count.textContent = page.getElementById("summary-batch-count").textContent;
          for (const chapter of [...page.getElementById("summary-batch-chapters").children]) {
            if (!document.getElementById(chapter.id)) chapters.append(chapter);
          }
        }
      }
    } catch {
      // Keep the current results visible if the next progress request fails.
    }

    if (["queued", "running"].includes(batchPanel.dataset.status)) setTimeout(refreshBatch, 4000);
  }

  setTimeout(refreshBatch, 4000);
}
