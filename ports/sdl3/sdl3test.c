/*
 * sdl3test (ports/sdl3): SDL 3 on MyNOS, looked at.
 *
 * A resizable window: eight bars that move and a square that follows the
 * pointer, drawn by SDL's renderer (software, on the window's framebuffer);
 * with --surface, drawn on the window's surface itself, the bars once and
 * then only the square's rectangles each frame (what the driver must keep
 * whole across its two buffers); with --stretch, drawn in a texture of 320 x
 * 200 enlarged to the window, black around it, as emulators draw (the driver
 * gives it to the display as a layer: SDL's video log, in the log, says so). Every key (scancode and keycode), text
 * typed, button, wheel and window event is written to stdout and to the
 * log, if one is given. Keys:
 *   T  a tone of 440 Hz (also --tone, at the start)
 *   F  the whole screen at the screen's size, and back
 *   M  the whole screen at 640 x 480 (a mode, enlarged by the display), and back
 *   C  the clipboard: a text copied, then read back
 *   P  the window moved to 200, 150
 *   Esc, or the window's close: the end
 *
 *   sdl3test [--frames N] [--log FILE] [--tone] [--surface] [--stretch]
 *            [--fast] [--full] [--no-buffers] [--pattern]
 *
 * --pattern (the suite's check, tests/sdl3: mynos-7wqy.46): on the whole
 * screen, on the window's surface, a known pattern of cells drawn in
 * pieces, each piece shown alone (half a row at a time, then some cells
 * changed one by one, these drawn at the pixels' first address, as an SDL 2
 * program through sdl2-compat does: DOSBox-X's text half old before
 * e64b9fac); the surface's pixels must keep their address from one show to
 * the next, and the screen, read back whole, must be the pattern (tests/sdl3/pattern.py, the same cells' colours). "pattern: drawn"
 * in the log, then Esc ends it.
 *
 * --fast: no wait between frames and no vsync, the frames a second said at
 * the end (with --frames and --full: a measure); --no-buffers: the driver's
 * older way, its pixels copied by displayd (SDL_MYNOS_NO_BUFFERS), to
 * compare.
 *
 * MyNOS team, 2026. zlib licence, as SDL 3.
 */
#include <SDL3/SDL.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static FILE *logfile;

/* SDL's own log lines, to the log too */
static void SDLCALL sdl_log(void *unused, int category, SDL_LogPriority priority, const char *message)
{
    (void)unused;
    (void)category;
    (void)priority;
    printf("SDL: %s\n", message);
    if (logfile) {
        fprintf(logfile, "SDL: %s\n", message);
        fflush(logfile);
    }
}

static void say(const char *fmt, ...)
{
    char line[256];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(line, sizeof line, fmt, ap);
    va_end(ap);
    printf("sdl3test: %s\n", line);
    if (logfile) {
        fprintf(logfile, "%s\n", line);
        fflush(logfile);
    }
}

/* a second of a 440 Hz tone, to the stream */
static void tone(SDL_AudioStream *s)
{
    static float buf[48000];
    int i;
    if (!s) {
        return;
    }
    for (i = 0; i < 48000; i++) {
        buf[i] = 0.25f * SDL_sinf(2.0f * SDL_PI_F * 440.0f * (float)i / 48000.0f);
    }
    SDL_PutAudioStreamData(s, buf, sizeof buf);
    say("tone: 1 s queued");
}

static void bar_colour(int i, long n, Uint8 *r, Uint8 *g, Uint8 *b)
{
    *r = (Uint8)((i & 1) * 255 ^ (n & 255));
    *g = (Uint8)((i & 2) * 127);
    *b = (Uint8)((i & 4) * 63);
}

/* --surface: the bars on the window's surface, all of it */
static void surface_bars(SDL_Window *win, long n)
{
    SDL_Surface *s = SDL_GetWindowSurface(win);
    int i;
    if (!s) {
        say("surface: %s", SDL_GetError());
        return;
    }
    for (i = 0; i < 8; i++) {
        SDL_Rect r = { i * s->w / 8, 0, s->w / 8 + 1, s->h };
        Uint8 cr, cg, cb;
        bar_colour(i, n, &cr, &cg, &cb);
        SDL_FillSurfaceRect(s, &r, SDL_MapSurfaceRGB(s, cr, cg, cb));
    }
    SDL_UpdateWindowSurface(win);
}

/* --pattern: the cells, and their colours (tests/sdl3/pattern.py: the same) */
#define PAT_ROWS 12
#define PAT_COLS 16
static void pattern_colour(int r, int c, int changed, Uint8 *cr, Uint8 *cg, Uint8 *cb)
{
    *cr = (Uint8)(c * 16 + 8);
    *cg = (Uint8)(r * 20 + 10);
    *cb = (Uint8)(((r * PAT_COLS + c) * 37) & 255);
    if (changed) {
        *cr ^= 255; *cg ^= 255; *cb ^= 255;
    }
}

static SDL_Rect pattern_cell(SDL_Surface *s, int r, int c)
{
    SDL_Rect x;
    x.x = c * s->w / PAT_COLS;
    x.y = r * s->h / PAT_ROWS;
    x.w = (c + 1) * s->w / PAT_COLS - x.x;
    x.h = (r + 1) * s->h / PAT_ROWS - x.y;
    return x;
}

static int pattern(void)
{
    SDL_Window *win = SDL_CreateWindow("SDL 3 on MyNOS (pattern)", 640, 480, SDL_WINDOW_FULLSCREEN);
    SDL_Surface *s, *kept;
    void *first;
    int r, c, h, shows = 0, moved = 0, done = 0;
    Uint64 t0;
    if (!win) {
        say("window: %s", SDL_GetError());
        return 1;
    }
    SDL_Delay(500);
    SDL_PumpEvents();
    s = SDL_GetWindowSurface(win);
    if (!s) {
        say("surface: %s", SDL_GetError());
        return 1;
    }
    first = s->pixels;
    kept = SDL_CreateSurfaceFrom(s->w, s->h, s->format, first, s->pitch);   /* the first address */
    if (!kept) {
        say("surface: %s", SDL_GetError());
        return 1;
    }
    say("pattern: surface %dx%d, %s", s->w, s->h, SDL_GetPixelFormatName(s->format));
    SDL_FillSurfaceRect(s, NULL, SDL_MapSurfaceRGB(s, 0, 0, 0));
    SDL_UpdateWindowSurface(win);
    /* show after show, the surface the same: its pixels where they were */
#define PAT_SHOWN(rects, n) do { \
        SDL_UpdateWindowSurfaceRects(win, rects, n); shows++; SDL_Delay(15); SDL_PumpEvents(); \
        s = SDL_GetWindowSurface(win); \
        if (!s) { say("surface: %s", SDL_GetError()); return 1; } \
        if (s->pixels != first && !moved++) say("pattern: the pixels moved at show %d", shows); \
    } while (0)
    for (r = 0; r < PAT_ROWS; r++)
        for (h = 0; h < 2; h++) {             /* half a row, shown alone */
            SDL_Rect u = pattern_cell(s, r, h * PAT_COLS / 2), last = pattern_cell(s, r, h * PAT_COLS / 2 + PAT_COLS / 2 - 1);
            u.w = last.x + last.w - u.x;
            for (c = h * PAT_COLS / 2; c < (h + 1) * PAT_COLS / 2; c++) {
                SDL_Rect x = pattern_cell(s, r, c);
                Uint8 cr, cg, cb;
                pattern_colour(r, c, 0, &cr, &cg, &cb);
                SDL_FillSurfaceRect(s, &x, SDL_MapSurfaceRGB(s, cr, cg, cb));
            }
            PAT_SHOWN(&u, 1);
        }
    for (r = 0; r < PAT_ROWS; r++)            /* some cells changed, each shown alone, */
        for (c = 0; c < PAT_COLS; c++)        /* drawn at the first address */
            if ((r + c) % 5 == 0) {
                SDL_Rect x = pattern_cell(kept, r, c);
                Uint8 cr, cg, cb;
                pattern_colour(r, c, 1, &cr, &cg, &cb);
                SDL_FillSurfaceRect(kept, &x, SDL_MapSurfaceRGB(kept, cr, cg, cb));
                PAT_SHOWN(&x, 1);
            }
    say("pattern: drawn, %d shows, the pixels %s", shows, moved ? "moved" : "kept");
    t0 = SDL_GetTicks();
    while (!done && SDL_GetTicks() - t0 < 300000) {
        SDL_Event e;
        while (SDL_PollEvent(&e))
            if ((e.type == SDL_EVENT_KEY_DOWN && e.key.key == SDLK_ESCAPE) || e.type == SDL_EVENT_QUIT ||
                e.type == SDL_EVENT_WINDOW_CLOSE_REQUESTED)
                done = 1;
        SDL_Delay(20);
    }
    say("pattern: the end");
    SDL_DestroySurface(kept);
    SDL_DestroyWindow(win);
    SDL_Quit();
    return moved ? 2 : 0;
}

int main(int argc, char **argv)
{
    SDL_Window *win;
    SDL_Renderer *ren = NULL;
    SDL_AudioStream *audio = NULL;
    SDL_AudioSpec spec = { SDL_AUDIO_F32, 1, 48000 };
    long frames = -1, n = 0;
    int i, done = 0, want_tone = 0, surface = 0, modes = 0, redraw = 1, fast = 0, full = 0, stretch = 0, pat = 0;
    SDL_Texture *tex = NULL;
    Uint64 t0;
    float px = -100, py = -100;
    SDL_Rect last = { 0, 0, 0, 0 };            /* --surface: the square's last place */
    SDL_DisplayMode **list;

    for (i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "--frames") && i + 1 < argc) {
            frames = atol(argv[++i]);
        } else if (!strcmp(argv[i], "--log") && i + 1 < argc) {
            logfile = fopen(argv[++i], "w");
        } else if (!strcmp(argv[i], "--tone")) {
            want_tone = 1;
        } else if (!strcmp(argv[i], "--surface")) {
            surface = 1;
        } else if (!strcmp(argv[i], "--stretch")) {
            stretch = 1;
        } else if (!strcmp(argv[i], "--fast")) {
            fast = 1;
        } else if (!strcmp(argv[i], "--full")) {
            full = 1;
        } else if (!strcmp(argv[i], "--pattern")) {
            pat = 1;
        } else if (!strcmp(argv[i], "--no-buffers")) {
            SDL_setenv_unsafe("SDL_MYNOS_NO_BUFFERS", "1", 1);
        }
    }
    setvbuf(stdout, NULL, _IONBF, 0);
    SDL_SetLogOutputFunction(sdl_log, NULL);
    SDL_SetLogPriority(SDL_LOG_CATEGORY_VIDEO, SDL_LOG_PRIORITY_DEBUG);
    if (!SDL_Init(SDL_INIT_VIDEO | SDL_INIT_AUDIO)) {
        say("init: %s", SDL_GetError());
        return 1;
    }
    say("SDL %d.%d.%d, video %s, audio %s", SDL_MAJOR_VERSION, SDL_MINOR_VERSION, SDL_MICRO_VERSION,
        SDL_GetCurrentVideoDriver(), SDL_GetCurrentAudioDriver());
    if (pat)
        return pattern();
    list = SDL_GetFullscreenDisplayModes(SDL_GetPrimaryDisplay(), &modes);
    say("%d modes, the largest %dx%d", modes, list && modes ? list[0]->w : 0, list && modes ? list[0]->h : 0);
    SDL_free(list);
    if (surface) {
        win = SDL_CreateWindow("SDL 3 on MyNOS (surface)", 480, 300, SDL_WINDOW_RESIZABLE);
        if (!win) {
            say("window: %s", SDL_GetError());
            return 1;
        }
    } else {
        if (!SDL_CreateWindowAndRenderer("SDL 3 on MyNOS", 480, 300, SDL_WINDOW_RESIZABLE, &win, &ren)) {
            say("window: %s", SDL_GetError());
            return 1;
        }
        SDL_SetRenderVSync(ren, fast ? 0 : 1);
        say("renderer %s", SDL_GetRendererName(ren));
        if (stretch) {
            tex = SDL_CreateTexture(ren, SDL_PIXELFORMAT_XRGB8888, SDL_TEXTUREACCESS_STREAMING, 320, 200);
            if (!tex) {
                say("texture: %s", SDL_GetError());
                return 1;
            }
            SDL_SetTextureScaleMode(tex, SDL_SCALEMODE_NEAREST);
        }
    }
    SDL_StartTextInput(win);
    audio = SDL_OpenAudioDeviceStream(SDL_AUDIO_DEVICE_DEFAULT_PLAYBACK, &spec, NULL, NULL);
    if (audio) {
        SDL_ResumeAudioStreamDevice(audio);
        say("audio stream open");
    } else {
        say("audio: %s", SDL_GetError());
    }
    if (want_tone) {
        tone(audio);
    }
    if (full) {
        SDL_SetWindowFullscreen(win, true);
    }
    t0 = SDL_GetTicks();

    while (!done && (frames < 0 || n < frames)) {
        SDL_Event e;
        int w, h;
        while (SDL_PollEvent(&e)) {
            switch (e.type) {
            case SDL_EVENT_QUIT:
                say("quit");
                done = 1;
                break;
            case SDL_EVENT_KEY_DOWN:
            case SDL_EVENT_KEY_UP:
                say("key %s %s (scancode %d, key %s)%s", e.type == SDL_EVENT_KEY_DOWN ? "down" : "up",
                    SDL_GetScancodeName(e.key.scancode), e.key.scancode, SDL_GetKeyName(e.key.key),
                    e.key.repeat ? " repeat" : "");
                if (e.type != SDL_EVENT_KEY_DOWN || e.key.repeat) {
                    break;
                }
                if (e.key.key == SDLK_ESCAPE) {
                    done = 1;
                } else if (e.key.key == SDLK_F) {
                    SDL_SetWindowFullscreenMode(win, NULL);
                    SDL_SetWindowFullscreen(win, !(SDL_GetWindowFlags(win) & SDL_WINDOW_FULLSCREEN));
                } else if (e.key.key == SDLK_M) {
                    if (SDL_GetWindowFlags(win) & SDL_WINDOW_FULLSCREEN) {
                        SDL_SetWindowFullscreen(win, false);
                        SDL_SetWindowFullscreenMode(win, NULL);
                    } else {
                        SDL_DisplayMode mode;
                        if (SDL_GetClosestFullscreenDisplayMode(SDL_GetPrimaryDisplay(), 640, 480, 0, false, &mode)) {
                            SDL_SetWindowFullscreenMode(win, &mode);
                            SDL_SetWindowFullscreen(win, true);
                            say("mode %dx%d", mode.w, mode.h);
                        } else {
                            say("mode: %s", SDL_GetError());
                        }
                    }
                } else if (e.key.key == SDLK_T) {
                    tone(audio);
                } else if (e.key.key == SDLK_C) {
                    char *t;
                    if (!SDL_SetClipboardText("copied by sdl3test")) {
                        say("clipboard: %s", SDL_GetError());
                    }
                    t = SDL_GetClipboardText();
                    say("clipboard \"%s\"", t ? t : "");
                    SDL_free(t);
                } else if (e.key.key == SDLK_P) {
                    SDL_SetWindowPosition(win, 200, 150);
                    say("moved to 200,150");
                }
                break;
            case SDL_EVENT_TEXT_INPUT:
                say("text \"%s\"", e.text.text);
                break;
            case SDL_EVENT_MOUSE_MOTION:
                px = e.motion.x;
                py = e.motion.y;
                break;
            case SDL_EVENT_MOUSE_BUTTON_DOWN:
            case SDL_EVENT_MOUSE_BUTTON_UP:
                say("button %d %s at %.0f,%.0f", e.button.button,
                    e.type == SDL_EVENT_MOUSE_BUTTON_DOWN ? "down" : "up", e.button.x, e.button.y);
                break;
            case SDL_EVENT_MOUSE_WHEEL:
                say("wheel %.0f", e.wheel.y);
                break;
            case SDL_EVENT_WINDOW_RESIZED:
                say("resized %dx%d", e.window.data1, e.window.data2);
                redraw = 1;
                break;
            case SDL_EVENT_WINDOW_FOCUS_GAINED:
                say("focus gained");
                break;
            case SDL_EVENT_WINDOW_FOCUS_LOST:
                say("focus lost");
                break;
            case SDL_EVENT_WINDOW_CLOSE_REQUESTED:
                say("close requested");
                done = 1;
                break;
            }
        }
        if (surface) {
            /* the bars once (again after a resize), then only the square:
               the rest of the picture must stay as it was */
            SDL_Surface *s;
            if (redraw) {
                surface_bars(win, 0);
                redraw = 0;
                last.w = 0;
            }
            s = SDL_GetWindowSurface(win);
            if (s) {
                SDL_Rect r = { (int)px - 10, (int)py - 10, 20, 20 }, u[2];
                int k = 0;
                if (last.w) {                   /* (the old place: the bars it covered again) */
                    int b;
                    for (b = 0; b < 8; b++) {
                        SDL_Rect bar = { b * s->w / 8, 0, s->w / 8 + 1, s->h }, part;
                        Uint8 cr, cg, cb;
                        if (SDL_GetRectIntersection(&bar, &last, &part)) {
                            bar_colour(b, 0, &cr, &cg, &cb);
                            SDL_FillSurfaceRect(s, &part, SDL_MapSurfaceRGB(s, cr, cg, cb));
                        }
                    }
                    u[k++] = last;
                }
                SDL_FillSurfaceRect(s, &r, SDL_MapSurfaceRGB(s, 255, 255, 255));
                u[k++] = r;
                last = r;
                SDL_UpdateWindowSurfaceRects(win, u, k);
            }
        } else if (stretch) {
            /* the picture in the texture, 320 x 200; on the window, as large
               as fits at 16:10, black around it */
            SDL_FRect dst;
            void *pix;
            int tp;
            SDL_GetRenderOutputSize(ren, &w, &h);
            if ((Sint64)w * 200 <= (Sint64)h * 320) {
                dst.w = (float)w;
                dst.h = (float)(w * 200 / 320);
            } else {
                dst.h = (float)h;
                dst.w = (float)(h * 320 / 200);
            }
            dst.x = (float)(int)((w - dst.w) / 2);
            dst.y = (float)(int)((h - dst.h) / 2);
            if (redraw) {
                say("output %dx%d, the picture %.0fx%.0f at %.0f,%.0f", w, h, dst.w, dst.h, dst.x, dst.y);
                redraw = 0;
            }
            if (SDL_LockTexture(tex, NULL, &pix, &tp)) {
                int y, x, sx = (int)((px - dst.x) * 320 / dst.w), sy = (int)((py - dst.y) * 200 / dst.h);
                for (y = 0; y < 200; y++) {
                    Uint32 *row = (Uint32 *)((Uint8 *)pix + (size_t)y * tp);
                    for (x = 0; x < 320; x++) {
                        Uint8 cr, cg, cb;
                        bar_colour(x / 40, n, &cr, &cg, &cb);
                        row[x] = (x >= sx - 3 && x < sx + 3 && y >= sy - 3 && y < sy + 3) ? 0xFFFFFF
                                 : ((Uint32)cr << 16 | (Uint32)cg << 8 | cb);
                    }
                }
                SDL_UnlockTexture(tex);
            }
            SDL_SetRenderDrawColor(ren, 0, 0, 0, 255);
            SDL_RenderClear(ren);
            SDL_RenderTexture(ren, tex, NULL, &dst);
            SDL_RenderPresent(ren);
        } else {
            SDL_GetRenderOutputSize(ren, &w, &h);
            if (redraw) {
                say("output %dx%d", w, h);
                redraw = 0;
            }
            for (i = 0; i < 8; i++) {
                SDL_FRect r = { (float)(i * w / 8), 0, (float)(w / 8 + 1), (float)h };
                Uint8 cr, cg, cb;
                bar_colour(i, n, &cr, &cg, &cb);
                SDL_SetRenderDrawColor(ren, cr, cg, cb, 255);
                SDL_RenderFillRect(ren, &r);
            }
            {
                SDL_FRect r = { px - 10, py - 10, 20, 20 };
                SDL_SetRenderDrawColor(ren, 255, 255, 255, 255);
                SDL_RenderFillRect(ren, &r);
            }
            SDL_RenderPresent(ren);
        }
        if (!fast) {
            SDL_Delay(16);
        }
        n++;
    }
    if (fast) {
        Uint64 ms = SDL_GetTicks() - t0;
        say("%ld frames in %llu ms: %.1f a second", n, (unsigned long long)ms, ms ? n * 1000.0 / ms : 0.0);
    } else {
        say("%ld frames", n);
    }
    if (audio) {
        SDL_DestroyAudioStream(audio);
    }
    if (tex) {
        SDL_DestroyTexture(tex);
    }
    if (ren) {
        SDL_DestroyRenderer(ren);
    }
    SDL_DestroyWindow(win);
    SDL_Quit();
    if (logfile) {
        fclose(logfile);
    }
    return 0;
}
