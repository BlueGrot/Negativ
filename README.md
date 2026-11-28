# Negativ

A macOS film-negative scanning app (SwiftUI + Core Image, macOS 14+).

- **Open** (⌘O) – image files (JPEG, TIFF, RAW…) or folders; also by dragging onto the window, dropping on the Dock icon or Finder's Open With. A file opens in its folder's roll.
- **Import** – insert a memory card (any volume with a `DCIM` folder) and the import sheet opens with auto-inverted previews, newest first. Files already in the library are marked and left unselected. Frames are copied into a new roll folder under `~/Pictures/Negativ`.
- **Shoot from the camera** – a Sony camera on USB in PC Remote mode (tested: A7C) shows under Camera in the sidebar. Space, the shutter button in the toolbar or File ▸ Take Picture with Camera shoots and puts the RAW straight into the open roll (or a new "date Capture" roll). The new frame takes the film settings of the frame on screen, without its crop, and is auto-cropped (File ▸ Auto Crop New Pictures). Uses Image Capture's PTP pass-through with Sony's remote-control commands; no extra software. About 1.6 s per picture; the first one waits 3 s after connecting.
- **Live view** (L, or the viewfinder button in the toolbar) – the tethered camera's picture (1024 × 680, about 10 frames a second) in place of the editor, for framing and focusing. Focus peaking (P: off, low, mid, high) marks sharp edges in red. The camera's magnifier (M: off, 5.9×, 11.7×) shows the grain: click in the picture to magnify there, click again to move the magnified area. The focus figure measures the detail in the picture and rises as the grain sharpens; its white mark holds the best so far (click it to reset). Space still shoots; Escape leaves live view.
- **Invert** – colour negative, B&W negative or slide. Inversion works in density (log) space. Colour negatives are decoded from RAW with a warm white balance (2000 K) that neutralises the orange mask before the camera's colour matrix; under the camera's own balance the matrix drives the little blue under the mask below zero, which inverts to a strong blue cast. Levels are set per channel from the cropped frame, which removes the orange mask. You can also measure the film base from the rebate with the eyedropper (B). Colour negatives are then printed through a paper response (tone curve, per-channel gain and a highlight shoulder) learned from lab prints of Fuji NPH400 frames in the [BlueNeg](https://huggingface.co/datasets/ttgroup/blueneg-release) dataset (Copyrighted by Tien-Tsin Wong), stretched to the full range. Tested on frames and film stocks it was not trained on, it comes closer to the lab prints than plain levels. The Print curve slider's default adds nothing on top of it. Auto levels also neutralise the green-magenta tint of a colour negative's mid-tones (not warm-cool): balancing each channel on the frame's extremes leaves night and mixed-light frames green, because the brightest spots are lamps.
- **Geometry** – rotate (⌘[ / ⌘]), flip, straighten ±10°, crop (C) with aspect presets (6×6, 6×7, 645, XPan…).
- **Auto crop** (A) – finds the film frame in the scan and straightens it: rebate, gaps between frames, holder mask and backlight are cropped away. Applies to every frame selected in the filmstrip.
  On 35 mm film with the perforations in view, the two rows of holes give the tilt and the scale; the frame is 24 × 36 mm between them, one every eight perforations. A camera puts every frame of a roll at the same place against the perforations, so when several frames are cropped together, the ones with clear gaps between frames set that place and the rest (thin or blank frames) are placed there too.
- **Sheets and strips** – a scan holding several frames (two strips of six from a flatbed, a strip on a light table) is split into one roll entry per frame with Split (⇧⌘K): every strip is found with its own tilt, cut into frames at the gaps between them, and each frame is straightened and cropped. Works on all selected scans at once. The entries are virtual copies sharing the scan file (⌘D makes one by hand); they export as `NAME-2`, `NAME-3`…
- **Film type** – B&W film is detected when a roll is opened and set to B&W mode on frames not yet edited.
- **Film edge** – when a roll is opened, the printed edge text in each scan ("KODAK 400TX", "EASTMAN 5219", "PORTRA 400", "GB 200"…) is read in all four turns and mirrored. Frames not yet edited get the stock it names: film type, and the colour negative profile when one fits. A frame whose edge text was not in the scan takes the stock from the nearest frames that show it, but only when they are the same kind of film (the orange mask is measured, so a B&W frame never takes a neighbour's colour stock). The frame number printed beside the picture shows in the filmstrip (#17) and the title; it is read from the half-step marks either side of the picture (16A, 17A) when they are there. The Film section shows what the edge says, with Use for Roll when frames are set otherwise. A strip scanned base side up reads mirrored, and new frames are flipped to match. Readings are kept in `.negativ-edge.json` in the roll folder. `Negativ --edge <files…>` prints what it reads. The DX barcode beside the perforations is not decoded yet.
- **Film stock** – colour negatives have a Film stock picker (Generic plus Portra 160/400/800, Ektar 100, Gold 200, UltraMax 400, ColorPlus 200, Fujifilm 400, Vision3 500T and Vision3 250D/50D). Choosing a stock sets it for the current and the selected frames. Until a stock is trained on photos it starts from its datasheet: test colours are simulated through the stock's published spectral sensitivity and characteristic curves, and the profile is fitted so that its negatives print the way Generic prints the film it was learned on (Fujicolor Pro 400H's datasheet stands in for NPH400). ColorPlus 200 has no datasheet and uses Gold 200's. Gold 200 is trained on lab prints of 10 Kodak Gold 100 frames from BlueNeg (it beat its datasheet start on 7 of 10 frames from rolls it never saw); 15 Gold 400 frames tried for UltraMax 400 did not beat Generic, so UltraMax stays on its datasheet. This corrects how each stock's layers respond to colour and exposure; it can't know about dye or scanner differences, which training on photos picks up. A trained profile is a JSON file `<id>.json` in `~/Library/Application Support/Negativ/Film Profiles/`, loaded at start. It holds per-channel gamma, channel mix and offsets, paper curve, highlight shoulder and how much green-magenta tint auto levels remove. `Negativ --render <raw> <out> --film <id>` renders a frame with a given stock.
- **Process** – exposure, contrast, midtones, blacks, whites, print curve, temperature/tint, neutral picker (W), saturation.
- **Colour balance lock** (⇧⌘L) – keeps one frame's measured balance and levels and applies them to the selected frames, for a consistent roll. Changing film type or base unlocks it.
- **Undo / redo** (⌘Z / ⇧⌘Z) – per frame, including batch changes made to it from another frame.
- **Batch** – copy/paste settings (⇧⌘C / ⇧⌘V), sync to the filmstrip selection (⇧⌘S) or the whole roll; ⌘A selects every frame.
- **Export** – JPEG or 16-bit TIFF, full resolution or resized (⌘E), with the scan's capture date and camera data. Can be stopped part-way; never overwrites a scan.

## Keys

| Key | |
|---|---|
| Space | Take a picture with the tethered camera |
| L | Live view · P peaking · M magnifier · Esc back to the editor |
| Tab / ⇧Tab, → / ← | Next / previous scan |
| A | Auto crop and straighten (all selected frames) |
| C | Crop tool · R reset crop |
| I | Invert: switch between negative and positive (not inverted) |
| N | Show the raw negative |
| B / W | Pick film base / neutral grey |
| ⌘Z / ⇧⌘Z | Undo / redo |
| Scroll, drag, double-click | Zoom, pan, back to fit |

Edits are saved non-destructively in `.negativ.json` in each roll folder.
RAW files (CR3, NEF, ARW, DNG, RAF…) are decoded linear through `CIRAWFilter`. TIFF, JPEG and HEIC are also supported.

```
./build.sh                 # → build/Negativ.app
build/Negativ.app/Contents/MacOS/Negativ --render <file> <out-folder> [tiff] [--autocrop]   # headless export using the roll's settings
build/Negativ.app/Contents/MacOS/Negativ --detect <files…>   # detected frame rect and tilt per file
build/Negativ.app/Contents/MacOS/Negativ --split <files…>    # every frame found per file
build/Negativ.app/Contents/MacOS/Negativ --sheet <file> <out-folder>   # split a sheet and export each frame
build/Negativ.app/Contents/MacOS/Negativ --overlay <out-folder> <files…>   # auto crop drawn on each scan (as a roll: two passes)
build/Negativ.app/Contents/MacOS/Negativ --levels <files…>   # levels and density percentiles of the auto-cropped frame
build/Negativ.app/Contents/MacOS/Negativ --capture <out-folder> [count]   # take pictures with a tethered Sony camera
build/Negativ.app/Contents/MacOS/Negativ --liveview <out-folder> [frames] [ratio]   # live view frame rate (ratio 59/117 magnifies); saves the last frame
NEG_DEBUG=1 …   # detector details (perforation fit, frame offset, gap score)
```
