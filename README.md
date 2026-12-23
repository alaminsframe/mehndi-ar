# Mehndi AR — 3D Virtual Mehndi Try-On (Android & iOS)

Lightweight, scalable, hardware-accelerated 3D Hand Mehndi Virtual Try-On mobile application built with **Flutter (Impeller)** + **Zero-Copy Native GPU AR Engines**.

## Architecture Highlights

| Layer | Android | iOS |
|---|---|---|
| **UI & App Shell** | Flutter 3.50 (Impeller GPU) | Flutter 3.50 (Impeller GPU) |
| **Camera Pipeline** | CameraX (`Preview` + `ImageAnalysis` `KEEP_ONLY_LATEST`) | AVFoundation (`alwaysDiscardsLateVideoFrames = true`) |
| **3D Hand Tracking** | Google MediaPipe `HandLandmarker` (GPU delegate + automatic CPU fallback) | Apple Vision `VNDetectHumanHandPoseRequest` (Neural Engine, 0 MB extra model) |
| **3D Rendering & Skin Blending** | OpenGL ES 3.0 zero-copy `FlutterTexture` + custom GLSL Multiply/Soft-Light Skin Shader | Metal zero-copy `FlutterTexture` + custom MSL Skin Shader |
| **Smoothing** | 21-landmark 3D **One-Euro Filter** (`minCutoff=1.25, beta=0.018`) | 21-landmark **One-Euro Filter** |
| **Persistent Anchoring** | Canonical **Hand-Local UV Space** persisted across hand exit/re-entry & app restarts | Canonical **Hand-Local UV Space** |
| **Custom Image → 3D** | On-device Isolate extractor (handles white-background sketches AND real hand photos from Pinterest) | On-device Isolate extractor |

## Key Features

1. **Conformal 3D Hand Mesh & Realistic Skin Blending**
   - Subdivided radial Palm/Back-of-Hand fan + forearm wrist-cuff extension + articulated 3-column cylindrical ribbons for all 5 fingers.
   - Live GLSL/MSL shader reads the live skin pixel behind every henna stroke so skin creases, shadows, and lighting naturally shine through.
   - Automatic **Palm vs. Back-of-Hand** orientation detection lets users assign separate designs to Palm and Back independently.

2. **Persistent Hand-Local UV Anchoring**
   - Position (`offsetU`, `offsetV`), scale, rotation, stain color, and opacity are locked in Canonical Hand UV coordinates.
   - Removing the hand from the camera frame and bringing it back later seamlessly re-locks the Mehndi to the exact calibrated spot.

3. **Auto Image-to-3D Mehndi Converter**
   - Users can upload any Pinterest or gallery image (white-background sketch OR real photo of a hand wearing Mehndi).
   - Background Isolate processing (`ImageToMehndiConverter`) removes background/skin via adaptive luminance or O(N) integral-image local contrast + warm ink chromaticity, normalizes into Canonical Hand UV coordinates, and uploads straight to GPU texture memory.

4. **Future Scalability**
   - `DesignRepository` supports bundled assets (`assets/designs/`), local custom converted textures, and drop-in remote CDN design packs (e.g., Cloudflare R2 / Firebase Storage) without app updates.

## Build & Run

```bash
# Run static analysis and unit/widget tests
flutter analyze
flutter test

# Run on connected Android/iOS device
flutter run --release

# Build lightweight split-ABI Android release APKs
flutter build apk --release --split-per-abi
```
