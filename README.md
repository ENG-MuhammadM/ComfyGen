# ComfyGen

A simple native app for **Windows, macOS, iPad and iPhone** that talks to your own
ComfyUI server. Type a prompt, tap **Generate**, get the image. No node graphs.

## What it does

1. You enter your server address once (your PC's Tailscale IP or MagicDNS name).
   Port `8188` is added automatically.
2. The app sets itself up:
   - checks the server (`/system_stats`) and shows the GPU and ComfyUI version,
   - lists your checkpoints (`/object_info/CheckpointLoaderSimple`) and the samplers
     your ComfyUI supports,
   - picks good settings for the model from its file name (SD 1.5, SDXL / Pony /
     Illustrious, Flux, SD3, Turbo / Lightning).
3. When you tap Generate it builds a standard text-to-image workflow, queues it
   (`/prompt`), shows live progress and previews over the websocket (`/ws`), then
   downloads the finished image (`/history` + `/view`).
4. Save it (Photos on iPhone/iPad, a save dialog on Windows/Mac) or Share it.

Extra options (tap **More options**): model, picture shape (Square / Tall / Wide),
negative prompt, steps and guidance. Everything is on **Auto** by default.

**Own workflow (advanced):** if you use Flux with separate UNET/CLIP files, LoRAs,
upscalers, etc., open your workflow in ComfyUI, choose **Workflow → Export (API)**,
and paste the JSON into Settings → *Use my own workflow*. The app puts your prompt
into the positive text node and randomizes the seed on every run.

## Why Flutter

One Dart codebase builds real native apps for all four targets (Windows `.exe`,
macOS `.app`, and one iOS app that runs on both iPhone and iPad), with a layout
that switches between phone and desktop/iPad automatically. SwiftUI would need a
second app for Windows; .NET MAUI has weaker macOS/iPad support.

## Server checklist (your Windows PC)

- ComfyUI must listen on the network, not just localhost. Since you already open it
  in a browser over Tailscale, this is already the case (`--listen` or
  `--listen 0.0.0.0`).
- Optional, for live previews while generating: start ComfyUI with
  `--preview-method auto`.
- Every device running the app needs the **Tailscale** app installed and connected.
- Address examples: `100.101.102.103`, `my-pc.tail1234.ts.net`, `my-pc:8188`.

## Building

Install Flutter (stable, 3.50 or newer): https://docs.flutter.dev/get-started/install
Then, in this folder:

```bash
flutter pub get
```

### Windows

Needs Visual Studio 2022 with the **Desktop development with C++** workload.

```powershell
flutter build windows --release
```

The app is `build\windows\x64\runner\Release\comfygen.exe`. Copy the **whole
`Release` folder** wherever you like (the exe needs the files next to it).

### macOS

Needs Xcode and CocoaPods (`brew install cocoapods`).

```bash
flutter build macos --release
open build/macos/Build/Products/Release/
```

Drag `ComfyGen.app` into Applications. If macOS says it can't verify the developer,
right-click the app → **Open** the first time.

### iPhone and iPad

Needs a Mac with Xcode and an Apple ID (a free one works).

1. Plug in the iPhone/iPad, unlock it, and trust the computer.
2. `open ios/Runner.xcworkspace` → select **Runner** → **Signing & Capabilities** →
   pick your **Team** (your Apple ID). If Xcode says the bundle identifier is taken,
   change `com.muhammad.comfygen` to something unique.
3. Back in Terminal: `flutter run --release` (or press ▶ in Xcode).
4. On the device: Settings → General → VPN & Device Management → trust your
   developer certificate.
5. On iOS 16+ turn on Settings → Privacy & Security → **Developer Mode** if asked.

With a free Apple ID the app must be re-installed every 7 days. A paid Apple
Developer account ($99/year) lets you use TestFlight and keeps it installed.

### Automatic builds on GitHub

`.github/workflows/build.yml` runs the tests and builds a Windows zip, a macOS zip
and an unsigned iOS `.ipa` on every push to `main`. Download them from the
workflow run's **Artifacts**. (The unsigned `.ipa` still needs signing, e.g. with
Sideloadly or AltStore, before it can be installed.)

## Project layout

```
lib/
  main.dart                 app entry
  app_controller.dart       settings, connection and generation state
  comfy/comfy_client.dart   ComfyUI HTTP + websocket client
  comfy/workflow.dart       default txt2img graph, model presets, custom workflow patching
  ui/home_screen.dart       prompt + image screen (phone and wide layouts)
  ui/settings_screen.dart   server address, model, custom workflow
  ui/save_image.dart        save to Photos / file, share
tool/mock_comfy_server.py   fake ComfyUI for testing without a GPU
test/                       unit tests and client tests against the fake server
```

## Testing without the GPU server

```bash
pip install aiohttp pillow
python tool/mock_comfy_server.py          # fake ComfyUI on 127.0.0.1:8188
flutter test                              # starts its own fake server
```
