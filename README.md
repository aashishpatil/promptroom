# PromptRoom

A macOS photo editor that translates plain-English prompts into editable Apple Core Image and Metal filter chains, running locally on Apple Silicon with a fine-tuned Gemma 4 model.

**[Download PromptRoom.dmg (Apple Silicon, macOS 14+)](https://github.com/aashishpatil/promptroom/releases/latest/download/PromptRoom.dmg)** · [Demo Video](https://youtu.be/HNCNNkKuw_0) · [All Releases](https://github.com/aashishpatil/promptroom/releases) · [Privacy](PRIVACY.md)

---

## Description

### Access over 120 image filters on your Mac
Your Mac ships with over 120 image editing filters. It's hard to know every filter available. PromptRoom lets you describe the look you want and translates your prompt into Core Image and custom Metal filters that run locally on your Mac.

### Hand-tune selected filters
AI image editing can sometimes be imprecise. Once filters are selected, you can fine-tune them with sliders until you get the exact look you want—and layer or toggle individual filters on and off with a click.

### Selective Editing
- Prompts and filters can be applied to the whole image or to automatic masks (Face, Subject, Pet, Background, Sky, …).
- A lasso tool lets you select specific areas of an image to apply filters to.

### Optional Generative Editing
While all of the above runs locally on your Mac, you can optionally layer generative editing with a Gemini API key:
- Select dynamic masks (for example, `"All boats"`) or depth layers that would be tedious to mask manually, then adjust them with local filters.
- Run generative edits on the whole image or inside a lasso selection.

The [demo video](https://youtu.be/HNCNNkKuw_0) shows these features in action:
- [Fine Tune Manually (0:14)](https://youtu.be/HNCNNkKuw_0?t=14)
- [Generative Edits (0:28)](https://youtu.be/HNCNNkKuw_0?t=28)
- [Tune Individual Layers (Local or AI) (0:46)](https://youtu.be/HNCNNkKuw_0?t=46)
- [Tune Dynamic AI Gen Masks (1:23)](https://youtu.be/HNCNNkKuw_0?t=83)

### For the Creator or Developer
Once you have the look, copy the JSON or Swift code to reconstruct the Core Image filter chain in your own app.

### Behind the Scenes
A local Gemma 4 model was fine-tuned on Apple's `CIFilter` (Core Image Filter) API and custom Metal shaders. Gemma translates your prompt into filter calls—including identifying which masks to apply them to.

Gemma was also tuned to act as a router, deciding whether an edit can be handled locally or requires generative APIs (Gemini Nano Banana 3).

Google Antigravity and Gemini were primarily used to fine-tune Gemma and build the app.

### Motivation
I was looking to learn fine-tuning with a useful project. I had used `CIFilter` many years back and found the documentation challenging to use. The initial idea was to build a chat interface over the `CIFilter` docs, and it evolved into an app.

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
