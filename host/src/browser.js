// Runs in the built-in trade browser, whose pages are not Kalandra's. It only sends the keys that close the overlay.
window.addEventListener(
  "keydown",
  (event) => {
    if (event.code !== "Escape" && !(event.ctrlKey && event.code === "KeyW")) return;
    event.preventDefault();
    window.ipc.postMessage("close");
  },
  { capture: true },
);
