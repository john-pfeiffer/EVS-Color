# EVS Color

A small, fast colour grading app for the Mac. It opens photos and video, converts
log footage (Fujifilm F-Log, GoPro GP-Log) to a normal picture, and gives you a short
list of controls, LUTs, a few effects and simple masks. Everything is drawn on the GPU,
so a slider moves the picture on the next screen refresh.

![An F-Log clip converted and graded](Docs/screenshot-video.png)

It needs a Mac running macOS 14 or later. The downloadable build is for Apple Silicon
and is built and tested on macOS 15 and 26.

## Getting the app

**Download a build.** Every push builds the app on GitHub. Open the repository's
**Actions** tab, pick the latest green run, and download the `EVS-Color` artifact.
Unzip it and move `EVS Color.app` to Applications.

The build is not notarized by Apple, so the first launch is blocked. Open it once,
then go to **System Settings › Privacy & Security** and choose **Open Anyway**.

**Or build it yourself.** With Xcode (or its command-line tools) installed:

```bash
./Scripts/make-app.sh
```

That leaves `build/EVS Color.app`, which you can double-click or move to Applications.

## Using it

1. **Open** photos or video: drag them onto the window, or press ⌘O. They appear in
   the strip along the bottom. Each file keeps its own grade, saved automatically.
2. **Input.** Pick the profile the file was shot in: Standard, F-Log, F-Log2,
   GP-Log or GoPro Flat. The conversion to a normal picture is either the built-in
   one or a LUT of your choice, for example Fujifilm's official F-Log LUT. The app
   remembers the input settings per camera, so the next clip from the same camera
   opens the same way.
3. **Light and Colour.** Exposure, temperature and tint work on the linear sensor
   values before the conversion, which is why they behave like the camera's own
   controls. The rest (contrast, highlights, shadows, whites, blacks, saturation,
   vibrance, colour wheels) shape the converted picture.
4. **Look.** Add a creative `.cube` LUT and set how strongly it applies.
5. **Effects.** Glow, blur vignette, vignette and grain.
6. **Masks.** Add a radial, linear-gradient or luminance-range mask, drag its handles
   in the viewer, and give it its own exposure, contrast, saturation, temperature and
   tint. Up to eight per file.

   ![A radial mask with its handles](Docs/screenshot-masks.png)

7. **Export** with ⌘E. Video is written as HEVC 10-bit, H.264 or ProRes 422 HQ with
   the original audio; photos as JPEG, HEIC, 16-bit TIFF or PNG. A `.mov` keeps the
   camera's audio untouched. An `.mp4` cannot hold the X-T4's uncompressed audio, so
   there it is converted to AAC.

LUTs you import are copied into the app's library and stay available. Dropping a
`.cube` file on the window imports it too.

### Shortcuts

| Key | Action |
| --- | --- |
| Space | Play or pause |
| ← / → | Previous or next frame |
| Hold `\` | Show the original |
| ⌘0 / ⌘1 | Fit the picture / one image pixel per screen pixel |
| Scroll wheel, pinch | Zoom (with a trackpad, ⌘-scroll zooms and plain scroll pans) |
| Double-click the picture | Switch between fit and 100% |
| Double-click a slider's name | Reset that slider |
| ⌘Z / ⇧⌘Z | Undo / redo |
| ⇧⌘C / ⇧⌘V | Copy / paste a grade (the input section stays with the file) |
| ⇧⌘R | Reset the grade |

## What to know about the colour

- **F-Log and F-Log2** use the curves and gamut Fujifilm publishes.
- **GoPro** does not publish where GP-Log puts middle grey on the HERO12, so the
  built-in GP-Log conversion is a close estimate. If the picture opens a little
  bright or dark, the Exposure slider corrects it, and the setting is remembered for
  the camera. For an exact match, load GoPro's own GP-Log LUT as the conversion.
- The built-in conversion is this app's own tone curve. It is meant to look good,
  not to imitate any manufacturer's LUT.
- Video is shown and exported as Rec.709, so what you see matches QuickTime Player.

## Not in this version

Mask tracking and keyframes, curves, colour-range (HSL) selections, batch export,
and exporting a grade as a `.cube` file.

## For developers

One Swift package, no Xcode project:

| Target | What it is |
| --- | --- |
| `EVSColorCore` | The grade model, `.cube` parser, log curves, colour maths and a CPU reference of the whole pipeline. Pure Swift; builds and tests on Linux. |
| `EVSColorRender` | Metal renderer and shaders (compiled at run time from Swift strings), video frame textures, photo loading, photo and video export. |
| `EVSColor` | The SwiftUI app. |
| `evs-ref` | A command-line tool that grades a PPM image through the CPU reference. |
| `evs-sample` | Writes a sample photo and a short F-Log clip with audio, for trying the app without camera files. |

```bash
swift test
```

runs everything. On a Mac that includes the GPU tests, which compare the shader's
output with the CPU reference pixel by pixel and round-trip real video encodes.

The GitHub build also launches the packaged app on the sample media, takes
screenshots of it, and exports a video and a photo through the interface. Those are
in the run's `screenshots` artifact.
