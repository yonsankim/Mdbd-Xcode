const status = document.querySelector("#status");
const statusPanel = document.querySelector("#folderStatus");
const retryButton = document.querySelector("#retryHelper");

retryButton.addEventListener("click", refreshStatus);
void refreshStatus();

async function refreshStatus() {
  retryButton.disabled = true;
  setStatus("checking", "Connecting to the local Mdbd helper...");
  const result = await sendMessage({ type: "folder-status" });
  retryButton.disabled = false;
  if (!result?.ok) {
    setStatus("error", result?.error || "Mdbd helper is unavailable.");
    return;
  }
  setStatus("granted", `Ready: ${result.path || result.name}`);
}

function setStatus(state, message) {
  statusPanel.dataset.state = state;
  status.textContent = message;
}

function sendMessage(message) {
  return new Promise((resolve) => chrome.runtime.sendMessage(message, resolve));
}
