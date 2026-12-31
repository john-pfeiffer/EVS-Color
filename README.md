# EVS Color

A small, fast colour grading app for the Mac. It opens photos and video, converts
log footage (Fujifilm F-Log, GoPro GP-Log) to a normal picture, develops Nikon D300
raw files with the camera's Picture Controls, straightens GoPro wide-angle video, and
gives you a short list of controls, LUTs, a few effects and simple masks. Everything is drawn on the GPU, so a slider moves the picture on the next screen
refresh.

![An F-Log clip converted and graded](Docs/screenshot-video.png)

It needs a Mac running macOS 14 or later. The downloadable build is for Apple Silicon
and is built and tested on macOS 15 and 26.

There is also a [Windows version](#the-windows-version), built on the same colour
core. It grades video, photos and Nikon D300 raw files, and has so far only run on
GitHub's test machines.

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

**On Windows**, download the `EVS-Color-Windows` artifact of the latest green
**Windows and Linux** run in the same place, unzip it, and start `EVS Color.exe` in
the `EVS Color` folder. See [The Windows version](#the-windows-version).

## Using it

The window has the picture on the left and the controls on the right, in three tabs:
**Grade**, **Effects** and **Masks**. The histogram stays above them.

1. **Open** photos or video: drag them onto the window, or press ⌘O. They appear in
   the strip along the bottom. Each file keeps its own grade, saved automatically.
2. **Input.** Pick the profile the file was shot in: Standard, F-Log, F-Log2,
   GP-Log or GoPro Flat. The conversion to a normal picture is either the built-in
   one or a LUT of your choice, for example Fujifilm's official F-Log LUT. The app
   remembers the input settings per camera, so the next clip from the same camera
   opens the same way. A Nikon D300 raw file opens as **Nikon D300 RAW**, with the
   Picture Control the camera was set to; more on that [below](#nikon-d300-raw-files).
3. **Lens.** Takes the bend out of GoPro Wide, SuperView and HyperView, so the horizon
   and other straight lines are straight. A new GoPro clip that says it was shot in one
   of these opens straightened; for anything else, choose the lens yourself. More on
   this [below](#straightening-gopro-footage).
4. **Light and Colour.** Exposure, temperature and tint work on the linear sensor
   values before the conversion, which is why they behave like the camera's own
   controls. The rest (contrast, highlights, shadows, whites, blacks, saturation,
   vibrance, colour wheels) shape the converted picture.
5. **Colour mixer.** Changes one colour and leaves the others: pick red, orange,
   yellow, green, aqua, blue, purple or magenta, then move its *Hue* towards the
   colour next to it, or change its *Saturation* or *Brightness*. An orange that is
   a little too red is two clicks: Orange, then Hue to the right. A dot under a
   colour shows that it has been changed.
6. **Look.** Add a creative `.cube` LUT and set how strongly it applies.
7. **Effects.** On the Effects tab, each with its own switch: blur (zoom, spin or
   directional), echo, camera shake, speed ramp, glow, haze, light leaks, colour split,
   glitch, old film, blur vignette, vignette, noise and grain.
   Switching one off keeps its settings, so you can compare. More on them
   [below](#the-effects).
8. **Masks.** On the Masks tab, add a radial, linear-gradient or brightness-range
   mask, drag its handles in the viewer, and give it its own exposure, contrast,
   saturation, temperature and tint. Up to eight per file. The mask's outline shows
   only while this tab is open.

   ![A radial mask with its handles](Docs/screenshot-masks.png)

9. **Presets.** The Presets menu in the top bar saves the current look and applies a
   saved one to another file. Input and lens settings are not part of a preset.
10. **Copy to other files.** **Grade › Copy Grade** (⇧⌘C) takes everything from the
    file on show. Select the files it should go to in the strip (⌘-click adds or removes
    one, ⇧-click takes all up to it, ⇧⌘A takes all) and paste: **Paste All** (⇧⌘V), or
    only the grade, only the effects or only the masks. A right-click on a thumbnail
    offers the same. The file on show takes it as a change that ⌘Z undoes; for the
    others a notice offers **Undo**. Input, lens and speed ramp stay with each file. A
    preset is applied to every selected file as well.
11. **Export** with ⌘E. Video is written as HEVC 10-bit, H.264 or ProRes 422 HQ with
    the original audio; photos as JPEG, HEIC, 16-bit TIFF or PNG. A `.mov` keeps the
    camera's audio untouched. An `.mp4` cannot hold the X-T4's uncompressed audio, so
    there it is converted to AAC. With a speed ramp the sound is stretched to fit and
    written again. When the export finishes, a notice over the picture offers
    **Show in Finder**.

**Focus mode.** Click the green full-screen button (or choose **View › Focus Mode**,
⇧⌘F) and the picture takes the whole screen, with nothing around it. The controls
wait at the edges: move the pointer to the right edge for the inspector, or to the
bottom edge for the transport and the strip of files. They slide in over the picture
and leave a moment after the pointer does. The top edge is the Mac's own menu bar.
To keep the panels in view in full screen, choose **View › Focus Mode** again; the
app remembers which you prefer. Esc returns to the window.

![Focus mode: the picture alone, with the inspector brought in from the right edge](Docs/screenshot-focus.png)

**Sliders.** Drag to change, hold Shift while dragging for fine steps, and
double-click the slider, its name or its value to reset it. A slider that goes both
ways fills from its neutral point, so the changed ones stand out. Each section's
**Reset** comes alive once something in it has been changed.

LUTs you import are copied into the app's library and stay available. Dropping a
`.cube` file on the window imports it too.

### Shortcuts

| Key | Action |
| --- | --- |
| Space | Play or pause |
| ← / → | Previous or next frame |
| Hold `\` | Show the original |
| ⌘0 / ⌘1 | Fit the picture / one image pixel per screen pixel |
| ⇧⌘F | Focus mode: full screen with only the picture; in full screen, hide or show the panels |
| Esc | Leave full screen |
| Scroll wheel, pinch | Zoom (with a trackpad, ⌘-scroll zooms and plain scroll pans) |
| Double-click the picture | Switch between fit and 100% |
| Double-click a slider | Reset that slider |
| Shift-drag a slider | Fine adjustment |
| Tab, then arrow keys | With *Keyboard navigation* on in System Settings: Tab moves between controls, and the arrow keys change the slider or colour wheel that has focus (Shift for bigger steps) |
| I / O | Start / end the speed ramp where the clip is now |
| ⌘Z / ⇧⌘Z | Undo / redo |
| ⇧⌘C / ⇧⌘V | Copy the grade / paste all of it onto the selected files (input, lens and speed ramp stay with each file) |
| ⌘-click, ⇧-click a thumbnail | Add it to the selection or take it out / select all up to it |
| ⇧⌘A | Select all files |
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

## Nikon D300 raw files

The app develops the raw files (`.NEF`) of the Nikon D300 and D300S itself, from the
values the sensor recorded, instead of taking the picture macOS makes of them.

- **Picture Control.** A new raw file opens with the profile *Nikon D300 RAW* and the
  Picture Control the camera was set to when the picture was taken: Standard, Neutral,
  Vivid, Portrait, Landscape, or Monochrome with or without a yellow, orange, red or
  green filter. Under **Input › Picture** you choose another one afterwards, as you
  could have in the camera. A custom Picture Control opens as the one it was made from.
- **Exposure, temperature and tint** work on the light the sensor recorded. Taking
  exposure down opens up the bright end of the picture, as far as the sensor itself
  was not full, and a change of white balance costs nothing.
- **A conversion LUT**, if you choose one, comes after the Picture Control.
- **Show original** shows what the camera would have made of the file: the Picture
  Control and nothing of your grade.
- **Raw and JPEG** from the same camera are remembered apart, so setting up the one
  does not change how the other opens.
- **The Standard profile** is still there for a raw file: it gives the picture macOS
  makes of it, as before.
- **As LUTs.** The same looks are in the LUT library as *Nikon D300 Standard*,
  *Neutral*, *Vivid*, *Portrait*, *Landscape* and *Monochrome*, to use as a Look on
  JPEGs and on footage from other cameras. They are ordinary `.cube` files (**Show LUT
  Folder**), so other programs can use them too. One that you delete stays deleted.

Nikon has never published LUTs or the recipe of its Picture Controls, so this is how
close the app is, and where it is not:

- **Reading the file is exact.** The sensor values the app reads are the same, bit
  for bit, as those of the LibRaw library, checked on files from seven Nikon bodies:
  12 and 14 bit, uncompressed, lossless and lossy.
- **Standard is fitted to the camera's own pictures**: the JPEGs a D300 and a D700
  put inside their raw files. On those two files the app's picture is typically
  about 7 and 3 levels out of 255 away from the camera's. Two files is not many; with
  raw and JPEG pairs of your own it can be made closer.
- **Neutral and Vivid** have their strength of colour measured from one file each (a
  D3 and a D90). Their contrast, and all of **Portrait, Landscape and the Monochrome
  filters**, follow Nikon's description of them and are not measured.
- **Not reproduced:** Active D-Lighting, which brightens the shadows of a picture in
  the camera; the camera's noise reduction, so a high-ISO file is noisier than its
  JPEG; lens corrections; and the fine-tuning of a Picture Control (sharpening,
  contrast, brightness, saturation, hue) set in the camera.
- **Other Nikon cameras** open as before, through macOS.

## The Windows version

The Windows app is a separate program built on the same colour core as the Mac app:
the grade, the LUT reader, the Nikon raw decoder and the Picture Controls are the same
code, and the picture is drawn by the same shaders, translated for Direct3D 11. A
grade made on one opens on the other, and the same file with the same grade gives the
same picture.

It needs Windows 10 or 11, 64-bit, on an Intel or AMD processor. The download is a
folder: keep `EVS Color.exe` together with the libraries beside it. It is not signed,
so the first time Windows may say it protected your PC: choose **More info**, then
**Run anyway**.

What it does today:

- **Video**: MOV, MP4 and MKV clips, among them the 10-bit HEVC that the X-T4 and the
  GoPro record. Play and pause (Space), frame by frame (← and →), a timeline to drag,
  sound, and the lens a GoPro clip was shot with straightened as it opens.
- **Photos**: JPEG, PNG, TIFF, BMP and, where Windows has the codec, HEIC and WebP.
- **Nikon D300 raw files**, developed by the app itself with the Picture Controls,
  exactly as described above, and the Picture Controls as LUTs in the LUT library.
- **The Grade page**: input profile, conversion LUT, Picture Control or gamut, lens
  straightening, light, colour, the colour mixer, the colour wheels and a look LUT.
- **The Effects page**, with every effect, Echo and Camera shake for clips among
  them, and the **speed ramp** with its markers over the timeline (I and O set them)
  and sound that slows down and speeds up with the picture. The **Masks page**, with
  the outline and handles on the picture.
- Presets, Undo and Redo, copying a grade to other files, showing the original
  (hold `\` or Ctrl+B), a histogram and focus mode (F11).
- **Export**: photos as JPEG, TIFF (16 bits) or PNG; clips as H.264, 10-bit HEVC or
  Apple ProRes 422 HQ, in a .mov or .mp4 file, upright in Rec.709 with their sound.
- Grades, presets and LUTs are kept under `AppData\Local\EVS Color` in your user
  folder.

The shortcuts are those [of the Mac](#shortcuts) with Ctrl in the place of ⌘, and
these differences: Ctrl+Y redoes, F11 is focus mode, Home goes to the start of a clip,
Page Up and Page Down go to the previous and next file (as ← and → do while a photo
is on show), and Esc stops an export that is running.

Video is read and written with [FFmpeg](https://ffmpeg.org), whose libraries lie
beside the program (the `av…` and `sw…` files). They are built without its GPL parts
and are used under the LGPL, version 2.1 or later; the licences of FFmpeg and of what
it is built with are in the `Licenses` folder of the download. FFmpeg reads the clips
itself, so Windows needs no HEVC add-on from the Store.

Which formats a PC can export depends on its encoders, and the export panel offers
only those it finds:

- **Apple ProRes 422 HQ** is always there.
- **H.264** is written by Windows' own encoder, or by the graphics card's.
- **10-bit HEVC** takes a graphics card that encodes it: NVIDIA (NVENC), AMD (AMF) or
  Intel (Quick Sync). Without one, choose ProRes to keep ten bits.

What it does not do yet:

- Clips are decoded by the processor, not the graphics card, so large pictures (4K
  at 60 frames a second, the GoPro's 5.3K) may drop frames while playing. How well
  they play has not been measured on a real PC. Export is not affected: it takes
  every frame.
- Dragging the timeline of a long-GOP clip (most camera files) decodes from the last
  key frame to the frame under the pointer, so it follows more slowly than on the Mac.
- An exported clip's sound is written anew as AAC; on the Mac it is copied as it was.
- Colour profiles embedded in photos are not read: a picture is taken as sRGB.
- Export does not carry the camera's metadata over, and cannot write HEIC.
- The controls are worked with the pointer: Tab does not move between them.

It has only ever run on GitHub's Windows machines. Every push builds it there, runs
the same pixel-by-pixel tests against the CPU reference as on the Mac, reads and
writes test clips, and works the packaged app with real mouse and keyboard input:
opening a raw file, choosing a Picture Control, sliders, Undo, colour wheels, effects,
a mask, focus mode, export and presets, then playing a clip, stepping and jumping in
it, switching on Echo and a speed ramp, and exporting it as a movie that is read back.
Those machines draw with Windows' software renderer and have no sound output and no
graphics card, so three things have never run anywhere: **sound coming out of a PC**,
**10-bit HEVC export**, and **the whole app on a real graphics card and screen**. They
need a first try on your PC.

## Straightening GoPro footage

- **Amount** is how much of the bend is taken out. 100 is right for the full Wide,
  SuperView or HyperView picture. Strong stabilisation crops the picture and with it some
  of the bend, so if straight lines now curve the other way, lower it a little.
- **Zoom** at 0 is the widest picture that leaves no empty edges. Wide starts there;
  SuperView and HyperView start zoomed in, because a straightened picture that wide looks
  stretched. All three open at about 100° across.
- **What it costs.** Keeping lines straight stretches the sides of the picture, so they
  are softer than the middle, and Wide loses about 15% of its width. The exported file
  keeps the size of the original.
- **Which clips open straightened.** The camera notes the field of view in its video
  files, and the app reads it. Clips shot in Linear are straight already and are left
  alone. So are photos, clips whose note was lost in another program, and clips graded
  before this was added; choose the lens by hand for those.
- The lens model is the same for every GoPro and is made for the built-in lens, not for
  the Max Lens Mod.
- Masks are placed on the straightened picture, so set the lens before drawing them.

## The effects

Every effect is worked out from the picture itself, frame by frame, and what the viewer
shows is what the export writes.

- **Blur.** *Zoom* streaks towards and away from a point and *Spin* around it: drag the
  ring on the picture to place that point. *Directional* streaks along a line at the angle
  you set. Bright parts stay bright as they smear, as in a long exposure.
- **Echo** (video only). Earlier frames trail behind whatever moves; what stands still
  stays as it is. *Spacing* is the time between the copies.
- **Haze.** Spreads part of the light over the picture, like a diffusion filter on the
  lens. Glow only spreads the highlights.
- **Colour split.** Parts the colours in a smooth spread: growing towards the edges, like
  a lens does, or sideways across the whole picture.
- **Camera shake** (video only). *Handheld* drifts like a camera held in the hand, *Hits*
  knocks it about with calm in between. The picture tilts a little, smears as it moves and
  is zoomed in just enough that its edges never show. It rests while a mask is selected on
  the Masks tab, so the picture stays under the mask's handles.
- **Speed ramp** (video only). Slow or fast motion over a stretch of the clip, from an
  eighth of the speed to eight times. Switch it on and a bracket appears over the
  timeline: drag its two markers, or press **I** and **O** to put the start and the end
  where the clip is now. *Sine* eases into the new speed by the middle of the stretch
  and back out; *Saw* builds up steadily and snaps back; *Custom* gets there, holds and
  comes back, each for as long as *Ramp in* and *Ramp out* say, and *Easing* rounds the
  corners. The graph shows the speed over the stretch, and the line under it how long the
  clip becomes. The viewer plays it as the export will write it. The sound slows down
  and speeds up with the picture, lower and higher like a tape; dust, grain and camera
  shake keep their own pace.
- **Light leaks.** Light that gets in at the edges and drifts: deep red where it is weak,
  then orange and yellow. It only ever adds to the picture. *Size* makes the patches
  smaller or larger.
- **Glitch.** *Digital* takes the picture apart in blocks, in bursts with calm between
  them. *Tape* smears the colour, softens the detail and lets lines slip and drop out.
  *Size* makes the blocks and lines finer or coarser while as much of the picture is
  damaged as before.
- **Old film.** Dust, hairs and scratches that change with every film frame, a lamp that
  flickers and a frame that wobbles in the gate. A scratch keeps its place for a second
  or two but is never the same line twice: it breaks off, thins out, and is missing from
  some frames. *Size* makes the dirt finer or coarser.
- **Noise and grain.** Noise is a camera's: strongest in the shadows, partly coloured and
  new on every frame. Grain is film's.

Shake, glitches, dirt and leaks follow from the time in the clip, so the same moment looks
the same every time you play it. *Variation* gives another run of accidents. On a photo,
what needs time to pass is unavailable.

Several effects at once take longer to export, and at 100% zoom on 5.3K video the preview
may not keep up with the clip.

## The interface

The window is drawn by the app itself rather than with standard macOS controls, in
one dark, neutral theme so that nothing coloured sits next to the picture. The panels
and the white controls carry a fine, still grain; the picture and the dark surround
next to it carry none. Its
palette, spacing and proportions follow the dark theme of
[Base](https://github.com/uber/baseweb), Uber's open-source design system (MIT
licence). The details, such as states, motion, alignment and how corners nest, were
worked through with Jakub Krehel's
[make-interfaces-feel-better](https://github.com/jakubkrehel/make-interfaces-feel-better)
guidelines (MIT licence), which are kept in `.claude/skills/`.

![The component gallery: sliders, switches, segmented controls and colour wheels in each state](Docs/screenshot-components.png)

The menu bar, the window buttons, the Open and Save panels and right-click menus are
the system's own.

## Not in this version

Mask tracking and keyframes, curves, picking a colour range out of the picture (the
colour mixer works on eight fixed colours), more than one change of speed in a clip,
batch export, and exporting a grade as a `.cube` file.

## For developers

One Swift package, no Xcode project:

| Target | What it is |
| --- | --- |
| `EVSColorCore` | The grade model, `.cube` parser and writer, log curves, colour maths, the lens model, the Nikon raw decoder and Picture Controls, the library of saved grades and LUTs, and a CPU reference of the whole pipeline. Pure Swift; builds and tests on Linux. |
| `EVSColorRender` | Metal renderer and shaders (compiled at run time from Swift strings), video frame textures, photo loading, photo and video export. |
| `EVSColor` | The SwiftUI app. `DesignSystem/` holds the tokens (`Theme.swift`) and every control. |
| `evs-ref` | A command-line tool that grades a PPM image or a Nikon D300 raw file through the CPU reference, and writes the Picture Controls as `.cube` files. |
| `evs-sample` | Writes a sample photo, a short F-Log clip with audio, a chart of lines bent by a wide lens and a scene as a Nikon D300 raw file, for trying the app without camera files. |
| `evs-pointer` | Sends real mouse moves, clicks and drags, so the GitHub build can exercise the interface. |
| `CEVSWin` | Windows only: Direct3D 11, the Windows Imaging Component, sound output (WASAPI) and the window (Win32, Direct2D, DirectWrite) behind a small C interface. Elsewhere it compiles to stubs, so the rest builds on Linux. |
| `CEVSMedia`, `EVSMedia` | Windows and Linux: reading and writing video with FFmpeg's libraries behind a small C interface, and its Swift face. Without FFmpeg (the environment variable `EVS_FFMPEG` not set) it compiles to stubs and the app has no video. |
| `EVSColorD3D` | The Windows renderer. It takes the Metal shader sources from the core and rewrites them as HLSL, so there is one set of shaders. |
| `EVSColorWin` | The Windows app: its own small toolkit drawn with Direct2D, following the same theme values as the Mac app, the player, and video export. |

```bash
swift test
```

runs everything. On a Mac that includes the GPU tests, which compare the shader's
output with the CPU reference pixel by pixel and round-trip real video encodes. On
Windows it includes the same comparison for the Direct3D renderer.

The Windows app is built with Swift for Windows (swift.org), which needs Visual
Studio's C++ tools. For video it needs FFmpeg's libraries, which
`Scripts/windows/ffmpeg.ps1` builds with vcpkg under the LGPL; it says what to set
`EVS_FFMPEG` to. Then:

```bash
swift build --product EVSColorWin
```

On Linux, `EVS_FFMPEG=system swift test` runs the video tests against the
distribution's FFmpeg.

`Scripts/windows/package.ps1 -Out <folder>` makes the folder that is offered as a
download, and `Scripts/windows/drive.ps1` is what works the app with pointer and
keyboard in the GitHub build; its screenshots are in the run's `windows-screenshots`
artifact.

Every control in every state is on one screen, the component gallery. Open it by
launching the app with `-gallery 1` (2 and 3 are its other pages):

```bash
open "build/EVS Color.app" --args -gallery 1
```

The GitHub build also launches the packaged app on the sample media and drives it
with real mouse and keyboard input: it drags a slider and a mask handle and checks
the saved grade, walks the controls with Tab, goes in and out of focus mode, exports
a video and a photo through the interface, and takes screenshots throughout. Those
are in the run's `screenshots` artifact. Most of what it finds is written out for a
person to judge. The few checks with one right answer fail the build: an item of the
Grade menu that is not there, and a grade pasted onto other files that is not the one
expected. They are listed in `interface-checks.txt` in the same artifact.

The app times every drag itself: how long the main thread is busy each time it
wakes, how long a frame takes to prepare, and how long a change waits before it is
drawn. The figures go to the system log at debug level, and the GitHub build prints
them for a long drag on a photo and on a video:

```bash
log stream --level debug --predicate 'subsystem == "com.evs.color"'
```
