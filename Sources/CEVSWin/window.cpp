// The app's window: events in, and drawing out with Direct2D and DirectWrite on the same
// Direct3D device as the picture.
#include "evswin.h"

#ifdef _WIN32

#include "gpu.h"

#include <d2d1_1.h>
#include <dwrite.h>
#include <dxgi1_2.h>
#include <dwmapi.h>
#include <shellapi.h>
#include <shlobj.h>
#include <shobjidl.h>
#include <windowsx.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

struct EVSMenu {
    HMENU handle = nullptr;
};

static const int kEvents = 512;
static const int kFormats = 24;
static const int kHeld = 64;

struct TextFormat {
    Com<IDWriteTextFormat> format;
    int size4 = 0;
    int weight = 0;
    int flags = 0;
};

struct EVSWindow {
    HWND hwnd = nullptr;
    EVSGpu *gpu = nullptr;
    Com<IDXGISwapChain1> swapChain;
    Com<ID2D1Factory1> factory;
    Com<ID2D1Device> device;
    Com<ID2D1DeviceContext> context;
    Com<ID2D1Bitmap1> target;
    Com<ID2D1SolidColorBrush> brush;
    Com<IDWriteFactory> write;
    TextFormat formats[kFormats];
    int formatCount = 0;
    // Pictures wrapped for one frame's drawing.
    ID2D1Bitmap1 *held[kHeld] = {};
    int heldCount = 0;

    EVSEvent events[kEvents];
    int first = 0, count = 0;
    bool quit = false;
    bool drawing = false;
    bool tracking = false;
    bool timerQueued = false;
    bool wakeQueued = false;
    /// Whether keys and the pointer are looked for before anything else, this turn.
    bool inputFirst = true;
    bool busy = false;
    int layers = 0;

    float scale = 1;
    int pixelWidth = 0, pixelHeight = 0;
    int minWidth = 0, minHeight = 0;

    EVSPaint paint = nullptr;
    void *paintContext = nullptr;
    HACCEL shortcuts = nullptr;
    wchar_t *dropped = nullptr;
    int droppedCount = 0;
    // The menu bar's own font, made for the screen the window is on.
    HFONT menuFont = nullptr;
    float menuFontScale = 0;
    // What the window was before it took the whole screen.
    bool fullScreen = false;
    LONG_PTR savedStyle = 0;
    WINDOWPLACEMENT savedPlacement = {};
    HMENU savedMenu = nullptr;
};

static void say(char *message, int size, const char *what, HRESULT result) {
    if (message && size > 0) {
        snprintf(message, (size_t)size, "%s (0x%08lx)", what, (unsigned long)result);
    }
}

static D2D1_COLOR_F color(uint32_t rgba) {
    D2D1_COLOR_F c;
    c.r = (float)((rgba >> 24) & 255) / 255.0f;
    c.g = (float)((rgba >> 16) & 255) / 255.0f;
    c.b = (float)((rgba >> 8) & 255) / 255.0f;
    c.a = (float)(rgba & 255) / 255.0f;
    return c;
}

static void push(EVSWindow *window, const EVSEvent &event) {
    if (window->count == kEvents) {
        // Full: the oldest gives way, which is a pointer position nobody acted on.
        int gone = window->events[window->first].kind;
        if (gone == EVSEventWake) {
            window->wakeQueued = false;
        } else if (gone == EVSEventTimer) {
            window->timerQueued = false;
        }
        window->first = (window->first + 1) % kEvents;
        window->count--;
    }
    window->events[(window->first + window->count) % kEvents] = event;
    window->count++;
}

static int modifiers() {
    int m = 0;
    if (GetKeyState(VK_SHIFT) < 0) m |= EVS_MODIFIER_SHIFT;
    if (GetKeyState(VK_CONTROL) < 0) m |= EVS_MODIFIER_CONTROL;
    if (GetKeyState(VK_MENU) < 0) m |= EVS_MODIFIER_ALT;
    return m;
}

static float windowScale(HWND hwnd) {
    // In Windows 10 and later; asked for by name so older headers do.
    typedef UINT(WINAPI * DpiForWindow)(HWND);
    static DpiForWindow dpiForWindow = (DpiForWindow)(void *)GetProcAddress(GetModuleHandleW(L"user32.dll"), "GetDpiForWindow");
    UINT dpi = dpiForWindow ? dpiForWindow(hwnd) : 96;
    return dpi > 0 ? (float)dpi / 96.0f : 1.0f;
}

static void releaseTarget(EVSWindow *window) {
    if (window->context) {
        window->context->SetTarget(nullptr);
    }
    window->target.reset(nullptr);
}

static HRESULT makeTarget(EVSWindow *window) {
    Com<IDXGISurface> surface;
    HRESULT result = window->swapChain->GetBuffer(0, __uuidof(IDXGISurface), (void **)surface.put());
    if (FAILED(result)) {
        return result;
    }
    D2D1_BITMAP_PROPERTIES1 properties = {};
    properties.pixelFormat.format = DXGI_FORMAT_B8G8R8A8_UNORM;
    properties.pixelFormat.alphaMode = D2D1_ALPHA_MODE_IGNORE;
    properties.dpiX = properties.dpiY = 96.0f * window->scale;
    properties.bitmapOptions = (D2D1_BITMAP_OPTIONS)(D2D1_BITMAP_OPTIONS_TARGET | D2D1_BITMAP_OPTIONS_CANNOT_DRAW);
    result = window->context->CreateBitmapFromDxgiSurface(surface.get(), &properties, window->target.put());
    if (SUCCEEDED(result)) {
        window->context->SetTarget(window->target.get());
        window->context->SetDpi(96.0f * window->scale, 96.0f * window->scale);
    }
    return result;
}

static void resize(EVSWindow *window) {
    RECT client = {};
    GetClientRect(window->hwnd, &client);
    int width = client.right - client.left, height = client.bottom - client.top;
    if (width < 1 || height < 1 || !window->swapChain) {
        return;
    }
    float scale = windowScale(window->hwnd);
    if (width == window->pixelWidth && height == window->pixelHeight && scale == window->scale && window->target) {
        return;
    }
    window->pixelWidth = width;
    window->pixelHeight = height;
    window->scale = scale;
    releaseTarget(window);
    window->gpu->context->ClearState();
    window->swapChain->ResizeBuffers(0, (UINT)width, (UINT)height, DXGI_FORMAT_UNKNOWN, 0);
    makeTarget(window);
}

static void pointerEvent(EVSWindow *window, EVSEventKind kind, LPARAM lParam, int button, int clicks) {
    EVSEvent event = {};
    event.kind = kind;
    event.x = (float)GET_X_LPARAM(lParam) / window->scale;
    event.y = (float)GET_Y_LPARAM(lParam) / window->scale;
    event.button = button;
    event.clicks = clicks;
    event.modifiers = modifiers();
    push(window, event);
}

// MARK: A dark menu bar
//
// Windows draws a menu bar light whatever the app looks like. It does tell the window
// when the bar and its titles are to be drawn, with messages it has never documented but
// has sent since Windows Vista; where they do not come, the bar stays light.

static const UINT kDrawMenuBar = 0x0091;
static const UINT kDrawMenuItem = 0x0092;

struct MenuBarDrawing {
    HMENU menu;
    HDC dc;
    DWORD flags;
};

struct MenuItemDrawing {
    DRAWITEMSTRUCT item;
    MenuBarDrawing bar;
    int position;
};

static const COLORREF kMenuBack = RGB(0x10, 0x10, 0x10);
static const COLORREF kMenuHot = RGB(0x2E, 0x2E, 0x2E);
static const COLORREF kMenuOpen = RGB(0x3E, 0x3E, 0x3E);
static const COLORREF kMenuText = RGB(0xD2, 0xD2, 0xD2);
static const COLORREF kMenuTextQuiet = RGB(0x62, 0x62, 0x62);

static void fill(HDC dc, const RECT &area, COLORREF with) {
    COLORREF before = SetBkColor(dc, with);
    ExtTextOutW(dc, 0, 0, ETO_OPAQUE, &area, L"", 0, nullptr);
    SetBkColor(dc, before);
}

static HFONT menuFont(EVSWindow *window) {
    if (window->menuFont && window->menuFontScale == window->scale) {
        return window->menuFont;
    }
    if (window->menuFont) {
        DeleteObject(window->menuFont);
        window->menuFont = nullptr;
    }
    NONCLIENTMETRICSW metrics = {};
    metrics.cbSize = sizeof(metrics);
    typedef BOOL(WINAPI * ForDpi)(UINT, UINT, PVOID, UINT, UINT);
    ForDpi forDpi = (ForDpi)(void *)GetProcAddress(GetModuleHandleW(L"user32.dll"), "SystemParametersInfoForDpi");
    BOOL known = forDpi ? forDpi(SPI_GETNONCLIENTMETRICS, sizeof(metrics), &metrics, 0, (UINT)(window->scale * 96 + 0.5f))
                        : SystemParametersInfoW(SPI_GETNONCLIENTMETRICS, sizeof(metrics), &metrics, 0);
    if (known) {
        window->menuFont = CreateFontIndirectW(&metrics.lfMenuFont);
        window->menuFontScale = window->scale;
    }
    return window->menuFont;
}

/// The line Windows leaves under the menu bar, in the bar's colour.
static void coverMenuLine(HWND hwnd) {
    MENUBARINFO info = {};
    info.cbSize = sizeof(info);
    if (!GetMenuBarInfo(hwnd, OBJID_MENU, 0, &info)) {
        return;
    }
    RECT client;
    GetClientRect(hwnd, &client);
    MapWindowPoints(hwnd, nullptr, (POINT *)&client, 2);
    RECT frame;
    GetWindowRect(hwnd, &frame);
    OffsetRect(&client, -frame.left, -frame.top);
    RECT line = client;
    line.bottom = line.top;
    line.top -= 1;
    HDC dc = GetWindowDC(hwnd);
    fill(dc, line, kMenuBack);
    ReleaseDC(hwnd, dc);
}

/// Popup menus dark too, where Windows can: asked of the theme library by number, as it
/// has no name there (Windows 10 of 2019 and later).
static void preferDarkMenus() {
    typedef LONG(WINAPI * GetVersion)(OSVERSIONINFOW *);
    HMODULE system = GetModuleHandleW(L"ntdll.dll");
    GetVersion getVersion = system ? (GetVersion)(void *)GetProcAddress(system, "RtlGetVersion") : nullptr;
    OSVERSIONINFOW version = {};
    version.dwOSVersionInfoSize = sizeof(version);
    if (!getVersion || getVersion(&version) != 0 || version.dwMajorVersion < 10 || version.dwBuildNumber < 18362) {
        return;
    }
    HMODULE theme = LoadLibraryExW(L"uxtheme.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
    if (!theme) {
        return;
    }
    typedef int(WINAPI * SetPreferredAppMode)(int);
    typedef void(WINAPI * FlushMenuThemes)(void);
    SetPreferredAppMode setMode = (SetPreferredAppMode)(void *)GetProcAddress(theme, MAKEINTRESOURCEA(135));
    FlushMenuThemes flush = (FlushMenuThemes)(void *)GetProcAddress(theme, MAKEINTRESOURCEA(136));
    if (setMode) {
        setMode(2); // dark, whatever Windows itself is set to: the app is dark
    }
    if (flush) {
        flush();
    }
}

static LRESULT CALLBACK windowProcedure(HWND hwnd, UINT message, WPARAM wParam, LPARAM lParam) {
    EVSWindow *window = (EVSWindow *)GetWindowLongPtrW(hwnd, GWLP_USERDATA);
    if (!window) {
        return DefWindowProcW(hwnd, message, wParam, lParam);
    }
    switch (message) {
    case kDrawMenuBar: {
        const MenuBarDrawing *drawing = (const MenuBarDrawing *)lParam;
        MENUBARINFO info = {};
        info.cbSize = sizeof(info);
        if (!drawing || !GetMenuBarInfo(hwnd, OBJID_MENU, 0, &info)) {
            break;
        }
        RECT frame;
        GetWindowRect(hwnd, &frame);
        RECT bar = info.rcBar;
        OffsetRect(&bar, -frame.left, -frame.top);
        fill(drawing->dc, bar, kMenuBack);
        return 0;
    }
    case kDrawMenuItem: {
        MenuItemDrawing *drawing = (MenuItemDrawing *)lParam;
        if (!drawing) {
            break;
        }
        wchar_t title[128] = {};
        MENUITEMINFOW info = {};
        info.cbSize = sizeof(info);
        info.fMask = MIIM_STRING;
        info.dwTypeData = title;
        info.cch = 127;
        GetMenuItemInfoW(drawing->bar.menu, (UINT)drawing->position, TRUE, &info);
        UINT state = drawing->item.itemState;
        bool quiet = (state & (ODS_GRAYED | ODS_DISABLED | ODS_INACTIVE)) != 0;
        COLORREF back = (state & ODS_SELECTED) ? kMenuOpen : (state & ODS_HOTLIGHT) ? kMenuHot : kMenuBack;
        HDC dc = drawing->bar.dc;
        fill(dc, drawing->item.rcItem, back);
        HFONT font = menuFont(window);
        HGDIOBJ before = font ? SelectObject(dc, font) : nullptr;
        int mode = SetBkMode(dc, TRANSPARENT);
        COLORREF text = SetTextColor(dc, quiet ? kMenuTextQuiet : kMenuText);
        UINT format = DT_CENTER | DT_SINGLELINE | DT_VCENTER;
        if (state & ODS_NOACCEL) {
            format |= DT_HIDEPREFIX;
        }
        DrawTextW(dc, title, -1, &drawing->item.rcItem, format);
        SetTextColor(dc, text);
        SetBkMode(dc, mode);
        if (before) {
            SelectObject(dc, before);
        }
        return 0;
    }
    case WM_NCPAINT:
    case WM_NCACTIVATE: {
        LRESULT result = DefWindowProcW(hwnd, message, wParam, lParam);
        coverMenuLine(hwnd);
        return result;
    }
    case WM_CLOSE: {
        EVSEvent event = {};
        event.kind = EVSEventClose;
        push(window, event);
        return 0;
    }
    case WM_DESTROY:
        return 0;
    case WM_ERASEBKGND:
        return 1;
    case WM_PAINT:
        ValidateRect(hwnd, nullptr);
        if (window->paint && !window->drawing) {
            window->paint(window->paintContext);
        }
        return 0;
    case WM_SIZE:
        if (wParam != SIZE_MINIMIZED) {
            resize(window);
            EVSEvent event = {};
            event.kind = EVSEventResize;
            push(window, event);
            InvalidateRect(hwnd, nullptr, FALSE);
        }
        return 0;
    case 0x02E0: { // WM_DPICHANGED
        const RECT *suggested = (const RECT *)lParam;
        SetWindowPos(hwnd, nullptr, suggested->left, suggested->top, suggested->right - suggested->left,
                     suggested->bottom - suggested->top, SWP_NOZORDER | SWP_NOACTIVATE);
        resize(window);
        InvalidateRect(hwnd, nullptr, FALSE);
        return 0;
    }
    case WM_GETMINMAXINFO: {
        MINMAXINFO *info = (MINMAXINFO *)lParam;
        // The smallest size is given for what the app draws in; the frame comes on top.
        RECT frame = { 0, 0, (LONG)((float)window->minWidth * window->scale), (LONG)((float)window->minHeight * window->scale) };
        AdjustWindowRectEx(&frame, (DWORD)GetWindowLongPtrW(hwnd, GWL_STYLE), GetMenu(hwnd) != nullptr,
                           (DWORD)GetWindowLongPtrW(hwnd, GWL_EXSTYLE));
        info->ptMinTrackSize.x = frame.right - frame.left;
        info->ptMinTrackSize.y = frame.bottom - frame.top;
        return 0;
    }
    case WM_MOUSEMOVE:
        if (!window->tracking) {
            TRACKMOUSEEVENT track = {};
            track.cbSize = sizeof(track);
            track.dwFlags = TME_LEAVE;
            track.hwndTrack = hwnd;
            TrackMouseEvent(&track);
            window->tracking = true;
        }
        // Of a run of moves only the last matters.
        if (window->count > 0) {
            EVSEvent &last = window->events[(window->first + window->count - 1) % kEvents];
            if (last.kind == EVSEventMouseMove) {
                last.x = (float)GET_X_LPARAM(lParam) / window->scale;
                last.y = (float)GET_Y_LPARAM(lParam) / window->scale;
                last.modifiers = modifiers();
                return 0;
            }
        }
        pointerEvent(window, EVSEventMouseMove, lParam, 0, 0);
        return 0;
    case WM_MOUSELEAVE: {
        window->tracking = false;
        EVSEvent event = {};
        event.kind = EVSEventMouseLeave;
        push(window, event);
        return 0;
    }
    case WM_LBUTTONDOWN:
    case WM_LBUTTONDBLCLK:
        SetCapture(hwnd);
        pointerEvent(window, EVSEventMouseDown, lParam, 0, message == WM_LBUTTONDBLCLK ? 2 : 1);
        return 0;
    case WM_LBUTTONUP:
        ReleaseCapture();
        pointerEvent(window, EVSEventMouseUp, lParam, 0, 1);
        return 0;
    case WM_RBUTTONDOWN:
        pointerEvent(window, EVSEventMouseDown, lParam, 1, 1);
        return 0;
    case WM_RBUTTONUP:
        pointerEvent(window, EVSEventMouseUp, lParam, 1, 1);
        return 0;
    case WM_MBUTTONDOWN:
        pointerEvent(window, EVSEventMouseDown, lParam, 2, 1);
        return 0;
    case WM_MBUTTONUP:
        pointerEvent(window, EVSEventMouseUp, lParam, 2, 1);
        return 0;
    case WM_MOUSEWHEEL: {
        // The wheel says where the pointer is on the screen, not in the window.
        POINT at = { GET_X_LPARAM(lParam), GET_Y_LPARAM(lParam) };
        ScreenToClient(hwnd, &at);
        EVSEvent event = {};
        event.kind = EVSEventMouseWheel;
        event.x = (float)at.x / window->scale;
        event.y = (float)at.y / window->scale;
        event.delta = (float)GET_WHEEL_DELTA_WPARAM(wParam) / (float)WHEEL_DELTA;
        event.modifiers = modifiers();
        push(window, event);
        return 0;
    }
    case WM_KEYDOWN:
    case WM_SYSKEYDOWN: {
        EVSEvent event = {};
        event.kind = EVSEventKeyDown;
        event.code = (int)wParam;
        event.clicks = (lParam & 0x40000000) ? 1 : 0;
        event.modifiers = modifiers();
        push(window, event);
        if (message == WM_SYSKEYDOWN) {
            break;
        }
        return 0;
    }
    case WM_KEYUP: {
        EVSEvent event = {};
        event.kind = EVSEventKeyUp;
        event.code = (int)wParam;
        event.modifiers = modifiers();
        push(window, event);
        return 0;
    }
    case WM_APP + 1:
        if (!window->wakeQueued) {
            window->wakeQueued = true;
            EVSEvent event = {};
            event.kind = EVSEventWake;
            push(window, event);
        }
        return 0;
    case WM_SETCURSOR:
        if (window->busy && LOWORD(lParam) == HTCLIENT) {
            SetCursor(LoadCursorW(nullptr, (LPCWSTR)IDC_WAIT));
            return TRUE;
        }
        break;
    case WM_CHAR:
        if (wParam >= 32 && wParam != 127) {
            EVSEvent event = {};
            event.kind = EVSEventCharacter;
            event.code = (int)wParam;
            event.modifiers = modifiers();
            push(window, event);
        }
        return 0;
    case WM_COMMAND:
        if (lParam == 0) {
            EVSEvent event = {};
            event.kind = EVSEventCommand;
            event.code = (int)LOWORD(wParam);
            push(window, event);
            return 0;
        }
        break;
    case WM_TIMER:
        if (!window->timerQueued) {
            window->timerQueued = true;
            EVSEvent event = {};
            event.kind = EVSEventTimer;
            push(window, event);
        }
        return 0;
    case WM_DROPFILES: {
        HDROP drop = (HDROP)wParam;
        UINT files = DragQueryFileW(drop, 0xFFFFFFFF, nullptr, 0);
        size_t total = 1;
        for (UINT i = 0; i < files; i++) {
            total += DragQueryFileW(drop, i, nullptr, 0) + 1;
        }
        free(window->dropped);
        window->dropped = (wchar_t *)calloc(total, sizeof(wchar_t));
        window->droppedCount = 0;
        if (window->dropped) {
            wchar_t *at = window->dropped;
            for (UINT i = 0; i < files; i++) {
                UINT length = DragQueryFileW(drop, i, at, (UINT)(total - (size_t)(at - window->dropped)));
                at += length + 1;
                window->droppedCount++;
            }
        }
        DragFinish(drop);
        EVSEvent event = {};
        event.kind = EVSEventDropFiles;
        push(window, event);
        return 0;
    }
    default:
        break;
    }
    return DefWindowProcW(hwnd, message, wParam, lParam);
}

EVSWindow *evs_window_create(EVSGpu *gpu, const uint16_t *title, int width, int height, int minWidth, int minHeight,
                             char *message, int messageSize) {
    if (message && messageSize > 0) {
        message[0] = 0;
    }
    if (!gpu) {
        return nullptr;
    }
    // Sharp on a dense screen, and told when the window moves to another one.
    typedef BOOL(WINAPI * SetAwareness)(HANDLE);
    SetAwareness setAwareness = (SetAwareness)(void *)GetProcAddress(GetModuleHandleW(L"user32.dll"), "SetProcessDpiAwarenessContext");
    if (setAwareness) {
        setAwareness((HANDLE)(INT_PTR)-4); // per monitor, version 2
    }
    // The file dialogs want this thread's COM set up this way.
    CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE);
    preferDarkMenus();

    HINSTANCE instance = GetModuleHandleW(nullptr);
    WNDCLASSEXW windowClass = {};
    windowClass.cbSize = sizeof(windowClass);
    windowClass.style = CS_DBLCLKS;
    windowClass.lpfnWndProc = windowProcedure;
    windowClass.hInstance = instance;
    windowClass.hCursor = LoadCursorW(nullptr, (LPCWSTR)IDC_ARROW);
    windowClass.hIcon = LoadIconW(instance, MAKEINTRESOURCEW(1));
    windowClass.lpszClassName = L"EVSColorWindow";
    RegisterClassExW(&windowClass);

    EVSWindow *window = new EVSWindow();
    window->gpu = gpu;
    window->minWidth = minWidth;
    window->minHeight = minHeight;
    window->hwnd = CreateWindowExW(0, windowClass.lpszClassName, (const wchar_t *)title, WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN,
                                   CW_USEDEFAULT, CW_USEDEFAULT, CW_USEDEFAULT, CW_USEDEFAULT, nullptr, nullptr, instance, nullptr);
    if (!window->hwnd) {
        say(message, messageSize, "the window could not be made", HRESULT_FROM_WIN32(GetLastError()));
        delete window;
        return nullptr;
    }
    SetWindowLongPtrW(window->hwnd, GWLP_USERDATA, (LONG_PTR)window);
    window->scale = windowScale(window->hwnd);
    // A dark title bar, where Windows has one.
    BOOL dark = TRUE;
    DwmSetWindowAttribute(window->hwnd, 20, &dark, sizeof(dark));
    DragAcceptFiles(window->hwnd, TRUE);

    // The size asked for is that of what the app draws in.
    RECT frame = { 0, 0, (LONG)((float)width * window->scale), (LONG)((float)height * window->scale) };
    AdjustWindowRectEx(&frame, WS_OVERLAPPEDWINDOW, TRUE, 0);
    SetWindowPos(window->hwnd, nullptr, 0, 0, frame.right - frame.left, frame.bottom - frame.top, SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);

    Com<IDXGIDevice> dxgiDevice;
    Com<IDXGIAdapter> adapter;
    Com<IDXGIFactory2> dxgiFactory;
    HRESULT result = gpu->device->QueryInterface(__uuidof(IDXGIDevice), (void **)dxgiDevice.put());
    if (SUCCEEDED(result)) {
        result = dxgiDevice->GetAdapter(adapter.put());
    }
    if (SUCCEEDED(result)) {
        result = adapter->GetParent(__uuidof(IDXGIFactory2), (void **)dxgiFactory.put());
    }
    if (SUCCEEDED(result)) {
        DXGI_SWAP_CHAIN_DESC1 d = {};
        d.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
        d.SampleDesc.Count = 1;
        d.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
        d.BufferCount = 2;
        d.Scaling = DXGI_SCALING_NONE;
        d.SwapEffect = DXGI_SWAP_EFFECT_FLIP_SEQUENTIAL;
        d.AlphaMode = DXGI_ALPHA_MODE_IGNORE;
        result = dxgiFactory->CreateSwapChainForHwnd(gpu->device.get(), window->hwnd, &d, nullptr, nullptr, window->swapChain.put());
    }
    if (SUCCEEDED(result)) {
        dxgiFactory->MakeWindowAssociation(window->hwnd, DXGI_MWA_NO_ALT_ENTER);
        D2D1_FACTORY_OPTIONS options = {};
        result = D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, __uuidof(ID2D1Factory1), &options, (void **)window->factory.put());
    }
    if (SUCCEEDED(result)) {
        result = window->factory->CreateDevice(dxgiDevice.get(), window->device.put());
    }
    if (SUCCEEDED(result)) {
        result = window->device->CreateDeviceContext(D2D1_DEVICE_CONTEXT_OPTIONS_NONE, window->context.put());
    }
    if (SUCCEEDED(result)) {
        result = window->context->CreateSolidColorBrush(color(0xFFFFFFFF), window->brush.put());
    }
    if (SUCCEEDED(result)) {
        result = DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED, __uuidof(IDWriteFactory), (IUnknown **)window->write.put());
    }
    if (SUCCEEDED(result)) {
        RECT client = {};
        GetClientRect(window->hwnd, &client);
        window->pixelWidth = client.right - client.left;
        window->pixelHeight = client.bottom - client.top;
        result = makeTarget(window);
    }
    if (FAILED(result)) {
        say(message, messageSize, "the window's drawing could not be set up", result);
        evs_window_destroy(window);
        return nullptr;
    }
    return window;
}

void evs_window_destroy(EVSWindow *window) {
    if (!window) {
        return;
    }
    for (int i = 0; i < window->heldCount; i++) {
        window->held[i]->Release();
    }
    releaseTarget(window);
    if (window->shortcuts) {
        DestroyAcceleratorTable(window->shortcuts);
    }
    if (window->menuFont) {
        DeleteObject(window->menuFont);
    }
    if (window->savedMenu) {
        DestroyMenu(window->savedMenu);
    }
    if (window->hwnd) {
        SetWindowLongPtrW(window->hwnd, GWLP_USERDATA, 0);
        DestroyWindow(window->hwnd);
    }
    free(window->dropped);
    delete window;
}

void evs_window_show(EVSWindow *window) {
    if (window) {
        ShowWindow(window->hwnd, SW_SHOWNORMAL);
        UpdateWindow(window->hwnd);
        SetForegroundWindow(window->hwnd);
    }
}

void evs_window_set_title(EVSWindow *window, const uint16_t *title) {
    if (window && title) {
        SetWindowTextW(window->hwnd, (const wchar_t *)title);
    }
}

void evs_window_size(EVSWindow *window, float *width, float *height, float *scale) {
    if (width) *width = window ? (float)window->pixelWidth / window->scale : 0;
    if (height) *height = window ? (float)window->pixelHeight / window->scale : 0;
    if (scale) *scale = window ? window->scale : 1;
}

void evs_window_on_paint(EVSWindow *window, EVSPaint paint, void *context) {
    if (window) {
        window->paint = paint;
        window->paintContext = context;
    }
}

void evs_window_invalidate(EVSWindow *window) {
    if (window) {
        InvalidateRect(window->hwnd, nullptr, FALSE);
    }
}

void evs_window_wake(EVSWindow *window) {
    if (window && window->hwnd) {
        PostMessageW(window->hwnd, WM_APP + 1, 0, 0);
    }
}

void evs_window_origin(EVSWindow *window, int *x, int *y) {
    POINT at = { 0, 0 };
    if (window) {
        ClientToScreen(window->hwnd, &at);
    }
    if (x) *x = at.x;
    if (y) *y = at.y;
}

/// An icon of `side` pixels from a picture file, or NULL.
static HICON iconFrom(const uint16_t *path, int side) {
    EVSImage image = {};
    if (!evs_image_load_small(path, side, &image, nullptr, 0) || !image.pixels || image.width < 1 || image.height < 1) {
        evs_image_free(&image);
        return nullptr;
    }
    BITMAPV5HEADER header = {};
    header.bV5Size = sizeof(header);
    header.bV5Width = image.width;
    // Rows from the top.
    header.bV5Height = -image.height;
    header.bV5Planes = 1;
    header.bV5BitCount = 32;
    header.bV5Compression = BI_BITFIELDS;
    header.bV5RedMask = 0x00FF0000;
    header.bV5GreenMask = 0x0000FF00;
    header.bV5BlueMask = 0x000000FF;
    header.bV5AlphaMask = 0xFF000000;
    void *bits = nullptr;
    HDC screen = GetDC(nullptr);
    HBITMAP colour = CreateDIBSection(screen, (BITMAPINFO *)&header, DIB_RGB_COLORS, &bits, nullptr, 0);
    ReleaseDC(nullptr, screen);
    HICON icon = nullptr;
    if (colour && bits) {
        uint8_t *to = (uint8_t *)bits;
        size_t count = (size_t)image.width * (size_t)image.height;
        for (size_t i = 0; i < count; i++) {
            uint8_t r, g, b, a;
            if (image.bits == 16) {
                const uint16_t *from = (const uint16_t *)image.pixels + i * 4;
                r = (uint8_t)(from[0] >> 8);
                g = (uint8_t)(from[1] >> 8);
                b = (uint8_t)(from[2] >> 8);
                a = (uint8_t)(from[3] >> 8);
            } else {
                const uint8_t *from = (const uint8_t *)image.pixels + i * 4;
                r = from[0];
                g = from[1];
                b = from[2];
                a = from[3];
            }
            to[i * 4] = b;
            to[i * 4 + 1] = g;
            to[i * 4 + 2] = r;
            to[i * 4 + 3] = a;
        }
        HBITMAP mask = CreateBitmap(image.width, image.height, 1, 1, nullptr);
        ICONINFO parts = {};
        parts.fIcon = TRUE;
        parts.hbmColor = colour;
        parts.hbmMask = mask;
        icon = mask ? CreateIconIndirect(&parts) : nullptr;
        if (mask) {
            DeleteObject(mask);
        }
    }
    if (colour) {
        DeleteObject(colour);
    }
    evs_image_free(&image);
    return icon;
}

void evs_window_set_icon(EVSWindow *window, const uint16_t *path) {
    if (!window || !window->hwnd || !path) {
        return;
    }
    // The small one is for the title bar; the taskbar and Alt+Tab take the large one
    // and bring it to their size, so it has pixels to spare.
    int titleSide = GetSystemMetrics(SM_CXSMICON);
    int taskbarSide = GetSystemMetrics(SM_CXICON) * 2;
    HICON forTitle = iconFrom(path, titleSide > 0 ? titleSide : 16);
    HICON forTaskbar = iconFrom(path, taskbarSide > 0 ? (taskbarSide < 256 ? taskbarSide : 256) : 64);
    if (forTitle) {
        SendMessageW(window->hwnd, WM_SETICON, ICON_SMALL, (LPARAM)forTitle);
    }
    if (forTaskbar) {
        SendMessageW(window->hwnd, WM_SETICON, ICON_BIG, (LPARAM)forTaskbar);
    }
}

void evs_window_set_busy(EVSWindow *window, int busy) {
    if (window) {
        window->busy = busy != 0;
        SetCursor(LoadCursorW(nullptr, (LPCWSTR)(busy ? IDC_WAIT : IDC_ARROW)));
    }
}

void evs_window_set_fullscreen(EVSWindow *window, int fullScreen) {
    if (!window || (fullScreen != 0) == window->fullScreen) {
        return;
    }
    HWND hwnd = window->hwnd;
    if (fullScreen) {
        MONITORINFO monitor = {};
        monitor.cbSize = sizeof(monitor);
        if (!GetMonitorInfoW(MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST), &monitor)) {
            return;
        }
        window->savedStyle = GetWindowLongPtrW(hwnd, GWL_STYLE);
        window->savedPlacement.length = sizeof(WINDOWPLACEMENT);
        GetWindowPlacement(hwnd, &window->savedPlacement);
        window->savedMenu = GetMenu(hwnd);
        window->fullScreen = true;
        SetMenu(hwnd, nullptr);
        SetWindowLongPtrW(hwnd, GWL_STYLE, (window->savedStyle & ~(LONG_PTR)WS_OVERLAPPEDWINDOW) | WS_POPUP);
        SetWindowPos(hwnd, HWND_TOP, monitor.rcMonitor.left, monitor.rcMonitor.top, monitor.rcMonitor.right - monitor.rcMonitor.left,
                     monitor.rcMonitor.bottom - monitor.rcMonitor.top, SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
    } else {
        window->fullScreen = false;
        SetWindowLongPtrW(hwnd, GWL_STYLE, window->savedStyle);
        SetMenu(hwnd, window->savedMenu);
        window->savedMenu = nullptr;
        SetWindowPlacement(hwnd, &window->savedPlacement);
        SetWindowPos(hwnd, nullptr, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
    }
}

int evs_window_next_event(EVSWindow *window, EVSEvent *event, int wait) {
    if (!window || !event) {
        return 0;
    }
    for (;;) {
        if (window->count > 0) {
            *event = window->events[window->first];
            window->first = (window->first + 1) % kEvents;
            window->count--;
            if (event->kind == EVSEventTimer) {
                window->timerQueued = false;
            }
            if (event->kind == EVSEventWake) {
                window->wakeQueued = false;
            }
            return 1;
        }
        if (window->quit) {
            return 0;
        }
        MSG message;
        // Windows hands out what was posted before keys and the pointer. A clip whose
        // frames come as fast as they can be drawn posts one wake after another, and
        // would keep Space waiting until it ends. So keys and the pointer are looked
        // for first, and after one of them anything else has its turn: neither waits
        // for more than one of the other.
        bool input = false;
        if (window->inputFirst) {
            input = PeekMessageW(&message, nullptr, WM_KEYFIRST, WM_MOUSELAST, PM_REMOVE)
                || PeekMessageW(&message, nullptr, WM_NCMOUSEMOVE, WM_NCXBUTTONDBLCLK, PM_REMOVE);
        }
        window->inputFirst = !input;
        if (input) {
            // Taken above.
        } else if (wait) {
            if (GetMessageW(&message, nullptr, 0, 0) <= 0) {
                window->quit = true;
                return 0;
            }
        } else if (!PeekMessageW(&message, nullptr, 0, 0, PM_REMOVE)) {
            memset(event, 0, sizeof(*event));
            return 1;
        } else if (message.message == WM_QUIT) {
            window->quit = true;
            return 0;
        }
        if (!window->shortcuts || !TranslateAcceleratorW(window->hwnd, window->shortcuts, &message)) {
            TranslateMessage(&message);
            DispatchMessageW(&message);
        }
    }
}

void evs_window_set_timer(EVSWindow *window, int milliseconds) {
    if (!window) {
        return;
    }
    if (milliseconds > 0) {
        SetTimer(window->hwnd, 1, (UINT)milliseconds, nullptr);
    } else {
        KillTimer(window->hwnd, 1);
    }
}

void evs_window_quit(EVSWindow *window) {
    if (window) {
        window->quit = true;
        PostQuitMessage(0);
    }
}

int evs_window_dropped_count(EVSWindow *window) {
    return window ? window->droppedCount : 0;
}

int evs_window_dropped_file(EVSWindow *window, int index, uint16_t *path, int capacity) {
    if (!window || !window->dropped || !path || capacity < 1 || index < 0 || index >= window->droppedCount) {
        return 0;
    }
    const wchar_t *at = window->dropped;
    for (int i = 0; i < index; i++) {
        at += wcslen(at) + 1;
    }
    size_t length = wcslen(at);
    if (length + 1 > (size_t)capacity) {
        return 0;
    }
    memcpy(path, at, (length + 1) * sizeof(wchar_t));
    return (int)length;
}

// ---------------------------------------------------------------- drawing

int evs_draw_begin(EVSWindow *window, uint32_t background) {
    if (!window || !window->target || window->drawing) {
        return 0;
    }
    window->drawing = true;
    window->layers = 0;
    window->context->BeginDraw();
    window->context->SetTransform(D2D1::Matrix3x2F::Identity());
    window->context->Clear(color(background));
    return 1;
}

int evs_draw_end(EVSWindow *window, int present) {
    if (!window || !window->drawing) {
        return 0;
    }
    HRESULT result = window->context->EndDraw();
    for (int i = 0; i < window->heldCount; i++) {
        window->held[i]->Release();
    }
    window->heldCount = 0;
    window->drawing = false;
    if (SUCCEEDED(result) && present) {
        result = window->swapChain->Present(1, 0);
    }
    return SUCCEEDED(result) ? 1 : 0;
}

static D2D1_RECT_F rect(float x, float y, float width, float height) {
    D2D1_RECT_F r = { x, y, x + width, y + height };
    return r;
}

void evs_draw_rect(EVSWindow *window, float x, float y, float width, float height, float radius, uint32_t rgba) {
    if (!window || !window->drawing) {
        return;
    }
    window->brush->SetColor(color(rgba));
    if (radius > 0) {
        D2D1_ROUNDED_RECT rounded = { rect(x, y, width, height), radius, radius };
        window->context->FillRoundedRectangle(&rounded, window->brush.get());
    } else {
        D2D1_RECT_F r = rect(x, y, width, height);
        window->context->FillRectangle(&r, window->brush.get());
    }
}

void evs_draw_frame(EVSWindow *window, float x, float y, float width, float height, float radius, float line, uint32_t rgba) {
    if (!window || !window->drawing) {
        return;
    }
    window->brush->SetColor(color(rgba));
    // The line runs inside the rectangle given.
    float half = line / 2;
    D2D1_ROUNDED_RECT rounded = { rect(x + half, y + half, width - line, height - line), radius > half ? radius - half : 0,
                                  radius > half ? radius - half : 0 };
    if (radius > 0) {
        window->context->DrawRoundedRectangle(&rounded, window->brush.get(), line, nullptr);
    } else {
        window->context->DrawRectangle(&rounded.rect, window->brush.get(), line, nullptr);
    }
}

void evs_draw_line(EVSWindow *window, float x0, float y0, float x1, float y1, float line, uint32_t rgba) {
    if (!window || !window->drawing) {
        return;
    }
    window->brush->SetColor(color(rgba));
    D2D1_POINT_2F a = { x0, y0 }, b = { x1, y1 };
    window->context->DrawLine(a, b, window->brush.get(), line, nullptr);
}

void evs_draw_ellipse(EVSWindow *window, float x, float y, float radiusX, float radiusY, uint32_t rgba) {
    if (!window || !window->drawing) {
        return;
    }
    window->brush->SetColor(color(rgba));
    D2D1_ELLIPSE ellipse = { { x, y }, radiusX, radiusY };
    window->context->FillEllipse(&ellipse, window->brush.get());
}

void evs_draw_area(EVSWindow *window, const float *points, int count, float base, uint32_t rgba, int add) {
    if (!window || !window->drawing || !points || count < 2) {
        return;
    }
    Com<ID2D1PathGeometry> path;
    Com<ID2D1GeometrySink> sink;
    if (FAILED(window->factory->CreatePathGeometry(path.put())) || FAILED(path->Open(sink.put()))) {
        return;
    }
    D2D1_POINT_2F start = { points[0], base };
    sink->BeginFigure(start, D2D1_FIGURE_BEGIN_FILLED);
    for (int i = 0; i < count; i++) {
        D2D1_POINT_2F at = { points[i * 2], points[i * 2 + 1] };
        sink->AddLine(at);
    }
    D2D1_POINT_2F end = { points[(count - 1) * 2], base };
    sink->AddLine(end);
    sink->EndFigure(D2D1_FIGURE_END_CLOSED);
    sink->Close();
    window->brush->SetColor(color(rgba));
    if (add) {
        window->context->SetPrimitiveBlend(D2D1_PRIMITIVE_BLEND_ADD);
    }
    window->context->FillGeometry(path.get(), window->brush.get(), nullptr);
    if (add) {
        window->context->SetPrimitiveBlend(D2D1_PRIMITIVE_BLEND_SOURCE_OVER);
    }
}

static IDWriteTextFormat *textFormat(EVSWindow *window, float size, int weight, int flags) {
    int size4 = (int)(size * 4 + 0.5f);
    for (int i = 0; i < window->formatCount; i++) {
        TextFormat &held = window->formats[i];
        if (held.size4 == size4 && held.weight == weight && held.flags == flags) {
            return held.format.get();
        }
    }
    int slot = window->formatCount < kFormats ? window->formatCount++ : 0;
    TextFormat &made = window->formats[slot];
    made.size4 = size4;
    made.weight = weight;
    made.flags = flags;
    if (FAILED(window->write->CreateTextFormat(L"Segoe UI", nullptr, (DWRITE_FONT_WEIGHT)weight, DWRITE_FONT_STYLE_NORMAL,
                                               DWRITE_FONT_STRETCH_NORMAL, size, L"en-us", made.format.put()))) {
        made.size4 = 0;
        return nullptr;
    }
    made.format->SetTextAlignment(flags & EVS_TEXT_CENTER ? DWRITE_TEXT_ALIGNMENT_CENTER
                                  : flags & EVS_TEXT_RIGHT ? DWRITE_TEXT_ALIGNMENT_TRAILING : DWRITE_TEXT_ALIGNMENT_LEADING);
    made.format->SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
    made.format->SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP);
    // Text that does not fit ends in an ellipsis.
    Com<IDWriteInlineObject> sign;
    if (SUCCEEDED(window->write->CreateEllipsisTrimmingSign(made.format.get(), sign.put()))) {
        DWRITE_TRIMMING trimming = { DWRITE_TRIMMING_GRANULARITY_CHARACTER, 0, 0 };
        made.format->SetTrimming(&trimming, sign.get());
    }
    return made.format.get();
}

void evs_draw_text(EVSWindow *window, const uint16_t *text, float x, float y, float width, float height, float size,
                   int weight, int flags, uint32_t rgba) {
    if (!window || !window->drawing || !text) {
        return;
    }
    IDWriteTextFormat *format = textFormat(window, size, weight, flags);
    if (!format) {
        return;
    }
    window->brush->SetColor(color(rgba));
    D2D1_RECT_F r = rect(x, y, width, height);
    window->context->DrawText((const wchar_t *)text, (UINT32)wcslen((const wchar_t *)text), format, &r, window->brush.get(),
                              D2D1_DRAW_TEXT_OPTIONS_CLIP, DWRITE_MEASURING_MODE_NATURAL);
}

float evs_text_width(EVSWindow *window, const uint16_t *text, float size, int weight) {
    if (!window || !text) {
        return 0;
    }
    IDWriteTextFormat *format = textFormat(window, size, weight, 0);
    Com<IDWriteTextLayout> layout;
    if (!format || FAILED(window->write->CreateTextLayout((const wchar_t *)text, (UINT32)wcslen((const wchar_t *)text), format,
                                                          100000.0f, 1000.0f, layout.put()))) {
        return 0;
    }
    DWRITE_TEXT_METRICS metrics = {};
    layout->GetMetrics(&metrics);
    return metrics.widthIncludingTrailingWhitespace;
}

void evs_draw_texture(EVSWindow *window, EVSTexture *texture, float x, float y, float width, float height, float radius,
                      float opacity) {
    if (!window || !window->drawing || !texture || window->heldCount >= kHeld) {
        return;
    }
    Com<IDXGISurface> surface;
    if (FAILED(texture->resource->QueryInterface(__uuidof(IDXGISurface), (void **)surface.put()))) {
        return;
    }
    D2D1_BITMAP_PROPERTIES1 properties = {};
    properties.pixelFormat.format = texture->format;
    properties.pixelFormat.alphaMode = D2D1_ALPHA_MODE_IGNORE;
    properties.dpiX = properties.dpiY = 96.0f;
    ID2D1Bitmap1 *bitmap = nullptr;
    if (FAILED(window->context->CreateBitmapFromDxgiSurface(surface.get(), &properties, &bitmap))) {
        return;
    }
    // Kept until the frame is drawn: Direct2D draws later than it is told to.
    window->held[window->heldCount++] = bitmap;
    D2D1_RECT_F to = rect(x, y, width, height);
    Com<ID2D1RoundedRectangleGeometry> shape;
    bool rounded = false;
    if (radius > 0) {
        D2D1_ROUNDED_RECT r = { to, radius, radius };
        if (SUCCEEDED(window->factory->CreateRoundedRectangleGeometry(&r, shape.put()))) {
            D2D1_LAYER_PARAMETERS layer = D2D1::LayerParameters(D2D1::InfiniteRect(), shape.get());
            window->context->PushLayer(&layer, nullptr);
            rounded = true;
        }
    }
    window->context->DrawBitmap(bitmap, &to, opacity, D2D1_INTERPOLATION_MODE_LINEAR, nullptr, nullptr);
    if (rounded) {
        window->context->PopLayer();
    }
}

void evs_draw_clip(EVSWindow *window, float x, float y, float width, float height) {
    if (window && window->drawing) {
        D2D1_RECT_F r = rect(x, y, width, height);
        window->context->PushAxisAlignedClip(&r, D2D1_ANTIALIAS_MODE_ALIASED);
        window->layers++;
    }
}

void evs_draw_unclip(EVSWindow *window) {
    if (window && window->drawing && window->layers > 0) {
        window->context->PopAxisAlignedClip();
        window->layers--;
    }
}

// ---------------------------------------------------------------- menus

EVSMenu *evs_menu_create(int popup) {
    EVSMenu *menu = new EVSMenu();
    menu->handle = popup ? CreatePopupMenu() : CreateMenu();
    return menu;
}

void evs_menu_add(EVSMenu *menu, int command, const uint16_t *title, int flags) {
    if (menu && title) {
        UINT state = MF_STRING;
        if (flags & EVS_MENU_CHECKED) state |= MF_CHECKED;
        if (flags & EVS_MENU_DISABLED) state |= MF_GRAYED;
        AppendMenuW(menu->handle, state, (UINT_PTR)command, (const wchar_t *)title);
    }
}

void evs_menu_add_separator(EVSMenu *menu) {
    if (menu) {
        AppendMenuW(menu->handle, MF_SEPARATOR, 0, nullptr);
    }
}

void evs_menu_add_submenu(EVSMenu *menu, const uint16_t *title, EVSMenu *submenu) {
    if (menu && submenu && title) {
        AppendMenuW(menu->handle, MF_POPUP, (UINT_PTR)submenu->handle, (const wchar_t *)title);
        // The menu it went into lets go of it.
        submenu->handle = nullptr;
        delete submenu;
    }
}

void evs_menu_destroy(EVSMenu *menu) {
    if (menu) {
        if (menu->handle) {
            DestroyMenu(menu->handle);
        }
        delete menu;
    }
}

void evs_window_set_menu(EVSWindow *window, EVSMenu *menu) {
    if (!window || !menu) {
        return;
    }
    if (window->fullScreen) {
        // Kept for when the window has its bar again.
        if (window->savedMenu) {
            DestroyMenu(window->savedMenu);
        }
        window->savedMenu = menu->handle;
        menu->handle = nullptr;
        delete menu;
        return;
    }
    HMENU old = GetMenu(window->hwnd);
    SetMenu(window->hwnd, menu->handle);
    if (old) {
        DestroyMenu(old);
    }
    menu->handle = nullptr;
    delete menu;
    DrawMenuBar(window->hwnd);
}

int evs_menu_popup(EVSWindow *window, EVSMenu *menu, float x, float y) {
    if (!window || !menu) {
        return 0;
    }
    POINT at = { (LONG)(x * window->scale), (LONG)(y * window->scale) };
    ClientToScreen(window->hwnd, &at);
    // Without this a click outside the menu would not close it.
    SetForegroundWindow(window->hwnd);
    int chosen = (int)TrackPopupMenuEx(menu->handle, TPM_RETURNCMD | TPM_NONOTIFY | TPM_LEFTALIGN | TPM_TOPALIGN | TPM_RIGHTBUTTON,
                                       at.x, at.y, window->hwnd, nullptr);
    evs_menu_destroy(menu);
    return chosen;
}

void evs_window_set_shortcuts(EVSWindow *window, const EVSShortcut *shortcuts, int count) {
    if (!window) {
        return;
    }
    if (window->shortcuts) {
        DestroyAcceleratorTable(window->shortcuts);
        window->shortcuts = nullptr;
    }
    if (!shortcuts || count < 1) {
        return;
    }
    ACCEL *table = (ACCEL *)calloc((size_t)count, sizeof(ACCEL));
    if (!table) {
        return;
    }
    for (int i = 0; i < count; i++) {
        BYTE flags = FVIRTKEY;
        if (shortcuts[i].modifiers & EVS_MODIFIER_SHIFT) flags |= FSHIFT;
        if (shortcuts[i].modifiers & EVS_MODIFIER_CONTROL) flags |= FCONTROL;
        if (shortcuts[i].modifiers & EVS_MODIFIER_ALT) flags |= FALT;
        table[i].fVirt = flags;
        table[i].key = (WORD)shortcuts[i].key;
        table[i].cmd = (WORD)shortcuts[i].command;
    }
    window->shortcuts = CreateAcceleratorTableW(table, count);
    free(table);
}

// ---------------------------------------------------------------- dialogs

// "Pictures|*.jpg;*.png|All files|*.*" as the list Windows wants. The strings point into
// `copy`, which the caller frees.
static int fileKinds(const uint16_t *kinds, wchar_t **copy, COMDLG_FILTERSPEC *list, int capacity) {
    *copy = nullptr;
    if (!kinds) {
        return 0;
    }
    size_t length = wcslen((const wchar_t *)kinds);
    wchar_t *text = (wchar_t *)calloc(length + 1, sizeof(wchar_t));
    if (!text) {
        return 0;
    }
    memcpy(text, kinds, length * sizeof(wchar_t));
    *copy = text;
    int count = 0;
    wchar_t *at = text;
    while (*at && count < capacity) {
        wchar_t *name = at;
        while (*at && *at != L'|') at++;
        if (!*at) break;
        *at++ = 0;
        wchar_t *pattern = at;
        while (*at && *at != L'|') at++;
        if (*at) *at++ = 0;
        list[count].pszName = name;
        list[count].pszSpec = pattern;
        count++;
    }
    return count;
}

static bool itemPath(IShellItem *item, uint16_t *path, int capacity, int *used) {
    wchar_t *name = nullptr;
    if (FAILED(item->GetDisplayName(SIGDN_FILESYSPATH, &name)) || !name) {
        return false;
    }
    size_t length = wcslen(name);
    bool fits = *used + (int)length + 1 < capacity;
    if (fits) {
        memcpy(path + *used, name, (length + 1) * sizeof(wchar_t));
        *used += (int)length + 1;
    }
    CoTaskMemFree(name);
    return fits;
}

int evs_dialog_open(EVSWindow *window, const uint16_t *title, const uint16_t *kinds, int many, uint16_t *paths, int capacity) {
    if (!paths || capacity < 2) {
        return 0;
    }
    paths[0] = 0;
    Com<IFileOpenDialog> dialog;
    if (FAILED(CoCreateInstance(CLSID_FileOpenDialog, nullptr, CLSCTX_INPROC_SERVER, __uuidof(IFileOpenDialog), (void **)dialog.put()))) {
        return 0;
    }
    COMDLG_FILTERSPEC list[8];
    wchar_t *copy = nullptr;
    int count = fileKinds(kinds, &copy, list, 8);
    if (count > 0) {
        dialog->SetFileTypes((UINT)count, list);
    }
    if (title) {
        dialog->SetTitle((const wchar_t *)title);
    }
    FILEOPENDIALOGOPTIONS options = 0;
    dialog->GetOptions(&options);
    if (many) {
        options |= FOS_ALLOWMULTISELECT;
    }
    dialog->SetOptions(options | FOS_FORCEFILESYSTEM | FOS_FILEMUSTEXIST);
    int found = 0, used = 0;
    if (SUCCEEDED(dialog->Show(window ? window->hwnd : nullptr))) {
        Com<IShellItemArray> items;
        DWORD chosen = 0;
        if (SUCCEEDED(dialog->GetResults(items.put())) && SUCCEEDED(items->GetCount(&chosen))) {
            for (DWORD i = 0; i < chosen; i++) {
                Com<IShellItem> item;
                if (SUCCEEDED(items->GetItemAt(i, item.put())) && itemPath(item.get(), paths, capacity, &used)) {
                    found++;
                }
            }
        }
    }
    paths[used] = 0;
    free(copy);
    return found;
}

int evs_dialog_save(EVSWindow *window, const uint16_t *title, const uint16_t *name, const uint16_t *kinds, int *kind,
                    uint16_t *path, int capacity) {
    if (!path || capacity < 2) {
        return 0;
    }
    path[0] = 0;
    Com<IFileSaveDialog> dialog;
    if (FAILED(CoCreateInstance(CLSID_FileSaveDialog, nullptr, CLSCTX_INPROC_SERVER, __uuidof(IFileSaveDialog), (void **)dialog.put()))) {
        return 0;
    }
    COMDLG_FILTERSPEC list[8];
    wchar_t *copy = nullptr;
    int count = fileKinds(kinds, &copy, list, 8);
    if (count > 0) {
        dialog->SetFileTypes((UINT)count, list);
        int chosen = kind && *kind >= 0 && *kind < count ? *kind : 0;
        dialog->SetFileTypeIndex((UINT)chosen + 1);
        // With an ending to start from, the dialog gives a name typed without one the
        // ending of the kind chosen, and so asks before it writes over a file of that name.
        const wchar_t *pattern = list[chosen].pszSpec;
        if (pattern && pattern[0] == L'*' && pattern[1] == L'.') {
            wchar_t ending[16];
            int length = 0;
            for (const wchar_t *c = pattern + 2; *c && *c != L';' && length < 15; c++) {
                ending[length++] = *c;
            }
            ending[length] = 0;
            if (length > 0) {
                dialog->SetDefaultExtension(ending);
            }
        }
    }
    if (title) {
        dialog->SetTitle((const wchar_t *)title);
    }
    if (name) {
        dialog->SetFileName((const wchar_t *)name);
    }
    FILEOPENDIALOGOPTIONS options = 0;
    dialog->GetOptions(&options);
    dialog->SetOptions(options | FOS_FORCEFILESYSTEM | FOS_OVERWRITEPROMPT);
    int done = 0, used = 0;
    if (SUCCEEDED(dialog->Show(window ? window->hwnd : nullptr))) {
        Com<IShellItem> item;
        if (SUCCEEDED(dialog->GetResult(item.put())) && itemPath(item.get(), path, capacity, &used)) {
            done = 1;
            UINT index = 0;
            if (kind && SUCCEEDED(dialog->GetFileTypeIndex(&index)) && index > 0) {
                *kind = (int)index - 1;
            }
        }
    }
    free(copy);
    return done;
}

int evs_dialog_message(EVSWindow *window, const uint16_t *title, const uint16_t *text, int warning, int buttons) {
    UINT type = (warning ? MB_ICONWARNING : MB_ICONINFORMATION) | (buttons == 1 ? MB_OKCANCEL : buttons == 2 ? MB_YESNO : MB_OK);
    int answer = MessageBoxW(window ? window->hwnd : nullptr, (const wchar_t *)text, (const wchar_t *)title, type);
    return answer == IDOK || answer == IDYES ? 1 : 0;
}

void evs_shell_reveal(const uint16_t *path) {
    if (!path) {
        return;
    }
    PIDLIST_ABSOLUTE item = ILCreateFromPathW((const wchar_t *)path);
    if (item) {
        SHOpenFolderAndSelectItems(item, 0, nullptr, 0);
        ILFree(item);
    }
}

int evs_clipboard_set(EVSWindow *window, const uint16_t *text) {
    if (!window || !text || !OpenClipboard(window->hwnd)) {
        return 0;
    }
    size_t bytes = (wcslen((const wchar_t *)text) + 1) * sizeof(wchar_t);
    HGLOBAL memory = GlobalAlloc(GMEM_MOVEABLE, bytes);
    int done = 0;
    if (memory) {
        void *to = GlobalLock(memory);
        if (to) {
            memcpy(to, text, bytes);
            GlobalUnlock(memory);
            EmptyClipboard();
            done = SetClipboardData(CF_UNICODETEXT, memory) != nullptr;
        }
        if (!done) {
            GlobalFree(memory);
        }
    }
    CloseClipboard();
    return done;
}

int evs_clipboard_get(EVSWindow *window, uint16_t *text, int capacity) {
    if (!window || !text || capacity < 1) {
        return 0;
    }
    text[0] = 0;
    if (!OpenClipboard(window->hwnd)) {
        return 0;
    }
    int length = 0;
    HANDLE memory = GetClipboardData(CF_UNICODETEXT);
    if (memory) {
        const wchar_t *from = (const wchar_t *)GlobalLock(memory);
        if (from) {
            size_t found = wcslen(from);
            if (found + 1 <= (size_t)capacity) {
                memcpy(text, from, (found + 1) * sizeof(wchar_t));
                length = (int)found;
            }
            GlobalUnlock(memory);
        }
    }
    CloseClipboard();
    return length;
}

#else

#include <string.h>

EVSWindow *evs_window_create(EVSGpu *, const uint16_t *, int, int, int, int, char *message, int messageSize) {
    if (message && messageSize > 0) {
        message[0] = 0;
    }
    return nullptr;
}
void evs_window_destroy(EVSWindow *) {}
void evs_window_show(EVSWindow *) {}
void evs_window_set_title(EVSWindow *, const uint16_t *) {}
void evs_window_size(EVSWindow *, float *width, float *height, float *scale) {
    if (width) *width = 0;
    if (height) *height = 0;
    if (scale) *scale = 1;
}
void evs_window_on_paint(EVSWindow *, EVSPaint, void *) {}
void evs_window_invalidate(EVSWindow *) {}
void evs_window_wake(EVSWindow *) {}
void evs_window_origin(EVSWindow *, int *x, int *y) {
    if (x) *x = 0;
    if (y) *y = 0;
}
void evs_window_set_busy(EVSWindow *, int) {}
void evs_window_set_icon(EVSWindow *, const uint16_t *) {}
void evs_window_set_fullscreen(EVSWindow *, int) {}
int evs_window_next_event(EVSWindow *, EVSEvent *event, int) {
    if (event) {
        memset(event, 0, sizeof(*event));
    }
    return 0;
}
void evs_window_set_timer(EVSWindow *, int) {}
void evs_window_quit(EVSWindow *) {}
int evs_window_dropped_count(EVSWindow *) { return 0; }
int evs_window_dropped_file(EVSWindow *, int, uint16_t *, int) { return 0; }
int evs_draw_begin(EVSWindow *, uint32_t) { return 0; }
int evs_draw_end(EVSWindow *, int) { return 0; }
void evs_draw_rect(EVSWindow *, float, float, float, float, float, uint32_t) {}
void evs_draw_frame(EVSWindow *, float, float, float, float, float, float, uint32_t) {}
void evs_draw_line(EVSWindow *, float, float, float, float, float, uint32_t) {}
void evs_draw_ellipse(EVSWindow *, float, float, float, float, uint32_t) {}
void evs_draw_area(EVSWindow *, const float *, int, float, uint32_t, int) {}
void evs_draw_text(EVSWindow *, const uint16_t *, float, float, float, float, float, int, int, uint32_t) {}
float evs_text_width(EVSWindow *, const uint16_t *, float, int) { return 0; }
void evs_draw_texture(EVSWindow *, EVSTexture *, float, float, float, float, float, float) {}
void evs_draw_clip(EVSWindow *, float, float, float, float) {}
void evs_draw_unclip(EVSWindow *) {}
EVSMenu *evs_menu_create(int) { return nullptr; }
void evs_menu_add(EVSMenu *, int, const uint16_t *, int) {}
void evs_menu_add_separator(EVSMenu *) {}
void evs_menu_add_submenu(EVSMenu *, const uint16_t *, EVSMenu *) {}
void evs_menu_destroy(EVSMenu *) {}
void evs_window_set_menu(EVSWindow *, EVSMenu *) {}
int evs_menu_popup(EVSWindow *, EVSMenu *, float, float) { return 0; }
void evs_window_set_shortcuts(EVSWindow *, const EVSShortcut *, int) {}
int evs_dialog_open(EVSWindow *, const uint16_t *, const uint16_t *, int, uint16_t *paths, int capacity) {
    if (paths && capacity > 0) {
        paths[0] = 0;
    }
    return 0;
}
int evs_dialog_save(EVSWindow *, const uint16_t *, const uint16_t *, const uint16_t *, int *, uint16_t *path, int capacity) {
    if (path && capacity > 0) {
        path[0] = 0;
    }
    return 0;
}
int evs_dialog_message(EVSWindow *, const uint16_t *, const uint16_t *, int, int) { return 0; }
void evs_shell_reveal(const uint16_t *) {}
int evs_clipboard_set(EVSWindow *, const uint16_t *) { return 0; }
int evs_clipboard_get(EVSWindow *, uint16_t *text, int capacity) {
    if (text && capacity > 0) {
        text[0] = 0;
    }
    return 0;
}

#endif
