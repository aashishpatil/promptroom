# PromptRoom

A macOS photo editor that translates plain-English prompts into editable Apple Core Image and Metal filter chains, running locally on Apple Silicon with a fine-tuned Gemma 4 model.

**[Download PromptRoom.dmg (Apple Silicon, macOS 14+)](https://github.com/aashishpatil/promptroom/releases/latest/download/PromptRoom.dmg)** · [All Releases](https://github.com/aashishpatil/promptroom/releases) · [Privacy](PRIVACY.md)

---

## What can you do?

### Locally on the Mac
- Access over 120 Core Image filters and custom Metal shaders (individually or in combinations) using prompts that run locally.
- Apply local filters to the whole image, to automatically detected masks (Face, Subject, Pet, Background), or to a manually selected area with the lasso tool.
- Fine-tune any filter manually with sliders until you get the exact look you want.
- Layer filters non-destructively and toggle individual filters on or off with a click to compare results.

### Mix Generative Features (Optional)
If you bring your own Gemini API key, Nano Banana 3 APIs can be used to:
- Add or remove elements in the image (including within a lasso selection).
- Fetch depth masks and object layers, then apply local filters to those layers with slider control.

### Gemma as a Router
When a Gemini API key is configured, the local Gemma model also acts as a router—automatically choosing between local Core Image filters and generative edits depending on your prompt.

---

## What was done

Gemma 4 was fine-tuned (as an MLX LoRA adapter) on Apple's Core Image Filter API and a set of custom Metal shaders. Antigravity and Gemini were used to build the training data and run the fine-tuning workflow.

Core Image exposes over 120 filter APIs with custom, often hard-to-discover parameters. Gemma was trained on these APIs to output a `CIFilter` (or combination of filters) with reasonable starting parameter values, which you can then fine-tune directly in the app.

## Why was this created?

I wanted to learn fine-tuning hands-on and needed a concrete project. I had used `CIFilter` many years ago and remembered how challenging the documentation and parameters were to work with—so mapping plain English to editable Core Image pipelines felt like a good problem to try.

---

## Requirements & First Launch

- **Mac:** Apple Silicon (16 GB+ unified memory recommended)
- **OS:** macOS 14.0 (Sonoma) or later
- **Local model:** On first launch, the app downloads the ~5.1 GB `mlx-community/gemma-4-e4b-it-4bit` base model from Hugging Face into your local cache. Manual filters, masks, and optional Gemini edits work immediately while it downloads.
- **Gemini API key (optional):** Stored locally in your macOS Keychain and only sent to Google's Gemini API when you run generative features.

---

## Building from Source

Requires Xcode 16+ (macOS 14+ SDK) and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
brew install xcodegen
./scripts/fetch_adapter.sh
xcodegen generate
open PromptRoom.xcodeproj
```

Select the **PromptRoom** scheme and build/run (`⌘R`).

If you edit `Shaders/PromptRoomKernels.metal`, recompile the Metal library with:

```bash
./scripts/compile_shaders.sh
```

---

## License

- Source code is licensed under the [Apache License 2.0](LICENSE).
- The Gemma 4 base model and fine-tuned LoRA adapter are subject to the [Gemma Terms of Use](https://ai.google.dev/gemma/terms).
- See [PRIVACY.md](PRIVACY.md) for details on what stays local vs. optional Gemini API usage.
