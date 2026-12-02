// Lightweight toast notifications.
import { iconMarkup } from "./icons.js";

const container = document.getElementById("toasts");
const ICON_BY_KIND = { error: "alert", success: "check", info: "info" };

export function toast(message, kind) {
  if (!container) { return; }
  const type = kind || "info";
  const node = document.createElement("div");
  node.className = "toast " + type;
  node.setAttribute("role", type === "error" ? "alert" : "status");
  node.innerHTML = iconMarkup(ICON_BY_KIND[type] || "info", 15) + "<span></span>";
  node.lastChild.textContent = String(message == null ? "" : message);
  container.appendChild(node);
  requestAnimationFrame(function () { node.classList.add("visible"); });
  setTimeout(function () {
    node.classList.remove("visible");
    setTimeout(function () { if (node.parentNode) { node.parentNode.removeChild(node); } }, 220);
  }, type === "error" ? 5200 : 2600);
}

export function toastError(err, prefix) {
  let message = "";
  if (err && err.message) { message = err.message; }
  else if (typeof err === "string") { message = err; }
  if (prefix) { message = prefix + (message ? ": " + message : ""); }
  toast(message || "unknown error", "error");
}
