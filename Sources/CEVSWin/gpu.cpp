// Direct3D 11: a device, textures, pixel shaders, and passes drawn with them.
#include "evswin.h"

#ifdef _WIN32

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <d3d11.h>
#include <d3d11shader.h>
#include <d3dcompiler.h>
#include <dxgi.h>
#include <stdio.h>
#include <string.h>

#include "com.h"

struct EVSGpu {
    Com<ID3D11Device> device;
    Com<ID3D11DeviceContext> context;
    Com<ID3D11VertexShader> vertex;
    Com<ID3D11SamplerState> sampler;
    Com<ID3D11RasterizerState> raster;
    Com<ID3D11Buffer> uniforms;
    UINT uniformBytes = 0;
    Com<ID3D11Buffer> marks;
    Com<ID3D11ShaderResourceView> marksView;
    UINT markRows = 0;
    bool software = false;
};

struct EVSTexture {
    Com<ID3D11Resource> resource;
    Com<ID3D11ShaderResourceView> view;
    Com<ID3D11RenderTargetView> target;
    DXGI_FORMAT format = DXGI_FORMAT_UNKNOWN;
    int width = 0, height = 0, depth = 0;
    int pixelBytes = 0;
    int levels = 1;
    // Which level of the picture this is, for a texture made by evs_texture_level.
    int level = 0;
};

struct EVSShader {
    Com<ID3D11PixelShader> pixel;
    int uniformBytes = 0;
};

static void say(char *message, int size, const char *text) {
    if (message && size > 0) {
        snprintf(message, (size_t)size, "%s", text ? text : "");
    }
}

static void sayResult(char *message, int size, const char *what, HRESULT result) {
    if (message && size > 0) {
        snprintf(message, (size_t)size, "%s (0x%08lx)", what, (unsigned long)result);
    }
}

static DXGI_FORMAT dxgiFormat(EVSFormat format, int *pixelBytes) {
    switch (format) {
    case EVSFormatRGBA8: *pixelBytes = 4; return DXGI_FORMAT_R8G8B8A8_UNORM;
    case EVSFormatRGBA16Float: *pixelBytes = 8; return DXGI_FORMAT_R16G16B16A16_FLOAT;
    case EVSFormatRGBA32Float: *pixelBytes = 16; return DXGI_FORMAT_R32G32B32A32_FLOAT;
    case EVSFormatR16: *pixelBytes = 2; return DXGI_FORMAT_R16_UNORM;
    case EVSFormatRG16: *pixelBytes = 4; return DXGI_FORMAT_R16G16_UNORM;
    case EVSFormatBGRA8: *pixelBytes = 4; return DXGI_FORMAT_B8G8R8A8_UNORM;
    case EVSFormatRG32Float: *pixelBytes = 8; return DXGI_FORMAT_R32G32_FLOAT;
    case EVSFormatRGBA16: *pixelBytes = 8; return DXGI_FORMAT_R16G16B16A16_UNORM;
    }
    *pixelBytes = 0;
    return DXGI_FORMAT_UNKNOWN;
}

static HRESULT compile(const char *source, const char *entry, const char *profile, ID3DBlob **code, char *message, int messageSize) {
    Com<ID3DBlob> errors;
    // The same arithmetic as the reference pipeline on the CPU, as far as that goes.
    HRESULT result = D3DCompile(source, strlen(source), entry, nullptr, nullptr, entry, profile,
                                D3DCOMPILE_IEEE_STRICTNESS | D3DCOMPILE_OPTIMIZATION_LEVEL2, 0, code, errors.put());
    if (FAILED(result)) {
        if (errors) {
            say(message, messageSize, (const char *)errors->GetBufferPointer());
        } else {
            sayResult(message, messageSize, "the shader compiler failed", result);
        }
    }
    return result;
}

EVSGpu *evs_gpu_create(int software, const char *vertexSource, const char *vertexEntry, char *message, int messageSize) {
    say(message, messageSize, "");
    EVSGpu *gpu = new EVSGpu();
    const D3D_FEATURE_LEVEL levels[] = { D3D_FEATURE_LEVEL_11_0 };
    const UINT flags = D3D11_CREATE_DEVICE_BGRA_SUPPORT;
    HRESULT result = E_FAIL;
    if (!software) {
        result = D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr, flags, levels, 1, D3D11_SDK_VERSION,
                                   gpu->device.put(), nullptr, gpu->context.put());
    }
    if (FAILED(result)) {
        gpu->software = true;
        result = D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_WARP, nullptr, flags, levels, 1, D3D11_SDK_VERSION,
                                   gpu->device.put(), nullptr, gpu->context.put());
    }
    if (FAILED(result)) {
        sayResult(message, messageSize, "Direct3D 11 could not be started", result);
        delete gpu;
        return nullptr;
    }

    Com<ID3DBlob> code;
    if (FAILED(compile(vertexSource, vertexEntry, "vs_5_0", code.put(), message, messageSize))) {
        delete gpu;
        return nullptr;
    }
    result = gpu->device->CreateVertexShader(code->GetBufferPointer(), code->GetBufferSize(), nullptr, gpu->vertex.put());

    D3D11_SAMPLER_DESC sampler = {};
    sampler.Filter = D3D11_FILTER_MIN_MAG_MIP_LINEAR;
    sampler.AddressU = sampler.AddressV = sampler.AddressW = D3D11_TEXTURE_ADDRESS_CLAMP;
    sampler.MaxLOD = D3D11_FLOAT32_MAX;
    sampler.MaxAnisotropy = 1;
    sampler.ComparisonFunc = D3D11_COMPARISON_NEVER;
    if (SUCCEEDED(result)) {
        result = gpu->device->CreateSamplerState(&sampler, gpu->sampler.put());
    }

    D3D11_RASTERIZER_DESC raster = {};
    raster.FillMode = D3D11_FILL_SOLID;
    raster.CullMode = D3D11_CULL_NONE;
    raster.DepthClipEnable = TRUE;
    if (SUCCEEDED(result)) {
        result = gpu->device->CreateRasterizerState(&raster, gpu->raster.put());
    }
    if (FAILED(result)) {
        sayResult(message, messageSize, "Direct3D 11 could not be set up", result);
        delete gpu;
        return nullptr;
    }
    return gpu;
}

void evs_gpu_destroy(EVSGpu *gpu) {
    delete gpu;
}

void evs_gpu_describe(EVSGpu *gpu, char *name, int nameSize, int *isSoftware) {
    say(name, nameSize, "");
    if (isSoftware) {
        *isSoftware = gpu && gpu->software ? 1 : 0;
    }
    if (!gpu) {
        return;
    }
    Com<IDXGIDevice> dxgi;
    Com<IDXGIAdapter> adapter;
    DXGI_ADAPTER_DESC description = {};
    if (SUCCEEDED(gpu->device->QueryInterface(__uuidof(IDXGIDevice), (void **)dxgi.put()))
        && SUCCEEDED(dxgi->GetAdapter(adapter.put())) && SUCCEEDED(adapter->GetDesc(&description)) && name && nameSize > 0) {
        WideCharToMultiByte(CP_UTF8, 0, description.Description, -1, name, nameSize, nullptr, nullptr);
        name[nameSize - 1] = 0;
    }
}

EVSShader *evs_shader_create(EVSGpu *gpu, const char *source, const char *entry, char *message, int messageSize) {
    say(message, messageSize, "");
    if (!gpu) {
        return nullptr;
    }
    Com<ID3DBlob> code;
    if (FAILED(compile(source, entry, "ps_5_0", code.put(), message, messageSize))) {
        return nullptr;
    }
    EVSShader *shader = new EVSShader();
    HRESULT result = gpu->device->CreatePixelShader(code->GetBufferPointer(), code->GetBufferSize(), nullptr, shader->pixel.put());
    if (FAILED(result)) {
        sayResult(message, messageSize, "the shader could not be loaded", result);
        delete shader;
        return nullptr;
    }
    Com<ID3D11ShaderReflection> reflection;
    if (SUCCEEDED(D3DReflect(code->GetBufferPointer(), code->GetBufferSize(), __uuidof(ID3D11ShaderReflection), (void **)reflection.put()))) {
        D3D11_SHADER_DESC description = {};
        if (SUCCEEDED(reflection->GetDesc(&description)) && description.ConstantBuffers > 0) {
            D3D11_SHADER_BUFFER_DESC block = {};
            if (SUCCEEDED(reflection->GetConstantBufferByIndex(0)->GetDesc(&block))) {
                shader->uniformBytes = (int)block.Size;
            }
        }
    }
    return shader;
}

int evs_shader_uniform_bytes(const EVSShader *shader) {
    return shader ? shader->uniformBytes : 0;
}

void evs_shader_destroy(EVSShader *shader) {
    delete shader;
}

EVSTexture *evs_texture_create(EVSGpu *gpu, int width, int height, int depth, EVSFormat format, int levels, int renderTarget) {
    if (!gpu || width < 1 || height < 1 || depth < 0 || levels < 0) {
        return nullptr;
    }
    EVSTexture *texture = new EVSTexture();
    texture->format = dxgiFormat(format, &texture->pixelBytes);
    texture->width = width;
    texture->height = height;
    texture->depth = depth;
    HRESULT result;
    if (depth > 0) {
        D3D11_TEXTURE3D_DESC d = {};
        d.Width = (UINT)width;
        d.Height = (UINT)height;
        d.Depth = (UINT)depth;
        d.MipLevels = 1;
        d.Format = texture->format;
        d.Usage = D3D11_USAGE_DEFAULT;
        d.BindFlags = D3D11_BIND_SHADER_RESOURCE;
        Com<ID3D11Texture3D> made;
        result = gpu->device->CreateTexture3D(&d, nullptr, made.put());
        if (SUCCEEDED(result)) {
            texture->resource.reset(made.detach());
        }
    } else {
        int all = 1;
        for (int side = width > height ? width : height; side > 1; side /= 2) {
            all++;
        }
        texture->levels = levels == 0 || levels > all ? all : levels;
        D3D11_TEXTURE2D_DESC d = {};
        d.Width = (UINT)width;
        d.Height = (UINT)height;
        d.MipLevels = (UINT)texture->levels;
        d.ArraySize = 1;
        d.Format = texture->format;
        d.SampleDesc.Count = 1;
        d.Usage = D3D11_USAGE_DEFAULT;
        d.BindFlags = D3D11_BIND_SHADER_RESOURCE;
        // Direct3D fills the smaller levels by drawing them.
        if (renderTarget || texture->levels > 1) {
            d.BindFlags |= D3D11_BIND_RENDER_TARGET;
        }
        if (texture->levels > 1) {
            d.MiscFlags = D3D11_RESOURCE_MISC_GENERATE_MIPS;
        }
        Com<ID3D11Texture2D> made;
        result = gpu->device->CreateTexture2D(&d, nullptr, made.put());
        if (SUCCEEDED(result)) {
            texture->resource.reset(made.detach());
        }
    }
    if (SUCCEEDED(result)) {
        result = gpu->device->CreateShaderResourceView(texture->resource.get(), nullptr, texture->view.put());
    }
    if (SUCCEEDED(result) && renderTarget && depth == 0) {
        D3D11_RENDER_TARGET_VIEW_DESC view = {};
        view.Format = texture->format;
        view.ViewDimension = D3D11_RTV_DIMENSION_TEXTURE2D;
        result = gpu->device->CreateRenderTargetView(texture->resource.get(), &view, texture->target.put());
    }
    if (FAILED(result)) {
        delete texture;
        return nullptr;
    }
    return texture;
}

int evs_texture_levels(const EVSTexture *texture) {
    return texture ? texture->levels : 0;
}

EVSTexture *evs_texture_level(EVSGpu *gpu, EVSTexture *of, int level) {
    if (!gpu || !of || of->depth > 0 || level < 0 || level >= of->levels) {
        return nullptr;
    }
    EVSTexture *texture = new EVSTexture();
    of->resource->AddRef();
    texture->resource.reset(of->resource.get());
    texture->format = of->format;
    texture->pixelBytes = of->pixelBytes;
    texture->width = of->width >> level > 1 ? of->width >> level : 1;
    texture->height = of->height >> level > 1 ? of->height >> level : 1;
    texture->level = of->level + level;

    D3D11_SHADER_RESOURCE_VIEW_DESC read = {};
    read.Format = texture->format;
    read.ViewDimension = D3D11_SRV_DIMENSION_TEXTURE2D;
    read.Texture2D.MostDetailedMip = (UINT)texture->level;
    read.Texture2D.MipLevels = 1;
    HRESULT result = gpu->device->CreateShaderResourceView(texture->resource.get(), &read, texture->view.put());
    if (SUCCEEDED(result) && of->target) {
        D3D11_RENDER_TARGET_VIEW_DESC write = {};
        write.Format = texture->format;
        write.ViewDimension = D3D11_RTV_DIMENSION_TEXTURE2D;
        write.Texture2D.MipSlice = (UINT)texture->level;
        result = gpu->device->CreateRenderTargetView(texture->resource.get(), &write, texture->target.put());
    }
    if (FAILED(result)) {
        delete texture;
        return nullptr;
    }
    return texture;
}

int evs_texture_write(EVSGpu *gpu, EVSTexture *texture, const void *pixels, int rowBytes) {
    if (!gpu || !texture || !pixels) {
        return 0;
    }
    gpu->context->UpdateSubresource(texture->resource.get(), (UINT)texture->level, nullptr, pixels, (UINT)rowBytes,
                                    (UINT)(rowBytes * texture->height));
    return 1;
}

void evs_texture_make_levels(EVSGpu *gpu, EVSTexture *texture) {
    if (gpu && texture && texture->levels > 1) {
        gpu->context->GenerateMips(texture->view.get());
    }
}

int evs_texture_read(EVSGpu *gpu, EVSTexture *texture, void *pixels, int rowBytes) {
    if (!gpu || !texture || !pixels || texture->depth > 0) {
        return 0;
    }
    D3D11_TEXTURE2D_DESC d = {};
    d.Width = (UINT)texture->width;
    d.Height = (UINT)texture->height;
    d.MipLevels = 1;
    d.ArraySize = 1;
    d.Format = texture->format;
    d.SampleDesc.Count = 1;
    d.Usage = D3D11_USAGE_STAGING;
    d.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    Com<ID3D11Texture2D> staging;
    if (FAILED(gpu->device->CreateTexture2D(&d, nullptr, staging.put()))) {
        return 0;
    }
    gpu->context->CopySubresourceRegion(staging.get(), 0, 0, 0, 0, texture->resource.get(), (UINT)texture->level, nullptr);
    D3D11_MAPPED_SUBRESOURCE mapped = {};
    if (FAILED(gpu->context->Map(staging.get(), 0, D3D11_MAP_READ, 0, &mapped))) {
        return 0;
    }
    const size_t wanted = (size_t)texture->width * (size_t)texture->pixelBytes;
    const size_t count = wanted < (size_t)rowBytes ? wanted : (size_t)rowBytes;
    for (int y = 0; y < texture->height; y++) {
        memcpy((uint8_t *)pixels + (size_t)y * (size_t)rowBytes, (const uint8_t *)mapped.pData + (size_t)y * mapped.RowPitch, count);
    }
    gpu->context->Unmap(staging.get(), 0);
    return 1;
}

int evs_texture_width(const EVSTexture *texture) {
    return texture ? texture->width : 0;
}

int evs_texture_height(const EVSTexture *texture) {
    return texture ? texture->height : 0;
}

void evs_texture_destroy(EVSTexture *texture) {
    delete texture;
}

// A buffer the shader reads, made anew when more is needed than it holds.
static bool fill(EVSGpu *gpu, Com<ID3D11Buffer> &buffer, UINT &held, UINT bytes, UINT bind, const void *data, UINT dataBytes) {
    if (!buffer || held < bytes) {
        buffer.reset(nullptr);
        D3D11_BUFFER_DESC d = {};
        d.ByteWidth = (bytes + 15) & ~15u;
        d.Usage = D3D11_USAGE_DYNAMIC;
        d.BindFlags = bind;
        d.CPUAccessFlags = D3D11_CPU_ACCESS_WRITE;
        if (FAILED(gpu->device->CreateBuffer(&d, nullptr, buffer.put()))) {
            return false;
        }
        held = d.ByteWidth;
    }
    D3D11_MAPPED_SUBRESOURCE mapped = {};
    if (FAILED(gpu->context->Map(buffer.get(), 0, D3D11_MAP_WRITE_DISCARD, 0, &mapped))) {
        return false;
    }
    memset(mapped.pData, 0, held);
    if (data && dataBytes > 0) {
        memcpy(mapped.pData, data, dataBytes < held ? dataBytes : held);
    }
    gpu->context->Unmap(buffer.get(), 0);
    return true;
}

int evs_gpu_draw(EVSGpu *gpu, const EVSPass *pass) {
    if (!gpu || !pass || !pass->target || !pass->target->target || !pass->shader) {
        return 0;
    }
    ID3D11DeviceContext *context = gpu->context.get();
    if (!fill(gpu, gpu->uniforms, gpu->uniformBytes, (UINT)(pass->uniformBytes > 16 ? pass->uniformBytes : 16),
              D3D11_BIND_CONSTANT_BUFFER, pass->uniforms, (UINT)pass->uniformBytes)) {
        return 0;
    }
    // The list of marks is always there for a shader to read, if only as one empty row.
    const UINT rows = (UINT)(pass->marks && pass->markRows > 0 ? pass->markRows : 1);
    UINT markBytes = gpu->markRows * 16;
    const bool grows = !gpu->marks || gpu->markRows < rows;
    if (grows) {
        gpu->marksView.reset(nullptr);
        markBytes = 0;
    }
    if (!fill(gpu, gpu->marks, markBytes, (grows ? (rows < 64 ? 64 : rows * 2) : gpu->markRows) * 16, D3D11_BIND_SHADER_RESOURCE,
              pass->marks, pass->marks ? rows * 16 : 0)) {
        return 0;
    }
    if (grows) {
        gpu->markRows = markBytes / 16;
        D3D11_SHADER_RESOURCE_VIEW_DESC view = {};
        view.Format = DXGI_FORMAT_R32G32B32A32_FLOAT;
        view.ViewDimension = D3D11_SRV_DIMENSION_BUFFER;
        view.Buffer.FirstElement = 0;
        view.Buffer.NumElements = gpu->markRows;
        if (FAILED(gpu->device->CreateShaderResourceView(gpu->marks.get(), &view, gpu->marksView.put()))) {
            return 0;
        }
    }

    ID3D11RenderTargetView *target = pass->target->target.get();
    D3D11_VIEWPORT viewport = {};
    viewport.TopLeftX = (FLOAT)pass->x;
    viewport.TopLeftY = (FLOAT)pass->y;
    viewport.Width = (FLOAT)(pass->width > 0 ? pass->width : pass->target->width);
    viewport.Height = (FLOAT)(pass->width > 0 ? pass->height : pass->target->height);
    viewport.MaxDepth = 1;

    ID3D11ShaderResourceView *views[EVS_TEXTURE_SLOTS + 1] = {};
    for (int i = 0; i < EVS_TEXTURE_SLOTS; i++) {
        views[i] = pass->textures[i] ? pass->textures[i]->view.get() : nullptr;
    }
    views[EVS_TEXTURE_SLOTS] = gpu->marksView.get();

    ID3D11Buffer *uniforms = gpu->uniforms.get();
    ID3D11SamplerState *sampler = gpu->sampler.get();
    context->OMSetRenderTargets(1, &target, nullptr);
    context->RSSetViewports(1, &viewport);
    context->RSSetState(gpu->raster.get());
    context->IASetInputLayout(nullptr);
    context->IASetPrimitiveTopology(D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
    context->VSSetShader(gpu->vertex.get(), nullptr, 0);
    context->PSSetShader(pass->shader->pixel.get(), nullptr, 0);
    context->PSSetConstantBuffers(0, 1, &uniforms);
    context->PSSetSamplers(0, 1, &sampler);
    context->PSSetShaderResources(0, EVS_TEXTURE_SLOTS + 1, views);
    context->Draw(3, 0);

    // Nothing stays bound: the next pass may draw into what this one read.
    ID3D11ShaderResourceView *none[EVS_TEXTURE_SLOTS + 1] = {};
    ID3D11RenderTargetView *noTarget = nullptr;
    context->PSSetShaderResources(0, EVS_TEXTURE_SLOTS + 1, none);
    context->OMSetRenderTargets(1, &noTarget, nullptr);
    return 1;
}

#else

EVSGpu *evs_gpu_create(int, const char *, const char *, char *message, int messageSize) {
    if (message && messageSize > 0) {
        message[0] = 0;
    }
    return nullptr;
}
void evs_gpu_destroy(EVSGpu *) {}
void evs_gpu_describe(EVSGpu *, char *name, int nameSize, int *isSoftware) {
    if (name && nameSize > 0) {
        name[0] = 0;
    }
    if (isSoftware) {
        *isSoftware = 0;
    }
}
EVSShader *evs_shader_create(EVSGpu *, const char *, const char *, char *, int) { return nullptr; }
int evs_shader_uniform_bytes(const EVSShader *) { return 0; }
void evs_shader_destroy(EVSShader *) {}
EVSTexture *evs_texture_create(EVSGpu *, int, int, int, EVSFormat, int, int) { return nullptr; }
int evs_texture_levels(const EVSTexture *) { return 0; }
EVSTexture *evs_texture_level(EVSGpu *, EVSTexture *, int) { return nullptr; }
int evs_texture_write(EVSGpu *, EVSTexture *, const void *, int) { return 0; }
void evs_texture_make_levels(EVSGpu *, EVSTexture *) {}
int evs_texture_read(EVSGpu *, EVSTexture *, void *, int) { return 0; }
int evs_texture_width(const EVSTexture *) { return 0; }
int evs_texture_height(const EVSTexture *) { return 0; }
void evs_texture_destroy(EVSTexture *) {}
int evs_gpu_draw(EVSGpu *, const EVSPass *) { return 0; }

#endif
