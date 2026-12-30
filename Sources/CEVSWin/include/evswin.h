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
    EVSFormatRGBA16 = 7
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

#ifdef __cplusplus
}
#endif

#endif
