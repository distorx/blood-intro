// The Windows side of the intro: one window, one Direct3D 11 device, a few full-screen shader
// passes, text rasterised to pixels, and a sound buffer. All decisions are made in Blood.
#define _CRT_SECURE_NO_WARNINGS
#include <windows.h>
#include <mmsystem.h>
#include <mmreg.h>
#include <d3d11.h>
#include <dxgi1_6.h>
#include <d3dcompiler.h>
#include <fcntl.h>
#include <io.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static const char shader_src[] = {
#embed "scene.hlsl"
};

#define MIPS 6
#define SLOTS 2
#define TIMERS 4
#define PARAMS 48
#define DROP(p) do { if (p) { IUnknown_Release((IUnknown *)(p)); (p) = NULL; } } while (0)

typedef struct { ID3D11Texture2D *tex; ID3D11RenderTargetView *rtv; ID3D11ShaderResourceView *srv; UINT w, h; } Target;

static struct {
    HWND wnd;
    ID3D11Device *dev;
    ID3D11DeviceContext *ctx;
    IDXGISwapChain1 *swap;
    ID3D11RenderTargetView *back;
    ID3D11VertexShader *vs;
    ID3D11PixelShader *scene, *down, *up, *final;
    ID3D11Buffer *cb;
    ID3D11SamplerState *smp;
    ID3D11BlendState *add;
    ID3D11ShaderResourceView *slot[SLOTS];
    Target hdr, mip[MIPS];
    ID3D11Query *dis[TIMERS], *t0[TIMERS], *t1[TIMERS];
    uint64_t frame;
    uint32_t gpu_us;
    UINT w, h;
    uint32_t keys;
    bool full, resized, loading;
    RECT windowed;
    HWAVEOUT wave;
    WAVEHDR hdr_a, hdr_b;
    float *pcm;
} g;

static void set_full(bool on) {
    if (on == g.full) return;
    g.full = on;
    if (on) {
        GetWindowRect(g.wnd, &g.windowed);
        MONITORINFO mi = { .cbSize = sizeof mi };
        GetMonitorInfoW(MonitorFromWindow(g.wnd, MONITOR_DEFAULTTONEAREST), &mi);
        SetWindowLongPtrW(g.wnd, GWL_STYLE, WS_POPUP | WS_VISIBLE);
        SetWindowPos(g.wnd, HWND_TOP, mi.rcMonitor.left, mi.rcMonitor.top, mi.rcMonitor.right - mi.rcMonitor.left,
            mi.rcMonitor.bottom - mi.rcMonitor.top, SWP_FRAMECHANGED);
    } else {
        SetWindowLongPtrW(g.wnd, GWL_STYLE, WS_OVERLAPPEDWINDOW | WS_VISIBLE);
        SetWindowPos(g.wnd, HWND_TOP, g.windowed.left, g.windowed.top, g.windowed.right - g.windowed.left,
            g.windowed.bottom - g.windowed.top, SWP_FRAMECHANGED);
    }
}

static LRESULT CALLBACK on_msg(HWND h, UINT m, WPARAM w, LPARAM l) {
    switch (m) {
    case WM_CLOSE: g.keys |= 1u; return 0;
    case WM_SIZE: g.resized = true; return 0;
    case WM_KEYDOWN:
        if (l & (1 << 30)) return 0;
        if (w == VK_ESCAPE) g.keys |= 1u;
        if (w == VK_RETURN || w == 'R') g.keys |= 2u;
        if (w == 'L') g.keys |= 4u;
        if (w == 'F') set_full(!g.full);
        return 0;
    case WM_SETCURSOR:
        if (g.full && LOWORD(l) == HTCLIENT) { SetCursor(NULL); return TRUE; }
        break;
    case WM_PAINT:
        if (g.loading) {
            PAINTSTRUCT ps;
            HDC dc = BeginPaint(h, &ps);
            RECT r;
            GetClientRect(h, &r);
            FillRect(dc, &r, (HBRUSH)GetStockObject(BLACK_BRUSH));
            HFONT f = CreateFontW(-max(r.bottom / 45, 14), 0, 0, 0, FW_BOLD, 0, 0, 0, DEFAULT_CHARSET, 0, 0, CLEARTYPE_QUALITY, 0, L"Georgia");
            HGDIOBJ old = SelectObject(dc, f);
            SetBkMode(dc, TRANSPARENT);
            SetTextColor(dc, RGB(190, 60, 45));
            DrawTextW(dc, L"PREPARING THE FILM.  THE FIRST START TAKES A MOMENT.", -1, &r, DT_CENTER | DT_VCENTER | DT_SINGLELINE);
            SelectObject(dc, old);
            DeleteObject(f);
            EndPaint(h, &ps);
            return 0;
        }
        break;
    case WM_ERASEBKGND: return 1;
    default: break;
    }
    return DefWindowProcW(h, m, w, l);
}

static bool target_new(Target *t, UINT w, UINT h) {
    DROP(t->rtv); DROP(t->srv); DROP(t->tex);
    t->w = w; t->h = h;
    D3D11_TEXTURE2D_DESC d = { .Width = w, .Height = h, .MipLevels = 1, .ArraySize = 1,
        .Format = DXGI_FORMAT_R16G16B16A16_FLOAT, .SampleDesc = { 1, 0 },
        .BindFlags = D3D11_BIND_RENDER_TARGET | D3D11_BIND_SHADER_RESOURCE };
    return SUCCEEDED(ID3D11Device_CreateTexture2D(g.dev, &d, NULL, &t->tex))
        && SUCCEEDED(ID3D11Device_CreateRenderTargetView(g.dev, (ID3D11Resource *)t->tex, NULL, &t->rtv))
        && SUCCEEDED(ID3D11Device_CreateShaderResourceView(g.dev, (ID3D11Resource *)t->tex, NULL, &t->srv));
}

static bool sized(void) {
    RECT r;
    GetClientRect(g.wnd, &r);
    UINT w = (UINT)max(r.right, 16), h = (UINT)max(r.bottom, 16);
    if (g.back && w == g.w && h == g.h) return true;
    ID3D11DeviceContext_ClearState(g.ctx);
    DROP(g.back);
    if (FAILED(IDXGISwapChain1_ResizeBuffers(g.swap, 0, w, h, DXGI_FORMAT_UNKNOWN, 0))) return false;
    ID3D11Texture2D *bb = NULL;
    if (FAILED(IDXGISwapChain1_GetBuffer(g.swap, 0, &IID_ID3D11Texture2D, (void **)&bb))) return false;
    HRESULT hr = ID3D11Device_CreateRenderTargetView(g.dev, (ID3D11Resource *)bb, NULL, &g.back);
    DROP(bb);
    if (FAILED(hr) || !target_new(&g.hdr, w, h)) return false;
    for (UINT i = 0; i < MIPS; i++)
        if (!target_new(&g.mip[i], max(w >> (i + 1), 1u), max(h >> (i + 1), 1u))) return false;
    g.w = w; g.h = h;
    return true;
}

// Compiling takes seconds, so the result is kept in %LOCALAPPDATA%\\BloodIntro. The file name holds
// a hash of the source: a changed shader never meets an old result.
static bool cache_path(char *out, size_t n, const char *src, size_t len, const char *entry) {
    const char *base = getenv("LOCALAPPDATA");
    if (!base) return false;
    uint64_t h = 1469598103934665603u;
    for (size_t i = 0; i < len; i++) h = (h ^ (uint8_t)src[i]) * 1099511628211u;
    snprintf(out, n, "%s\\BloodIntro", base);
    CreateDirectoryA(out, NULL);
    int k = snprintf(out, n, "%s\\BloodIntro\\%016llx-%s.cso", base, (unsigned long long)h, entry);
    return k > 0 && (size_t)k < n;
}

static ID3DBlob *compile(const char *src, size_t n, const char *entry, const char *model) {
    ID3DBlob *code = NULL, *err = NULL;
    char path[600];
    WCHAR wide[600];
    bool keep = !getenv("INTRO_HLSL") && cache_path(path, sizeof path, src, n, entry)
        && MultiByteToWideChar(CP_ACP, 0, path, -1, wide, 600) > 0;
    if (keep && SUCCEEDED(D3DReadFileToBlob(wide, &code))) return code;
    HRESULT hr = D3DCompile(src, n, "scene.hlsl", NULL, NULL, entry, model, D3DCOMPILE_OPTIMIZATION_LEVEL3, 0, &code, &err);
    if (FAILED(hr) && err) fprintf(stderr, "%s: %s\n", entry, (const char *)ID3D10Blob_GetBufferPointer(err));
    DROP(err);
    if (FAILED(hr)) return NULL;
    if (keep) D3DWriteBlobToFile(code, wide, TRUE);
    return code;
}

static bool pixel(const char *src, size_t n, const char *entry, ID3D11PixelShader **out) {
    ID3DBlob *b = compile(src, n, entry, "ps_5_0");
    if (!b) return false;
    HRESULT hr = ID3D11Device_CreatePixelShader(g.dev, ID3D10Blob_GetBufferPointer(b), ID3D10Blob_GetBufferSize(b), NULL, out);
    DROP(b);
    return SUCCEEDED(hr);
}

static bool shaders(void) {
    const char *src = shader_src;
    size_t n = sizeof shader_src;
    char *own = NULL;
    // While editing the shader: read it from a file instead of the copy built in.
    const char *path = getenv("INTRO_HLSL");
    FILE *f = path ? fopen(path, "rb") : NULL;
    if (f) {
        own = malloc(1 << 20);
        if (own) { n = fread(own, 1, 1 << 20, f); src = own; }
        fclose(f);
    }
    bool ok = false;
    ID3DBlob *v = compile(src, n, "vs", "vs_5_0");
    if (v) {
        ok = SUCCEEDED(ID3D11Device_CreateVertexShader(g.dev, ID3D10Blob_GetBufferPointer(v), ID3D10Blob_GetBufferSize(v), NULL, &g.vs))
            && pixel(src, n, "scene_ps", &g.scene) && pixel(src, n, "down_ps", &g.down)
            && pixel(src, n, "up_ps", &g.up) && pixel(src, n, "final_ps", &g.final);
        DROP(v);
    }
    free(own);
    return ok;
}

static DWORD WINAPI shaders_task(void *unused) { (void)unused; return shaders() ? 0 : 7; }

// Prepares the shaders on another thread, so that the window keeps answering: a graphics driver that
// sees them for the first time can need more than 10 seconds. Returns -1 when the viewer quits.
static int32_t load_shaders(void) {
    HANDLE task = CreateThread(NULL, 0, shaders_task, NULL, 0, NULL);
    if (!task) return shaders() ? 0 : 7;
    ULONGLONG start = GetTickCount64();
    DWORD rc = 7;
    while (MsgWaitForMultipleObjects(1, &task, FALSE, 50, QS_ALLINPUT) != WAIT_OBJECT_0) {
        MSG m;
        while (PeekMessageW(&m, NULL, 0, 0, PM_REMOVE)) { TranslateMessage(&m); DispatchMessageW(&m); }
        if (g.keys & 1u) { ShowWindow(g.wnd, SW_HIDE); return -1; }
        // A quick start shows no message.
        if (!g.loading && GetTickCount64() - start > 600) { g.loading = true; InvalidateRect(g.wnd, NULL, FALSE); }
    }
    GetExitCodeThread(task, &rc);
    CloseHandle(task);
    g.loading = false;
    g.keys &= 4u;  // keep only a press of L
    return (int32_t)rc;
}

// Opens the window (hidden when `show` is 0) and compiles the shaders. 0 means success, and -1 that
// the viewer quit while waiting.
int32_t intro_open(uint32_t w, uint32_t h, uint32_t show) {
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    HINSTANCE inst = GetModuleHandleW(NULL);
    WNDCLASSEXW wc = { .cbSize = sizeof wc, .lpfnWndProc = on_msg, .hInstance = inst, .hCursor = LoadCursorW(NULL, IDC_ARROW),
        .hbrBackground = (HBRUSH)GetStockObject(BLACK_BRUSH), .lpszClassName = L"BloodIntro" };
    RegisterClassExW(&wc);
    RECT r = { 0, 0, (LONG)w, (LONG)h };
    DWORD style = show ? WS_OVERLAPPEDWINDOW : WS_POPUP;
    AdjustWindowRect(&r, style, FALSE);
    g.wnd = CreateWindowExW(0, wc.lpszClassName, L"Blood", style, 80, 80, r.right - r.left, r.bottom - r.top, NULL, NULL, inst, NULL);
    if (!g.wnd) return 1;
    if (show) { set_full(true); ShowWindow(g.wnd, SW_SHOW); SetForegroundWindow(g.wnd); }

    IDXGIFactory6 *fac = NULL;
    if (FAILED(CreateDXGIFactory2(0, &IID_IDXGIFactory6, (void **)&fac))) return 2;
    IDXGIAdapter1 *gpu = NULL;
    IDXGIFactory6_EnumAdapterByGpuPreference(fac, 0, DXGI_GPU_PREFERENCE_HIGH_PERFORMANCE, &IID_IDXGIAdapter1, (void **)&gpu);
    HRESULT hr = D3D11CreateDevice((IDXGIAdapter *)gpu, gpu ? D3D_DRIVER_TYPE_UNKNOWN : D3D_DRIVER_TYPE_HARDWARE, NULL, 0, NULL, 0,
        D3D11_SDK_VERSION, &g.dev, NULL, &g.ctx);
    if (gpu && getenv("INTRO_SHOT")) {
        DXGI_ADAPTER_DESC1 d;
        IDXGIAdapter1_GetDesc1(gpu, &d);
        fprintf(stderr, "gpu: %ls\n", d.Description);
    }
    DROP(gpu);
    if (FAILED(hr)) return 3;
    DXGI_SWAP_CHAIN_DESC1 sd = { .Format = DXGI_FORMAT_R8G8B8A8_UNORM, .SampleDesc = { 1, 0 },
        .BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT, .BufferCount = 2, .SwapEffect = DXGI_SWAP_EFFECT_FLIP_DISCARD };
    hr = IDXGIFactory6_CreateSwapChainForHwnd(fac, (IUnknown *)g.dev, g.wnd, &sd, NULL, NULL, &g.swap);
    IDXGIFactory6_MakeWindowAssociation(fac, g.wnd, DXGI_MWA_NO_ALT_ENTER);
    DROP(fac);
    if (FAILED(hr)) return 4;

    D3D11_BUFFER_DESC bd = { .ByteWidth = PARAMS * 4, .Usage = D3D11_USAGE_DEFAULT, .BindFlags = D3D11_BIND_CONSTANT_BUFFER };
    D3D11_SAMPLER_DESC sm = { .Filter = D3D11_FILTER_MIN_MAG_MIP_LINEAR, .AddressU = D3D11_TEXTURE_ADDRESS_CLAMP,
        .AddressV = D3D11_TEXTURE_ADDRESS_CLAMP, .AddressW = D3D11_TEXTURE_ADDRESS_CLAMP, .ComparisonFunc = D3D11_COMPARISON_NEVER, .MaxLOD = D3D11_FLOAT32_MAX };
    D3D11_BLEND_DESC bl = { .RenderTarget[0] = { TRUE, D3D11_BLEND_ONE, D3D11_BLEND_ONE, D3D11_BLEND_OP_ADD,
        D3D11_BLEND_ONE, D3D11_BLEND_ONE, D3D11_BLEND_OP_ADD, D3D11_COLOR_WRITE_ENABLE_ALL } };
    if (FAILED(ID3D11Device_CreateBuffer(g.dev, &bd, NULL, &g.cb)) || FAILED(ID3D11Device_CreateSamplerState(g.dev, &sm, &g.smp))
        || FAILED(ID3D11Device_CreateBlendState(g.dev, &bl, &g.add))) return 5;
    for (int i = 0; i < TIMERS; i++) {
        D3D11_QUERY_DESC a = { D3D11_QUERY_TIMESTAMP_DISJOINT, 0 }, b = { D3D11_QUERY_TIMESTAMP, 0 };
        if (FAILED(ID3D11Device_CreateQuery(g.dev, &a, &g.dis[i])) || FAILED(ID3D11Device_CreateQuery(g.dev, &b, &g.t0[i]))
            || FAILED(ID3D11Device_CreateQuery(g.dev, &b, &g.t1[i]))) return 6;
    }
    return load_shaders();
}

// Draws one centred line of capitals into `out` (one byte per pixel) with its baseline at `base`.
// Returns the width of the line in pixels.
uint32_t intro_text(const uint8_t *s, size_t n, const uint8_t *face, size_t fn, uint32_t px, uint32_t gap, uint32_t base,
    uint32_t w, uint32_t h, uint8_t *out, size_t out_n) {
    if (out_n < (size_t)w * h) return 0;
    WCHAR text[128], font[64];
    int tn = MultiByteToWideChar(CP_UTF8, 0, (const char *)s, (int)n, text, 127);
    int f = MultiByteToWideChar(CP_UTF8, 0, (const char *)face, (int)fn, font, 63);
    font[f] = 0;
    BITMAPINFO bi = { .bmiHeader = { .biSize = sizeof(BITMAPINFOHEADER), .biWidth = (LONG)w, .biHeight = -(LONG)h,
        .biPlanes = 1, .biBitCount = 32, .biCompression = BI_RGB } };
    uint32_t *bits = NULL;
    HDC dc = CreateCompatibleDC(NULL);
    HBITMAP bmp = CreateDIBSection(dc, &bi, DIB_RGB_COLORS, (void **)&bits, NULL, 0);
    if (!bmp) { DeleteDC(dc); return 0; }
    HGDIOBJ old_bmp = SelectObject(dc, bmp);
    HFONT fo = CreateFontW(-(int)px, 0, 0, 0, FW_BOLD, 0, 0, 0, DEFAULT_CHARSET, 0, 0, ANTIALIASED_QUALITY, 0, font);
    HGDIOBJ old_font = SelectObject(dc, fo);
    SetTextCharacterExtra(dc, (int)gap);
    SetBkMode(dc, TRANSPARENT);
    SetTextColor(dc, RGB(255, 255, 255));
    SetTextAlign(dc, TA_BASELINE | TA_LEFT);
    SIZE sz = { 0 };
    GetTextExtentPoint32W(dc, text, tn, &sz);
    int wide = sz.cx - (int)gap;
    TextOutW(dc, ((int)w - wide) / 2, (int)base, text, tn);
    GdiFlush();
    for (size_t i = 0; i < (size_t)w * h; i++) out[i] = (uint8_t)(bits[i] >> 8);
    SelectObject(dc, old_font); SelectObject(dc, old_bmp);
    DeleteObject(fo); DeleteObject(bmp); DeleteDC(dc);
    return (uint32_t)wide;
}

// Gives the shader a picture of plain numbers, as texture t0 or t1.
int32_t intro_texture(uint32_t slot, uint32_t w, uint32_t h, const float *px, size_t n) {
    if (slot >= SLOTS || n < (size_t)w * h) return 1;
    D3D11_TEXTURE2D_DESC d = { .Width = w, .Height = h, .MipLevels = 1, .ArraySize = 1, .Format = DXGI_FORMAT_R32_FLOAT,
        .SampleDesc = { 1, 0 }, .Usage = D3D11_USAGE_IMMUTABLE, .BindFlags = D3D11_BIND_SHADER_RESOURCE };
    D3D11_SUBRESOURCE_DATA data = { .pSysMem = px, .SysMemPitch = w * 4 };
    ID3D11Texture2D *t = NULL;
    if (FAILED(ID3D11Device_CreateTexture2D(g.dev, &d, &data, &t))) return 2;
    DROP(g.slot[slot]);
    HRESULT hr = ID3D11Device_CreateShaderResourceView(g.dev, (ID3D11Resource *)t, NULL, &g.slot[slot]);
    DROP(t);
    return FAILED(hr) ? 3 : 0;
}

// Handles window messages. Returns the keys pressed since the last call: 1 quit, 2 start again.
uint32_t intro_poll(void) {
    MSG m;
    while (PeekMessageW(&m, NULL, 0, 0, PM_REMOVE)) { TranslateMessage(&m); DispatchMessageW(&m); }
    uint32_t k = g.keys;
    g.keys = 0;
    return k;
}

uint32_t intro_width(void) { RECT r; GetClientRect(g.wnd, &r); return (uint32_t)max(r.right, 16); }
uint32_t intro_height(void) { RECT r; GetClientRect(g.wnd, &r); return (uint32_t)max(r.bottom, 16); }

static void pass(ID3D11PixelShader *ps, ID3D11RenderTargetView *to, float w, float h, ID3D11ShaderResourceView *a, ID3D11ShaderResourceView *b, bool add) {
    ID3D11ShaderResourceView *none[2] = { NULL, NULL }, *in[2] = { a, b };
    ID3D11DeviceContext_PSSetShaderResources(g.ctx, 2, 2, none);
    ID3D11DeviceContext_OMSetRenderTargets(g.ctx, 1, &to, NULL);
    ID3D11DeviceContext_PSSetShaderResources(g.ctx, 2, 2, in);
    ID3D11DeviceContext_OMSetBlendState(g.ctx, add ? g.add : NULL, NULL, 0xffffffffu);
    D3D11_VIEWPORT v = { 0, 0, w, h, 0, 1 };
    ID3D11DeviceContext_RSSetViewports(g.ctx, 1, &v);
    ID3D11DeviceContext_PSSetShader(g.ctx, ps, NULL, 0);
    ID3D11DeviceContext_Draw(g.ctx, 3, 0);
}

static void read_timer(uint64_t i, bool wait) {
    D3D11_QUERY_DATA_TIMESTAMP_DISJOINT d;
    UINT64 a, b;
    HRESULT hr;
    do hr = ID3D11DeviceContext_GetData(g.ctx, (ID3D11Asynchronous *)g.dis[i], &d, sizeof d, 0); while (wait && hr == S_FALSE);
    if (hr != S_OK || d.Disjoint) return;
    if (ID3D11DeviceContext_GetData(g.ctx, (ID3D11Asynchronous *)g.t0[i], &a, sizeof a, 0) != S_OK) return;
    if (ID3D11DeviceContext_GetData(g.ctx, (ID3D11Asynchronous *)g.t1[i], &b, sizeof b, 0) != S_OK) return;
    g.gpu_us = (uint32_t)((b - a) * 1000000 / d.Frequency);
}

// Draws one frame from the numbers in `p` and shows it (waiting for the screen) if `show` is 1.
// `p[3]` is the part of full resolution the 3D scene is drawn at. Returns 0 on success.
int32_t intro_frame(const float *p, size_t n, uint32_t show) {
    if (n != PARAMS) return 1;
    if (g.resized || !g.back) { g.resized = false; if (!sized()) return 2; }
    uint64_t q = g.frame % TIMERS;
    if (show && g.frame >= TIMERS) read_timer(q, false);
    ID3D11DeviceContext_Begin(g.ctx, (ID3D11Asynchronous *)g.dis[q]);
    ID3D11DeviceContext_End(g.ctx, (ID3D11Asynchronous *)g.t0[q]);
    ID3D11DeviceContext_UpdateSubresource(g.ctx, (ID3D11Resource *)g.cb, 0, NULL, p, 0, 0);
    ID3D11DeviceContext_IASetPrimitiveTopology(g.ctx, D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
    ID3D11DeviceContext_VSSetShader(g.ctx, g.vs, NULL, 0);
    ID3D11DeviceContext_PSSetConstantBuffers(g.ctx, 0, 1, &g.cb);
    ID3D11DeviceContext_PSSetSamplers(g.ctx, 0, 1, &g.smp);
    ID3D11DeviceContext_PSSetShaderResources(g.ctx, 0, SLOTS, g.slot);
    pass(g.scene, g.hdr.rtv, (float)g.w * p[3], (float)g.h * p[3], NULL, NULL, false);
    for (int i = 0; i < MIPS; i++)
        pass(g.down, g.mip[i].rtv, (float)g.mip[i].w, (float)g.mip[i].h, i ? NULL : g.hdr.srv, i ? g.mip[i - 1].srv : NULL, false);
    for (int i = MIPS - 1; i > 0; i--)
        pass(g.up, g.mip[i - 1].rtv, (float)g.mip[i - 1].w, (float)g.mip[i - 1].h, NULL, g.mip[i].srv, true);
    // The last pass may wait for the screen to let go of its picture, so it is not timed.
    ID3D11DeviceContext_End(g.ctx, (ID3D11Asynchronous *)g.t1[q]);
    pass(g.final, g.back, (float)g.w, (float)g.h, g.hdr.srv, g.mip[0].srv, false);
    ID3D11DeviceContext_End(g.ctx, (ID3D11Asynchronous *)g.dis[q]);
    g.frame++;
    if (!show) { read_timer(q, true); return 0; }
    HRESULT hr = IDXGISwapChain1_Present(g.swap, 1, 0);
    if (hr == DXGI_STATUS_OCCLUDED) Sleep(15);
    return FAILED(hr) ? 3 : 0;
}

// Microseconds the GPU spent on a recent frame.
uint32_t intro_gpu_us(void) { return g.gpu_us; }

// Saves the frame drawn last (with `show` 0) as a BMP file. The name `-` means standard output.
int32_t intro_save(const uint8_t *path, size_t n) {
    char name[512];
    if (n >= sizeof name) return 1;
    memcpy(name, path, n); name[n] = 0;
    ID3D11Texture2D *bb = NULL, *cpu = NULL;
    if (FAILED(IDXGISwapChain1_GetBuffer(g.swap, 0, &IID_ID3D11Texture2D, (void **)&bb))) return 2;
    D3D11_TEXTURE2D_DESC d;
    ID3D11Texture2D_GetDesc(bb, &d);
    d.Usage = D3D11_USAGE_STAGING; d.BindFlags = 0; d.CPUAccessFlags = D3D11_CPU_ACCESS_READ; d.MiscFlags = 0;
    int32_t rc = 3;
    D3D11_MAPPED_SUBRESOURCE m;
    if (SUCCEEDED(ID3D11Device_CreateTexture2D(g.dev, &d, NULL, &cpu))) {
        ID3D11DeviceContext_CopyResource(g.ctx, (ID3D11Resource *)cpu, (ID3D11Resource *)bb);
        bool out = strcmp(name, "-") == 0;
        if (out) (void)_setmode(_fileno(stdout), _O_BINARY);
        FILE *f = out ? stdout : fopen(name, "wb");
        if (f && SUCCEEDED(ID3D11DeviceContext_Map(g.ctx, (ID3D11Resource *)cpu, 0, D3D11_MAP_READ, 0, &m))) {
            uint32_t size = d.Width * d.Height * 4;
            BITMAPFILEHEADER fh = { .bfType = 0x4D42, .bfOffBits = 54, .bfSize = 54 + size };
            BITMAPINFOHEADER ih = { .biSize = 40, .biWidth = (LONG)d.Width, .biHeight = -(LONG)d.Height, .biPlanes = 1, .biBitCount = 32 };
            fwrite(&fh, sizeof fh, 1, f); fwrite(&ih, sizeof ih, 1, f);
            for (UINT y = 0; y < d.Height; y++) {
                uint8_t *row = (uint8_t *)m.pData + (size_t)y * m.RowPitch;
                for (UINT x = 0; x < d.Width; x++) { uint8_t *c = row + (size_t)x * 4, r = c[0]; c[0] = c[2]; c[2] = r; }
                fwrite(row, 4, d.Width, f);
            }
            ID3D11DeviceContext_Unmap(g.ctx, (ID3D11Resource *)cpu, 0);
            rc = ferror(f) ? 4 : 0;
        }
        if (f && !out) fclose(f);
    }
    DROP(cpu); DROP(bb);
    return rc;
}

// Writes the samples to a file as they are: 32-bit floats, left and right in turn.
int32_t intro_save_sound(const uint8_t *path, size_t n, const float *pcm, size_t count) {
    char name[512];
    if (n >= sizeof name) return 1;
    memcpy(name, path, n); name[n] = 0;
    FILE *f = fopen(name, "wb");
    if (!f) return 2;
    size_t done = fwrite(pcm, sizeof *pcm, count, f);
    return fclose(f) == 0 && done == count ? 0 : 3;
}

// Keeps a copy of stereo samples at 44100 Hz. The part from frame `loop_at` on repeats for ever.
int32_t intro_sound(const float *pcm, size_t n, uint32_t loop_at) {
    if ((size_t)loop_at * 2 >= n) return 1;
    g.pcm = malloc(n * sizeof *pcm);
    if (!g.pcm) return 2;
    memcpy(g.pcm, pcm, n * sizeof *pcm);
    WAVEFORMATEX f = { .wFormatTag = WAVE_FORMAT_IEEE_FLOAT, .nChannels = 2, .nSamplesPerSec = 44100, .nAvgBytesPerSec = 44100 * 8,
        .nBlockAlign = 8, .wBitsPerSample = 32 };
    if (waveOutOpen(&g.wave, WAVE_MAPPER, &f, 0, 0, CALLBACK_NULL) != MMSYSERR_NOERROR) { g.wave = NULL; return 3; }
    g.hdr_a = (WAVEHDR){ .lpData = (LPSTR)g.pcm, .dwBufferLength = loop_at * 8 };
    g.hdr_b = (WAVEHDR){ .lpData = (LPSTR)(g.pcm + (size_t)loop_at * 2), .dwBufferLength = (DWORD)(n * 4 - (size_t)loop_at * 8) };
    waveOutPrepareHeader(g.wave, &g.hdr_a, sizeof g.hdr_a);
    waveOutPrepareHeader(g.wave, &g.hdr_b, sizeof g.hdr_b);
    return 0;
}

// Plays the sound from its beginning.
void intro_play(void) {
    if (!g.wave) return;
    waveOutReset(g.wave);
    g.hdr_b.dwFlags |= WHDR_BEGINLOOP | WHDR_ENDLOOP;
    g.hdr_b.dwLoops = 0xffffffffu;
    waveOutWrite(g.wave, &g.hdr_a, sizeof g.hdr_a);
    waveOutWrite(g.wave, &g.hdr_b, sizeof g.hdr_b);
}

void intro_close(void) {
    if (g.wave) {
        waveOutReset(g.wave);
        waveOutUnprepareHeader(g.wave, &g.hdr_a, sizeof g.hdr_a);
        waveOutUnprepareHeader(g.wave, &g.hdr_b, sizeof g.hdr_b);
        waveOutClose(g.wave);
    }
    if (g.wnd) DestroyWindow(g.wnd);
}
