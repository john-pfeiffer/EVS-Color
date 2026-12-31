// What the Direct3D layer keeps for a device, a texture and a shader. For the parts of
// this library only: the window draws with the same device.
#ifndef EVS_GPU_H
#define EVS_GPU_H

#include "evswin.h"

#ifdef _WIN32

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <d3d11.h>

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

#endif
#endif
