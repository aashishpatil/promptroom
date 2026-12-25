# PromptRoom Privacy Policy

*Last updated: December 2026*

PromptRoom is designed to run locally by default.

## 1. On-Device Processing
- All Core Image filters, custom Metal shaders, Vision masks (Face, Subject, Pet, Background), lasso masks, and local Gemma 4 prompt planning run locally on your Mac.
- When using local filters or **Local Only** mode, your photos and prompts do not leave your device.

## 2. Optional Generative Features (BYOK Gemini)
- Generative image edits, depth masks, and object layers via Gemini APIs are off until you add your own Gemini API key.
- Your API key is stored locally in your macOS Keychain and sent directly from your Mac to Google's `generativelanguage.googleapis.com` endpoint only when you run a generative feature.
- You can enable *"Ask before sending photo to Gemini in Auto mode"* in Settings (`⌘,`) or switch to **Local Only** mode at any time.

## 3. One-Time Model Download
- On first launch (if not already cached), PromptRoom downloads the `mlx-community/gemma-4-e4b-it-4bit` base model from Hugging Face Hub into your local Hugging Face cache directory. No personal data or photos are sent during this download.

## 4. No Analytics or Tracking
- PromptRoom includes no telemetry, crash analytics, or usage tracking.

## 5. Contact
For privacy or security questions, open an issue at [github.com/aashishpatil/promptroom/issues](https://github.com/aashishpatil/promptroom/issues).
