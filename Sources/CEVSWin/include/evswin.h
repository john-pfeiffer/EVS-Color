// The part of the Windows app that talks to Windows: Direct3D 11 for the picture,
// the Windows Imaging Component for photo files. Plain C on the outside, so the Swift
// code above it needs to know nothing about COM.
//
// Everywhere else these functions exist and do nothing (creation gives NULL), so that
// the Swift code that uses them can be built and its logic tested on any system.
#ifndef EVSWIN_H
#define EVSWIN_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// ---------------------------------------------------------------- Direct3D

typedef struct EVSGpu EVSGpu;
typedef struct EVSTexture EVSTexture;
typedef struct EVSShader EVSShader;

typedef enum {
    EVSFormatRGBA8 = 0,
    EVSFormatRGBA16Float = 1,
    EVSFormatRGBA32Float = 2,
    EVSFormatR16 = 3,
    EVSFormatRG16 = 4,
    EVSFormatBGRA8 = 5,
    EVSFormatRG32Float = 6,
    EVSFormatRGBA16 = 7,
    // Ten bits each for red, green and blue in four bytes.
    EVSFormatRGB10A2 = 8
} EVSFormat;

// A device on the graphics hardware, or with `software` on Windows' own software
// renderer (which is also what is used when there is no usable hardware). Every pass
// is drawn with `vertexSource`. On failure NULL, with the reason in `message`.
EVSGpu *evs_gpu_create(int software, const char *vertexSource, const char *vertexEntry, char *message, int messageSize);
void evs_gpu_destroy(EVSGpu *gpu);
// The name of the graphics adapter, as UTF-8; 1 in `isSoftware` for the software renderer.
void evs_gpu_describe(EVSGpu *gpu, char *name, int nameSize, int *isSoftware);

// A pixel shader from HLSL source. On failure NULL, with the compiler's words in `message`.
EVSShader *evs_shader_create(EVSGpu *gpu, const char *source, const char *entry, char *message, int messageSize);
// The size in bytes of the block of uniforms the shader expects, 0 when it reads none.
int evs_shader_uniform_bytes(const EVSShader *shader);
void evs_shader_destroy(EVSShader *shader);

// A texture: with `depth` 0 a picture, otherwise a volume (a LUT). A picture has
// `levels` sizes, each half the one before: 1 for the picture alone, 0 for all there are.
EVSTexture *evs_texture_create(EVSGpu *gpu, int width, int height, int depth, EVSFormat format, int levels, int renderTarget);
int evs_texture_levels(const EVSTexture *texture);
// One level of a picture as a texture of its own, to draw into it or read only it.
// It keeps the picture alive, and is destroyed like any texture.
EVSTexture *evs_texture_level(EVSGpu *gpu, EVSTexture *texture, int level);
// Fills the texture: rows of `rowBytes`, and for a volume slice after slice. 1 on success.
int evs_texture_write(EVSGpu *gpu, EVSTexture *texture, const void *pixels, int rowBytes);
// Fills the smaller levels from the first, for a picture that was written, not drawn.
void evs_texture_make_levels(EVSGpu *gpu, EVSTexture *texture);
// Copies the picture back, rows of `rowBytes`. 1 on success.
int evs_texture_read(EVSGpu *gpu, EVSTexture *texture, void *pixels, int rowBytes);
int evs_texture_width(const EVSTexture *texture);
int evs_texture_height(const EVSTexture *texture);
void evs_texture_destroy(EVSTexture *texture);

#define EVS_TEXTURE_SLOTS 13

// One pass: a shader drawn over a whole target, or over a part of it.
typedef struct {
    EVSTexture *target;
    // The part of the target to draw; a width of 0 stands for all of it.
    int x, y, width, height;
    EVSShader *shader;
    const void *uniforms;
    int uniformBytes;
    // Rows of four floats for the shader's list of marks, or NULL.
    const float *marks;
    int markRows;
    EVSTexture *textures[EVS_TEXTURE_SLOTS];
} EVSPass;

// 1 on success.
int evs_gpu_draw(EVSGpu *gpu, const EVSPass *pass);

// ---------------------------------------------------------------- photo files

typedef struct {
    int width;
    int height;
    // 8 or 16 bits a channel; four channels a pixel, red first, rows from the top.
    int bits;
    // Camera make and model as UTF-8, empty when the file does not say.
    char make[64];
    char model[64];
    void *pixels;
} EVSImage;

// Decodes a picture file, upright. `path` is UTF-16. 1 on success; on failure the
// reason is in `message`. Free the pixels with evs_image_free.
int evs_image_load(const uint16_t *path, EVSImage *image, char *message, int messageSize);
// The same picture no larger than `maxSide` on its longer side, for a list of files.
int evs_image_load_small(const uint16_t *path, int maxSide, EVSImage *image, char *message, int messageSize);
void evs_image_free(EVSImage *image);

typedef enum {
    EVSFileJPEG = 0,
    EVSFilePNG = 1,
    EVSFileTIFF = 2
} EVSFileType;

// Writes 16-bit RGBA pixels (alpha ignored) as a picture file: JPEG in 8 bits with
// `quality` from 0 to 1, PNG and TIFF in 16 bits. 1 on success.
int evs_image_save(const uint16_t *path, EVSFileType type, int width, int height, const uint16_t *pixels, float quality,
                   char *message, int messageSize);

// ---------------------------------------------------------------- window

// A window with a menu bar, drawn by the app itself: the picture with Direct3D, the
// controls around it with Direct2D and DirectWrite. Positions and sizes are in points,
// which are pixels on an ordinary screen and more of them on a dense one.
typedef struct EVSWindow EVSWindow;
typedef struct EVSMenu EVSMenu;

typedef enum {
    EVSEventNone = 0,
    EVSEventClose = 1,
    EVSEventResize = 2,
    EVSEventMouseMove = 3,
    EVSEventMouseDown = 4,
    EVSEventMouseUp = 5,
    EVSEventMouseWheel = 6,
    EVSEventMouseLeave = 7,
    EVSEventKeyDown = 8,
    EVSEventCharacter = 9,
    // A menu item or a shortcut, with its number in `code`.
    EVSEventCommand = 10,
    // Files were dropped on the window: see evs_window_dropped_file.
    EVSEventDropFiles = 11,
    EVSEventTimer = 12,
    EVSEventKeyUp = 13,
    // evs_window_wake was called, from any thread.
    EVSEventWake = 14
} EVSEventKind;

#define EVS_MODIFIER_SHIFT 1
#define EVS_MODIFIER_CONTROL 2
#define EVS_MODIFIER_ALT 4

typedef struct {
    EVSEventKind kind;
    // Where the pointer is.
    float x, y;
    // How far the wheel turned, in notches: up is positive.
    float delta;
    // 0 the left button, 1 the right, 2 the middle one.
    int button;
    // 2 for the second press of a double click. For a key, 1 while it repeats.
    int clicks;
    // The key (a Windows virtual-key code), the character typed (UTF-16) or the command.
    int code;
    int modifiers;
} EVSEvent;

typedef void (*EVSPaint)(void *context);

EVSWindow *evs_window_create(EVSGpu *gpu, const uint16_t *title, int width, int height, int minWidth, int minHeight,
                             char *message, int messageSize);
void evs_window_destroy(EVSWindow *window);
void evs_window_show(EVSWindow *window);
void evs_window_set_title(EVSWindow *window, const uint16_t *title);
// The size of what the app draws in, and how many pixels a point is.
void evs_window_size(EVSWindow *window, float *width, float *height, float *scale);
// Called whenever the window has to be drawn anew, also while it is being resized.
void evs_window_on_paint(EVSWindow *window, EVSPaint paint, void *context);
// Asks for the window to be drawn anew soon.
void evs_window_invalidate(EVSWindow *window);
// Puts an EVSEventWake in the window's events. The one call here for any thread.
void evs_window_wake(EVSWindow *window);
// Where on the screen the top left corner of what the app draws in is, in pixels.
void evs_window_origin(EVSWindow *window, int *x, int *y);
// Shows the pointer that says "wait" over the window, or the usual one again.
void evs_window_set_busy(EVSWindow *window, int busy);
// Gives the window, and with it the taskbar, a picture file as its icon. `path` is
// UTF-16. Without the file the window keeps Windows' own icon.
void evs_window_set_icon(EVSWindow *window, const uint16_t *path);
// The whole of the screen the window is on, without title or menu bar, and back to the
// window it was. The shortcuts of the menu go on working.
void evs_window_set_fullscreen(EVSWindow *window, int fullScreen);
// The next thing that happened. With `wait` it waits for one; without, `kind` is
// EVSEventNone when there is none. 0 once the app is to end.
int evs_window_next_event(EVSWindow *window, EVSEvent *event, int wait);
// An EVSEventTimer every so many milliseconds; 0 stops it.
void evs_window_set_timer(EVSWindow *window, int milliseconds);
// Ends the app's loop of events.
void evs_window_quit(EVSWindow *window);
// The files of the last drop: how many, and each one's path as UTF-16.
int evs_window_dropped_count(EVSWindow *window);
int evs_window_dropped_file(EVSWindow *window, int index, uint16_t *path, int capacity);

// Drawing, between begin and end. Colours are 0xRRGGBBAA.
int evs_draw_begin(EVSWindow *window, uint32_t background);
// Ends the drawing and, with `present`, shows it. 1 on success.
int evs_draw_end(EVSWindow *window, int present);
void evs_draw_rect(EVSWindow *window, float x, float y, float width, float height, float radius, uint32_t color);
void evs_draw_frame(EVSWindow *window, float x, float y, float width, float height, float radius, float line, uint32_t color);
void evs_draw_line(EVSWindow *window, float x0, float y0, float x1, float y1, float line, uint32_t color);
void evs_draw_ellipse(EVSWindow *window, float x, float y, float radiusX, float radiusY, uint32_t color);
// The shape between a row of points (x, y pairs) and the line `base` below them.
// With `add`, its light adds to what is there.
void evs_draw_area(EVSWindow *window, const float *points, int count, float base, uint32_t color, int add);

#define EVS_TEXT_CENTER 1
#define EVS_TEXT_RIGHT 2
// 400 is regular, 500 medium, 600 semibold, 700 bold.
void evs_draw_text(EVSWindow *window, const uint16_t *text, float x, float y, float width, float height, float size,
                   int weight, int flags, uint32_t color);
float evs_text_width(EVSWindow *window, const uint16_t *text, float size, int weight);
// A picture (one level, 8 bits) drawn into a rectangle, with rounded corners if asked.
void evs_draw_texture(EVSWindow *window, EVSTexture *texture, float x, float y, float width, float height, float radius,
                      float opacity);
void evs_draw_clip(EVSWindow *window, float x, float y, float width, float height);
void evs_draw_unclip(EVSWindow *window);

// Menus. Flags of an item:
#define EVS_MENU_CHECKED 1
#define EVS_MENU_DISABLED 2
EVSMenu *evs_menu_create(int popup);
void evs_menu_add(EVSMenu *menu, int command, const uint16_t *title, int flags);
void evs_menu_add_separator(EVSMenu *menu);
// The submenu becomes part of the menu.
void evs_menu_add_submenu(EVSMenu *menu, const uint16_t *title, EVSMenu *submenu);
void evs_menu_destroy(EVSMenu *menu);
// The window's menu bar, which the window then owns.
void evs_window_set_menu(EVSWindow *window, EVSMenu *menu);
// Shows a menu at a place in the window and waits. The command chosen, or 0.
int evs_menu_popup(EVSWindow *window, EVSMenu *menu, float x, float y);

typedef struct {
    int modifiers;
    // A virtual-key code.
    int key;
    int command;
} EVSShortcut;
void evs_window_set_shortcuts(EVSWindow *window, const EVSShortcut *shortcuts, int count);

// Windows' own dialogs. `kinds` names the files to show, as "Pictures|*.jpg;*.png|All files|*.*".
// The paths chosen come back as UTF-16, each ended by a zero; the result is how many.
int evs_dialog_open(EVSWindow *window, const uint16_t *title, const uint16_t *kinds, int many, uint16_t *paths, int capacity);
// 1 with the path when a place was chosen. `kind` is which of the kinds, from 0, in and out.
int evs_dialog_save(EVSWindow *window, const uint16_t *title, const uint16_t *name, const uint16_t *kinds, int *kind,
                    uint16_t *path, int capacity);
// 1 for OK or Yes. `buttons`: 0 OK, 1 OK and Cancel, 2 Yes and No.
int evs_dialog_message(EVSWindow *window, const uint16_t *title, const uint16_t *text, int warning, int buttons);
// Shows a file in its folder.
void evs_shell_reveal(const uint16_t *path);

// MARK: Sound

// The PC's sound output, for a clip's sound. Everything about one output happens on
// one thread, the one that opened it.
typedef struct EVSAudioOut EVSAudioOut;

// Opens the output the person has chosen in Windows, for 32-bit float samples with the
// channels side by side at `rate` and `channels`; Windows brings them into the form of
// the device. NULL when the PC has no sound output or it cannot be used.
EVSAudioOut *evs_audio_open(int rate, int channels, char *message, int messageSize);
void evs_audio_close(EVSAudioOut *audio);
// How many frames can be written now without waiting.
int evs_audio_room(EVSAudioOut *audio);
// Hands over `frames` frames; returns how many were taken.
int evs_audio_write(EVSAudioOut *audio, const float *samples, int frames);
// Starts playing what was written. 1 when it worked.
int evs_audio_start(EVSAudioOut *audio);
// Stops, and lets go of what was written and not yet played.
void evs_audio_stop(EVSAudioOut *audio);
// Seconds of sound that have come out of the device since the last start: the clock a
// picture goes by. Negative when the device has gone.
double evs_audio_played(EVSAudioOut *audio);

// While `on`, waits on this PC are measured to the millisecond, which showing frames at
// their moment needs. Calls with 1 and with 0 come in pairs.
void evs_timer_fine(int on);
// Seconds on a clock that never jumps.
double evs_clock_seconds(void);

int evs_clipboard_set(EVSWindow *window, const uint16_t *text);
// How many UTF-16 units were read, without the zero at the end.
int evs_clipboard_get(EVSWindow *window, uint16_t *text, int capacity);

#ifdef __cplusplus
}
#endif

#endif
