// Runs before the page. It gives the page the socket to the host and the element that the page has from Electron.
(() => {
  const post = (message) => window.ipc.postMessage(JSON.stringify(message));
  let socket = null;

  class HostSocket {
    constructor() {
      socket = this;
      post({ kind: "open" });
    }
    send(text) {
      post({ kind: "event", text });
    }
    close() {}
  }
  window.WebSocket = HostSocket;

  // WebKit gives the host no body for a request whose body is a File
  const pageFetch = window.fetch;
  window.fetch = async (input, init) =>
    pageFetch(
      input,
      init?.body instanceof Blob
        ? { ...init, body: await init.body.arrayBuffer() }
        : init,
    );

  let view = null;
  let sentPlace = "";
  let placeTimer;
  // An empty place hides the browser: its element is not shown
  const sendPlace = () => {
    const { x, y, width, height } = view.getBoundingClientRect();
    const place = { x, y, width, height };
    const text = JSON.stringify(place);
    if (text === sentPlace) return;
    sentPlace = text;
    post({ kind: "browser-place", place });
  };
  // A browser whose element left the page would keep the memory of its site
  const followView = () => {
    if (view.isConnected) return sendPlace();
    clearInterval(placeTimer);
    view = null;
    sentPlace = "";
    post({ kind: "browser-close" });
  };
  Object.defineProperty(HTMLElement.prototype, "src", {
    configurable: true,
    set(url) {
      if (this.localName !== "webview") return;
      if (view === null) placeTimer = setInterval(followView, 100);
      view = this;
      sendPlace();
      // The page leaves the spaces and quotes of a search as they are
      post({ kind: "browser-open", url: URL.parse(url)?.href ?? "" });
    },
  });

  // Keys and clicks that the page gets while the overlay is open: the overlay key also closes it, as it opened it
  let overlayKey = "";
  const hotkeyOf = (event) => {
    const names = [
      event.ctrlKey && "Ctrl",
      event.shiftKey && "Shift",
      event.altKey && "Alt",
      event.code?.replace(/^(Key|Digit)/, "") ??
        (event.button === 1 ? "MiddleClick" : "OtherClick"),
    ];
    return names.filter(Boolean).join(" + ");
  };
  // With Shift + Space as the overlay key, a capital letter and a space must not close the chat
  const isTyping = ({ key, ctrlKey, altKey, target }) =>
    key?.length === 1 && !ctrlKey && !altKey && target.selectionStart != null;
  const closeOnKey = (event) => {
    if (isTyping(event)) return;
    if (!["Escape", "Ctrl + W", overlayKey].includes(hotkeyOf(event))) return;
    event.preventDefault();
    event.stopImmediatePropagation();
    if (!event.repeat) post({ kind: "close" });
  };
  window.addEventListener("keydown", closeOnKey, { capture: true });
  window.addEventListener("mousedown", closeOnKey, { capture: true });

  window.vaalcoreHost = {
    setOverlayKey: (key) => {
      overlayKey = key;
    },
    opened: () => socket?.onopen?.({ type: "open" }),
    receive: (event) => socket?.onmessage?.({ data: JSON.stringify(event) }),
    browserEvent: (name, detail) =>
      view?.dispatchEvent(Object.assign(new Event(name), detail)),
  };
})();
