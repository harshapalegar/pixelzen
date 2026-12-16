# Acknowledgements

PixelZen uses the following third-party software and models. Each is used under its own license; the full
license texts ship inside the app (PixelZen.app/Contents/Resources/Licenses/).

| Component | Use in PixelZen | License |
|---|---|---|
| FluidAudio | Runs the speech models on the Neural Engine | Apache-2.0 (`FluidAudio-LICENSE`) |
| Parakeet TDT v3, by NVIDIA | Speech to text, on the Mac | CC-BY-4.0 |
| Kokoro-82M | Zen's voice, on the Mac | Apache-2.0 |
| Silero VAD | Silence detection, on the Mac | MIT |
| LocalVQE, by LocalAI (Core ML port by FluidInference) | Takes the Mac's own sound out of the mic, on the Mac | Apache-2.0 |
| NeMo text processing (bundled in FluidAudio) | Writes spoken numbers and dates as text | Apache-2.0 (`NemoTextProcessing-LICENSE.md`) |
| fastcluster (bundled in FluidAudio) | Groups voices | BSD-2-Clause (`fastcluster-LICENSE.md`) |
| Bun | Runs Zen's brain | MIT; JavaScriptCore under LGPL-2 (`BUN-LICENSE.md`) |
| zod | Checks the brain's tool inputs | MIT (`zod-LICENSE`) |
| VT323 font | Zen's pixel type | SIL Open Font License 1.1 (`VT323-OFL.txt`) |
| Claude Agent SDK, by Anthropic | Drives Claude Code | Anthropic's terms (`claude-agent-sdk-LICENSE.md`); linked under the exception in NOTICE |

Claude is a trademark of Anthropic. ChatGPT and Codex are trademarks of OpenAI. PixelZen isn't affiliated with
either.
