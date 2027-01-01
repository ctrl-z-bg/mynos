/* OpenGL and Direct3D under Wine (mynos-rawl.17, ports/wine/check-x11.sh
   GL=1): a window drawn by OpenGL (WGL), then by Direct3D 9 (wined3d, on
   OpenGL), each picture read back and checked: a red clear, a green
   triangle over the middle. Then frames a second over 3 s of each. Lines:
     gl vendor|renderer|version: ...
     gl pixels: ok | FAIL ...         gl frames: N/s
     d3d9 adapter: ...
     d3d9 pixels: ok | FAIL ...       d3d9 frames: N/s
     done
   GL_LOOP=SECONDS (the environment's): both again and again that long, for
   the screens (check-x11.sh's shots).
   Built with llvm-mingw, 64-bit and 32-bit (WoW64):
     x86_64-w64-mingw32-clang gl.c -o gl.exe -lopengl32 -lgdi32 -ld3d9
     i686-w64-mingw32-clang gl.c -o gl32.exe -lopengl32 -lgdi32 -ld3d9 */
#include <windows.h>
#include <GL/gl.h>
#include <d3d9.h>
#include <stdio.h>
#include <stdlib.h>

#define W 320
#define H 240

static LRESULT CALLBACK proc(HWND h, UINT m, WPARAM w, LPARAM l)
{
  return DefWindowProcA(h, m, w, l);
}

static HWND window(const char * title)
{
  static int registered;
  RECT r = { 0, 0, W, H };
  HWND h;
  if (!registered) {
    WNDCLASSA c = { 0 };
    c.style = CS_OWNDC; c.lpfnWndProc = proc; c.hInstance = GetModuleHandleA(NULL);
    c.lpszClassName = "gltest"; c.hCursor = LoadCursorA(NULL, (LPCSTR)IDC_ARROW);
    RegisterClassA(&c); registered = 1;
  }
  AdjustWindowRect(&r, WS_OVERLAPPEDWINDOW, FALSE);
  h = CreateWindowA("gltest", title, WS_OVERLAPPEDWINDOW | WS_VISIBLE, 40, 40,
                    r.right - r.left, r.bottom - r.top, NULL, NULL, GetModuleHandleA(NULL), NULL);
  return h;
}

static void pump(void)
{
  MSG m;
  while (PeekMessageA(&m, NULL, 0, 0, PM_REMOVE)) { TranslateMessage(&m); DispatchMessageA(&m); }
}

/* a pixel (r, g, b) near enough */
static int close_to(const unsigned char * p, int r, int g, int b)
{
  return abs(p[0] - r) < 16 && abs(p[1] - g) < 16 && abs(p[2] - b) < 16;
}

static int check(const char * who, unsigned char mid[3], unsigned char corner[3])
{
  if (close_to(mid, 0, 255, 0) && close_to(corner, 255, 0, 0)) { printf("%s pixels: ok\n", who); return 1; }
  printf("%s pixels: FAIL middle %d,%d,%d corner %d,%d,%d (want 0,255,0 and 255,0,0)\n", who,
         mid[0], mid[1], mid[2], corner[0], corner[1], corner[2]);
  return 0;
}

static void gl_frame(float turn)
{
  glViewport(0, 0, W, H);
  glClearColor(1, 0, 0, 1);
  glClear(GL_COLOR_BUFFER_BIT);
  glMatrixMode(GL_MODELVIEW); glLoadIdentity(); glRotatef(turn, 0, 0, 1);
  glColor3f(0, 1, 0);
  glBegin(GL_TRIANGLES);
  glVertex2f(-0.5f, -0.5f); glVertex2f(0.5f, -0.5f); glVertex2f(0, 0.6f);
  glEnd();
}

static int gl(void)
{
  PIXELFORMATDESCRIPTOR pfd = { sizeof pfd, 1, PFD_DRAW_TO_WINDOW | PFD_SUPPORT_OPENGL | PFD_DOUBLEBUFFER,
                                PFD_TYPE_RGBA, 24 };
  HWND h = window("OpenGL under Wine");
  HDC dc = GetDC(h);
  HGLRC rc;
  unsigned char mid[4], corner[4];
  int f, n = 0, ok;
  DWORD t0;
  pump();
  SetLastError(0);
  f = ChoosePixelFormat(dc, &pfd);
  if (!f) { printf("gl: FAIL ChoosePixelFormat: none (%lu)\n", GetLastError()); return 0; }
  SetLastError(0);
  if (!SetPixelFormat(dc, f, &pfd)) { printf("gl: FAIL SetPixelFormat %d (%lu)\n", f, GetLastError()); return 0; }
  printf("gl pixel format: %d\n", f);
  if (!(rc = wglCreateContext(dc)) || !wglMakeCurrent(dc, rc)) { printf("gl: FAIL no context (%lu)\n", GetLastError()); return 0; }
  printf("gl vendor: %s\ngl renderer: %s\ngl version: %s\n", (const char *)glGetString(GL_VENDOR),
         (const char *)glGetString(GL_RENDERER), (const char *)glGetString(GL_VERSION));
  gl_frame(0);
  glFinish();
  glReadPixels(W / 2, H / 2, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, mid);
  glReadPixels(2, 2, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, corner);
  ok = check("gl", mid, corner);
  SwapBuffers(dc);
  t0 = GetTickCount();
  while (GetTickCount() - t0 < 3000) { gl_frame((float)n); SwapBuffers(dc); pump(); n++; }
  printf("gl frames: %d/s\n", n / 3);
  Sleep(1500);                                    /* (seen on the screen) */
  wglMakeCurrent(NULL, NULL); wglDeleteContext(rc); ReleaseDC(h, dc); DestroyWindow(h);
  return ok;
}

struct vertex { float x, y, z, rhw; DWORD colour; };

static void d3d_frame(IDirect3DDevice9 * d, float shift)
{
  struct vertex v[3] = {
    { W * 0.25f + shift, H * 0.75f, 0.5f, 1, 0xff00ff00 }, { W * 0.5f + shift, H * 0.2f, 0.5f, 1, 0xff00ff00 },
    { W * 0.75f + shift, H * 0.75f, 0.5f, 1, 0xff00ff00 } };
  IDirect3DDevice9_Clear(d, 0, NULL, D3DCLEAR_TARGET, 0xffff0000, 1, 0);
  IDirect3DDevice9_BeginScene(d);
  IDirect3DDevice9_SetFVF(d, D3DFVF_XYZRHW | D3DFVF_DIFFUSE);
  IDirect3DDevice9_DrawPrimitiveUP(d, D3DPT_TRIANGLELIST, 1, v, sizeof v[0]);
  IDirect3DDevice9_EndScene(d);
}

static int d3d9(void)
{
  IDirect3D9 * d3 = Direct3DCreate9(D3D_SDK_VERSION);
  D3DADAPTER_IDENTIFIER9 id;
  D3DPRESENT_PARAMETERS pp = { 0 };
  IDirect3DDevice9 * d;
  IDirect3DSurface9 * rt, * sys;
  D3DLOCKED_RECT lr;
  HRESULT hr;
  HWND h;
  int n = 0, ok;
  DWORD t0;
  if (!d3) { printf("d3d9: FAIL Direct3DCreate9\n"); return 0; }
  if (SUCCEEDED(IDirect3D9_GetAdapterIdentifier(d3, 0, 0, &id))) printf("d3d9 adapter: %s\n", id.Description);
  h = window("Direct3D 9 under Wine");
  pump();
  pp.Windowed = TRUE; pp.SwapEffect = D3DSWAPEFFECT_DISCARD; pp.BackBufferFormat = D3DFMT_X8R8G8B8;
  pp.BackBufferWidth = W; pp.BackBufferHeight = H; pp.hDeviceWindow = h;
  pp.PresentationInterval = D3DPRESENT_INTERVAL_IMMEDIATE;
  hr = IDirect3D9_CreateDevice(d3, 0, D3DDEVTYPE_HAL, h, D3DCREATE_SOFTWARE_VERTEXPROCESSING, &pp, &d);
  if (FAILED(hr)) { printf("d3d9: FAIL CreateDevice %08lx\n", (unsigned long)hr); return 0; }
  d3d_frame(d, 0);
  IDirect3DDevice9_GetRenderTarget(d, 0, &rt);
  IDirect3DDevice9_CreateOffscreenPlainSurface(d, W, H, D3DFMT_X8R8G8B8, D3DPOOL_SYSTEMMEM, &sys, NULL);
  hr = IDirect3DDevice9_GetRenderTargetData(d, rt, sys);
  if (FAILED(hr) || FAILED(IDirect3DSurface9_LockRect(sys, &lr, NULL, D3DLOCK_READONLY))) {
    printf("d3d9: FAIL read back %08lx\n", (unsigned long)hr); ok = 0;
  } else {
    /* (X8R8G8B8: bytes b, g, r, x; the middle's row from the top) */
    const unsigned char * m = (const unsigned char *)lr.pBits + (H / 2) * lr.Pitch + (W / 2) * 4;
    const unsigned char * c = (const unsigned char *)lr.pBits + 2 * lr.Pitch + 2 * 4;
    unsigned char mid[3] = { m[2], m[1], m[0] }, corner[3] = { c[2], c[1], c[0] };
    ok = check("d3d9", mid, corner);
    IDirect3DSurface9_UnlockRect(sys);
  }
  IDirect3DSurface9_Release(sys); IDirect3DSurface9_Release(rt);
  IDirect3DDevice9_Present(d, NULL, NULL, NULL, NULL);
  t0 = GetTickCount();
  while (GetTickCount() - t0 < 3000) {
    d3d_frame(d, (float)(n % 40) - 20); IDirect3DDevice9_Present(d, NULL, NULL, NULL, NULL); pump(); n++;
  }
  printf("d3d9 frames: %d/s\n", n / 3);
  Sleep(1500);
  IDirect3DDevice9_Release(d); IDirect3D9_Release(d3); DestroyWindow(h);
  return ok;
}

int main(void)
{
  int a, b;
  setvbuf(stdout, NULL, _IONBF, 0);
  const char * loop = getenv("GL_LOOP");
  DWORD until = GetTickCount() + (loop ? (DWORD)atoi(loop) * 1000 : 0);
  printf("%d-bit\n", (int)sizeof(void *) * 8);
  do {
    a = gl();
    b = d3d9();
  } while (GetTickCount() < until);
  printf("done %s\n", a && b ? "ok" : "FAIL");
  return !(a && b);
}
