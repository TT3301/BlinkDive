# Desktop upgrade test notes (v0.2.3, Mac build 20)

## Display routing
- Display 1 is primary; remaining displays are ordered by global layout. Window ownership is determined by largest visible display intersection.
- Explicit commands: `switch to second monitor`, `click Project Report on display 2`, `切换到第二个屏幕`. Missing displays are rejected. Guide mode never switches or clicks automatically.
- Model window inventory includes stable window IDs and display number. Focus by ID, then refresh the observation before acting.
- Windows OCR/capture uses actual display intersections; pointer dispatch rejects off-display gaps.

## Speech
- The post-utterance status is a short waiting message instead of a transcription engine/timer.
- Correction is only considered after exact spoken click matching fails, with a high threshold and a margin over the second candidate. The proposed native control must be unique. Sensitive labels and numeric differences are excluded.
- Corrections require a visible review, even when direct execution is enabled. Typed commands are not rewritten.

## Qwen3-VL
- The Mac OpenAI-compatible and Ollama request includes one current-window JPEG plus numbered native/OCR controls with normalized positions. Windows uses a clean foreground screenshot and numbered controls rather than covering the image with markers.
- Coordinates are relative to the exact captured window image, not desktop pixels. Window identity and screen state are refreshed before input; an image-dependent point is discarded if the image changed. A different window requires a separate focus step.
- A model cannot directly execute arbitrary tool calls; only the existing locally validated action grammar is accepted.

## Verification boundary
- Mac: native build and focused geometry, request generation and voice recovery regression checks on the existing single-display test VM.
- Windows: cross-compilation and portable regression suite. Native Windows tests are separate.
- Two physical displays, actual microphone input, and a live Qwen3-VL model are separate integration tests; synthetic geometry and request serialization are not evidence of those.

## Local experience
- [Experience learning](desktop-experience.md) uses verified visible outcomes, separate transition/no-change observations, independent-layout transfer, and counterevidence. The 24 held-out replay layouts test candidate ranking in a synthetic fixture, not live model task success.
