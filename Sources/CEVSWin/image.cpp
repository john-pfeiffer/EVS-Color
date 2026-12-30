// Photo files through the Windows Imaging Component: JPEG, PNG, TIFF and whatever else
// the PC has a codec for.
#include "evswin.h"

#include <stdlib.h>
#include <string.h>

#ifdef _WIN32

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <wincodec.h>
#include <propidl.h>
#include <stdio.h>

#include "com.h"

static void say(char *message, int size, const char *what, HRESULT result) {
    if (message && size > 0) {
        snprintf(message, (size_t)size, "%s (0x%08lx)", what, (unsigned long)result);
    }
}

// COM for this thread, for as long as one of these lives.
struct ComSession {
    bool started;
    ComSession() { started = SUCCEEDED(CoInitializeEx(nullptr, COINIT_MULTITHREADED)); }
    ~ComSession() {
        if (started) {
            CoUninitialize();
        }
    }
};

static HRESULT makeFactory(IWICImagingFactory **factory) {
    return CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, __uuidof(IWICImagingFactory), (void **)factory);
}

// A line of text from the file's own notes, as UTF-8.
static void readText(IWICMetadataQueryReader *reader, const wchar_t *const *names, int count, char *out, int outSize) {
    out[0] = 0;
    for (int i = 0; i < count && out[0] == 0; i++) {
        PROPVARIANT value;
        PropVariantInit(&value);
        if (SUCCEEDED(reader->GetMetadataByName(names[i], &value))) {
            if (value.vt == VT_LPSTR && value.pszVal) {
                snprintf(out, (size_t)outSize, "%s", value.pszVal);
            } else if (value.vt == VT_LPWSTR && value.pwszVal) {
                WideCharToMultiByte(CP_UTF8, 0, value.pwszVal, -1, out, outSize, nullptr, nullptr);
                out[outSize - 1] = 0;
            }
        }
        PropVariantClear(&value);
    }
}

static int readOrientation(IWICMetadataQueryReader *reader) {
    const wchar_t *const names[] = { L"/app1/ifd/{ushort=274}", L"/ifd/{ushort=274}" };
    for (int i = 0; i < 2; i++) {
        PROPVARIANT value;
        PropVariantInit(&value);
        int found = 0;
        if (SUCCEEDED(reader->GetMetadataByName(names[i], &value)) && value.vt == VT_UI2) {
            found = value.uiVal;
        }
        PropVariantClear(&value);
        if (found >= 1 && found <= 8) {
            return found;
        }
    }
    return 1;
}

static int loadImage(const uint16_t *path, int maxSide, EVSImage *image, char *message, int messageSize) {
    if (message && messageSize > 0) {
        message[0] = 0;
    }
    if (!path || !image) {
        return 0;
    }
    memset(image, 0, sizeof(*image));
    ComSession session;
    Com<IWICImagingFactory> factory;
    HRESULT result = makeFactory(factory.put());
    if (FAILED(result)) {
        say(message, messageSize, "Windows' picture reading could not be started", result);
        return 0;
    }
    Com<IWICBitmapDecoder> decoder;
    result = factory->CreateDecoderFromFilename((const wchar_t *)path, nullptr, GENERIC_READ, WICDecodeMetadataCacheOnDemand, decoder.put());
    if (FAILED(result)) {
        say(message, messageSize, "Windows has no way to read this picture", result);
        return 0;
    }
    Com<IWICBitmapFrameDecode> frame;
    result = decoder->GetFrame(0, frame.put());
    if (FAILED(result)) {
        say(message, messageSize, "the file holds no picture", result);
        return 0;
    }

    int orientation = 1;
    Com<IWICMetadataQueryReader> notes;
    if (SUCCEEDED(frame->GetMetadataQueryReader(notes.put()))) {
        const wchar_t *const makes[] = { L"/app1/ifd/{ushort=271}", L"/ifd/{ushort=271}" };
        const wchar_t *const models[] = { L"/app1/ifd/{ushort=272}", L"/ifd/{ushort=272}" };
        readText(notes.get(), makes, 2, image->make, (int)sizeof(image->make));
        readText(notes.get(), models, 2, image->model, (int)sizeof(image->model));
        orientation = readOrientation(notes.get());
    }

    // 16 bits where the file has them, otherwise 8.
    WICPixelFormatGUID stored = {};
    frame->GetPixelFormat(&stored);
    bool deep = false;
    Com<IWICComponentInfo> info;
    if (SUCCEEDED(factory->CreateComponentInfo(stored, info.put()))) {
        Com<IWICPixelFormatInfo> format;
        UINT bits = 0, channels = 0;
        if (SUCCEEDED(info->QueryInterface(__uuidof(IWICPixelFormatInfo), (void **)format.put()))
            && SUCCEEDED(format->GetBitsPerPixel(&bits)) && SUCCEEDED(format->GetChannelCount(&channels)) && channels > 0) {
            deep = bits / channels > 8;
        }
    }
    // Made smaller first where a small picture is all that is wanted: for a JPEG that is
    // a fraction of the work of reading it whole.
    IWICBitmapSource *first = frame.get();
    Com<IWICBitmapScaler> scaler;
    UINT fullWidth = 0, fullHeight = 0;
    if (maxSide > 0 && SUCCEEDED(frame->GetSize(&fullWidth, &fullHeight))
        && (fullWidth > (UINT)maxSide || fullHeight > (UINT)maxSide)) {
        UINT longest = fullWidth > fullHeight ? fullWidth : fullHeight;
        UINT smallWidth = (UINT)((unsigned long long)fullWidth * (UINT)maxSide / longest);
        UINT smallHeight = (UINT)((unsigned long long)fullHeight * (UINT)maxSide / longest);
        if (smallWidth < 1) smallWidth = 1;
        if (smallHeight < 1) smallHeight = 1;
        if (SUCCEEDED(factory->CreateBitmapScaler(scaler.put()))
            && SUCCEEDED(scaler->Initialize(frame.get(), smallWidth, smallHeight, WICBitmapInterpolationModeFant))) {
            first = scaler.get();
        }
    }
    Com<IWICFormatConverter> converter;
    result = factory->CreateFormatConverter(converter.put());
    if (SUCCEEDED(result)) {
        result = converter->Initialize(first, deep ? GUID_WICPixelFormat64bppRGBA : GUID_WICPixelFormat32bppRGBA,
                                       WICBitmapDitherTypeNone, nullptr, 0.0, WICBitmapPaletteTypeCustom);
    }
    if (FAILED(result)) {
        say(message, messageSize, "the picture could not be converted", result);
        return 0;
    }

    // Upright, as the camera held it.
    WICBitmapTransformOptions turn = WICBitmapTransformRotate0;
    switch (orientation) {
    case 2: turn = WICBitmapTransformFlipHorizontal; break;
    case 3: turn = WICBitmapTransformRotate180; break;
    case 4: turn = WICBitmapTransformFlipVertical; break;
    case 5: turn = (WICBitmapTransformOptions)(WICBitmapTransformRotate270 | WICBitmapTransformFlipVertical); break;
    case 6: turn = WICBitmapTransformRotate90; break;
    case 7: turn = (WICBitmapTransformOptions)(WICBitmapTransformRotate90 | WICBitmapTransformFlipVertical); break;
    case 8: turn = WICBitmapTransformRotate270; break;
    default: break;
    }
    Com<IWICBitmapFlipRotator> rotator;
    IWICBitmapSource *source = converter.get();
    if (turn != WICBitmapTransformRotate0) {
        // Turning reads the picture out of order, which wants it in memory first.
        Com<IWICBitmap> held;
        result = factory->CreateBitmapFromSource(converter.get(), WICBitmapCacheOnLoad, held.put());
        if (SUCCEEDED(result)) {
            result = factory->CreateBitmapFlipRotator(rotator.put());
        }
        if (SUCCEEDED(result)) {
            result = rotator->Initialize(held.get(), turn);
        }
        if (FAILED(result)) {
            say(message, messageSize, "the picture could not be turned upright", result);
            return 0;
        }
        source = rotator.get();
    }

    UINT width = 0, height = 0;
    result = source->GetSize(&width, &height);
    if (FAILED(result) || width == 0 || height == 0 || width > 65535 || height > 65535) {
        say(message, messageSize, "the picture has no usable size", result);
        return 0;
    }
    const UINT pixelBytes = deep ? 8 : 4;
    const UINT rowBytes = width * pixelBytes;
    const size_t total = (size_t)rowBytes * height;
    void *pixels = malloc(total);
    if (!pixels) {
        say(message, messageSize, "not enough memory for the picture", E_OUTOFMEMORY);
        return 0;
    }
    // In bands, which keeps each request well inside what one call can carry.
    const UINT band = 256;
    for (UINT y = 0; y < height && SUCCEEDED(result); y += band) {
        WICRect part = { 0, (INT)y, (INT)width, (INT)(height - y < band ? height - y : band) };
        result = source->CopyPixels(&part, rowBytes, rowBytes * (UINT)part.Height, (BYTE *)pixels + (size_t)y * rowBytes);
    }
    if (FAILED(result)) {
        free(pixels);
        say(message, messageSize, "the picture could not be read", result);
        return 0;
    }
    image->width = (int)width;
    image->height = (int)height;
    image->bits = deep ? 16 : 8;
    image->pixels = pixels;
    return 1;
}

int evs_image_load(const uint16_t *path, EVSImage *image, char *message, int messageSize) {
    return loadImage(path, 0, image, message, messageSize);
}

int evs_image_load_small(const uint16_t *path, int maxSide, EVSImage *image, char *message, int messageSize) {
    return loadImage(path, maxSide, image, message, messageSize);
}

int evs_image_save(const uint16_t *path, EVSFileType type, int width, int height, const uint16_t *pixels, float quality,
                   char *message, int messageSize) {
    if (message && messageSize > 0) {
        message[0] = 0;
    }
    if (!path || !pixels || width < 1 || height < 1) {
        return 0;
    }
    ComSession session;
    Com<IWICImagingFactory> factory;
    HRESULT result = makeFactory(factory.put());
    if (FAILED(result)) {
        say(message, messageSize, "Windows' picture writing could not be started", result);
        return 0;
    }
    const GUID *container = type == EVSFilePNG ? &GUID_ContainerFormatPng : type == EVSFileTIFF ? &GUID_ContainerFormatTiff : &GUID_ContainerFormatJpeg;
    Com<IWICStream> stream;
    Com<IWICBitmapEncoder> encoder;
    Com<IWICBitmapFrameEncode> frame;
    Com<IPropertyBag2> properties;
    result = factory->CreateStream(stream.put());
    if (SUCCEEDED(result)) {
        result = stream->InitializeFromFilename((const wchar_t *)path, GENERIC_WRITE);
    }
    if (SUCCEEDED(result)) {
        result = factory->CreateEncoder(*container, nullptr, encoder.put());
    }
    if (SUCCEEDED(result)) {
        result = encoder->Initialize(stream.get(), WICBitmapEncoderNoCache);
    }
    if (SUCCEEDED(result)) {
        result = encoder->CreateNewFrame(frame.put(), properties.put());
    }
    if (SUCCEEDED(result) && type == EVSFileJPEG && properties) {
        PROPBAG2 option = {};
        wchar_t name[] = L"ImageQuality";
        option.pstrName = name;
        VARIANT value;
        VariantInit(&value);
        value.vt = VT_R4;
        value.fltVal = quality < 0 ? 0 : quality > 1 ? 1 : quality;
        properties->Write(1, &option, &value);
    }
    if (SUCCEEDED(result)) {
        result = frame->Initialize(properties.get());
    }
    if (SUCCEEDED(result)) {
        result = frame->SetSize((UINT)width, (UINT)height);
    }
    if (SUCCEEDED(result)) {
        result = frame->SetResolution(72.0, 72.0);
    }
    if (FAILED(result)) {
        say(message, messageSize, "the picture file could not be started", result);
        return 0;
    }

    // The file gets three channels: 8 bits for JPEG, 16 for the others.
    const bool deep = type != EVSFileJPEG;
    WICPixelFormatGUID format = deep ? GUID_WICPixelFormat48bppRGB : GUID_WICPixelFormat24bppBGR;
    const WICPixelFormatGUID wanted = format;
    result = frame->SetPixelFormat(&format);
    if (SUCCEEDED(result) && !IsEqualGUID(format, wanted)) {
        result = E_FAIL;
    }
    const UINT rowBytes = (UINT)width * (deep ? 6 : 3);
    BYTE *row = (BYTE *)malloc(rowBytes);
    if (!row) {
        result = E_OUTOFMEMORY;
    }
    for (int y = 0; y < height && SUCCEEDED(result); y++) {
        const uint16_t *from = pixels + (size_t)y * (size_t)width * 4;
        if (deep) {
            uint16_t *to = (uint16_t *)row;
            for (int x = 0; x < width; x++) {
                to[x * 3] = from[x * 4];
                to[x * 3 + 1] = from[x * 4 + 1];
                to[x * 3 + 2] = from[x * 4 + 2];
            }
        } else {
            for (int x = 0; x < width; x++) {
                // 16 bits to 8, rounded: 65535 / 255 is 257.
                row[x * 3] = (BYTE)((from[x * 4 + 2] + 128) / 257);
                row[x * 3 + 1] = (BYTE)((from[x * 4 + 1] + 128) / 257);
                row[x * 3 + 2] = (BYTE)((from[x * 4] + 128) / 257);
            }
        }
        result = frame->WritePixels(1, rowBytes, rowBytes, row);
    }
    free(row);
    if (SUCCEEDED(result)) {
        result = frame->Commit();
    }
    if (SUCCEEDED(result)) {
        result = encoder->Commit();
    }
    if (FAILED(result)) {
        say(message, messageSize, "the picture could not be written", result);
        return 0;
    }
    return 1;
}

#else

int evs_image_load(const uint16_t *, EVSImage *image, char *message, int messageSize) {
    if (image) {
        memset(image, 0, sizeof(*image));
    }
    if (message && messageSize > 0) {
        message[0] = 0;
    }
    return 0;
}

int evs_image_load_small(const uint16_t *path, int, EVSImage *image, char *message, int messageSize) {
    return evs_image_load(path, image, message, messageSize);
}

int evs_image_save(const uint16_t *, EVSFileType, int, int, const uint16_t *, float, char *message, int messageSize) {
    if (message && messageSize > 0) {
        message[0] = 0;
    }
    return 0;
}

#endif

void evs_image_free(EVSImage *image) {
    if (image) {
        free(image->pixels);
        image->pixels = nullptr;
    }
}
