# Low-load liquid-glass material

General settings now offer auto / balanced / lite / off. Preference is browser-local and not sent to the model or server. Auto uses CSS capability, save-data, reduced-transparency/high-contrast preferences and optional coarse memory/core hints. Missing hints do not prove a fast device.

- balanced: static highlights and only topbar/composer blur8px, visible overlays10px; sidebar, transcript, code and tool cards never blur.
- lite: material via opaque gradients/inset highlights, no backdrop filters; turn/skeleton entry animation off.
- off/high contrast: solid panel fills.

No SVG displacement, live refraction, moving noise, canvas/WebGL, mouse-tracking or requestAnimationFrame loop is added. This is a lightweight visual simulation, not full Apple optical refraction. Existing reduced-motion/forced-colors rules remain.

There is no measured CPU/GPU/FPS guarantee: browser, screen size and hardware matter. Before enabling balanced by default for enterprise deployments, use real browsers to inspect long code/history, scrolling, multiple overlays, 100%/200% scale, and light/dark contrast. Lite is always available.
