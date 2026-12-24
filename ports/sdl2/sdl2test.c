/*
 * sdl2test (ports/sdl2): SDL 2's interface on MyNOS (sdl2-compat on SDL 3),
 * looked at.
 *
 * A resizable window: eight bars that move and a square that follows the
 * pointer, drawn by SDL 2's renderer; with --surface, on the window's surface
 * (SDL_GetWindowSurface, SDL_UpdateWindowSurface), as older programs draw.
 * Every key (scancode and keycode), text typed, button, wheel and window
 * event is written to stdout and to the log, if one is given. The sound is
 * SDL 2's own way, a callback asking for samples. Keys:
 *   T  a tone of 440 Hz for a second (also --tone, at the start)
 *   F  the whole screen at the screen's size, and back
 *   M  the whole screen at 640 x 480 (SDL_SetWindowDisplayMode), and back
 *   C  the clipboard: a text copied, then read back
 *   P  the window moved to 200, 150
 *   Esc, or the window's close: the end
 *
 *   sdl2test [--frames N] [--log FILE] [--tone] [--surface]
 *
 * MyNOS team, 2026. zlib licence, as SDL.
 */
#include <SDL.h>
#include <math.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static FILE *logfile;
static SDL_atomic_t tone_left;           /* samples of the tone still to give */
static int tone_at;

static void say(const char *fmt, ...)
{
    char line[256];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(line, sizeof line, fmt, ap);
    va_end(ap);
    printf("sdl2test: %s\n", line);
    if (logfile) {
        fprintf(logfile, "%s\n", line);
        fflush(logfile);
    }
}

/* SDL 2's audio callback: the tone while there is some, else silence */
static void SDLCALL fill(void *unused, Uint8 *stream, int len)
{
    Sint16 *s = (Sint16 *)stream;
    int i, n = len / 4;                  /* stereo, 16 bits */
    (void)unused;
    for (i = 0; i < n; i++) {
        Sint16 v = 0;
        if (SDL_AtomicGet(&tone_left) > 0) {
            v = (Sint16)(8000.0 * sin(2.0 * M_PI * 440.0 * tone_at++ / 48000.0));
            SDL_AtomicAdd(&tone_left, -1);
        }
        s[2 * i] = s[2 * i + 1] = v;
    }
}

static void tone(SDL_AudioDeviceID dev)
{
    if (dev) {
        SDL_AtomicSet(&tone_left, 48000);
        say("tone: 1 s");
    }
}

static void bar_colour(int i, long n, Uint8 *r, Uint8 *g, Uint8 *b)
{
    *r = (Uint8)((i & 1) * 255 ^ (n & 255));
    *g = (Uint8)((i & 2) * 127);
    *b = (Uint8)((i & 4) * 63);
}

int main(int argc, char **argv)
{
    SDL_Window *win;
    SDL_Renderer *ren = NULL;
    SDL_AudioSpec want, got;
    SDL_AudioDeviceID dev;
    SDL_DisplayMode dm;
    SDL_version v;
    long frames = -1, n = 0;
    int i, done = 0, want_tone = 0, surface = 0, redraw = 1;
    int px = -100, py = -100;

    for (i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "--frames") && i + 1 < argc) {
            frames = atol(argv[++i]);
        } else if (!strcmp(argv[i], "--log") && i + 1 < argc) {
            logfile = fopen(argv[++i], "w");
        } else if (!strcmp(argv[i], "--tone")) {
            want_tone = 1;
        } else if (!strcmp(argv[i], "--surface")) {
            surface = 1;
        }
    }
    setvbuf(stdout, NULL, _IONBF, 0);
    if (SDL_Init(SDL_INIT_VIDEO | SDL_INIT_AUDIO) < 0) {
        say("init: %s", SDL_GetError());
        return 1;
    }
    SDL_GetVersion(&v);
    say("SDL %d.%d.%d (built for %d.%d.%d), video %s, audio %s", v.major, v.minor, v.patch,
        SDL_MAJOR_VERSION, SDL_MINOR_VERSION, SDL_PATCHLEVEL,
        SDL_GetCurrentVideoDriver(), SDL_GetCurrentAudioDriver());
    if (SDL_GetDisplayMode(0, 0, &dm) == 0) {
        say("%d modes, the largest %dx%d", SDL_GetNumDisplayModes(0), dm.w, dm.h);
    }
    win = SDL_CreateWindow(surface ? "SDL 2 on MyNOS (surface)" : "SDL 2 on MyNOS",
                           SDL_WINDOWPOS_UNDEFINED, SDL_WINDOWPOS_UNDEFINED, 480, 300,
                           SDL_WINDOW_RESIZABLE);
    if (!win) {
        say("window: %s", SDL_GetError());
        return 1;
    }
    if (!surface) {
        SDL_RendererInfo info;
        ren = SDL_CreateRenderer(win, -1, SDL_RENDERER_PRESENTVSYNC);
        if (!ren) {
            say("renderer: %s", SDL_GetError());
            return 1;
        }
        SDL_GetRendererInfo(ren, &info);
        say("renderer %s", info.name);
    }
    SDL_zero(want);
    want.freq = 48000;
    want.format = AUDIO_S16SYS;
    want.channels = 2;
    want.samples = 1024;
    want.callback = fill;
    dev = SDL_OpenAudioDevice(NULL, 0, &want, &got, 0);
    if (dev) {
        say("audio open: %d Hz, %d channels, %d samples", got.freq, got.channels, got.samples);
        SDL_PauseAudioDevice(dev, 0);
    } else {
        say("audio: %s", SDL_GetError());
    }
    if (want_tone) {
        tone(dev);
    }

    while (!done && (frames < 0 || n < frames)) {
        SDL_Event e;
        int w, h;
        while (SDL_PollEvent(&e)) {
            switch (e.type) {
            case SDL_QUIT:
                say("quit");
                done = 1;
                break;
            case SDL_KEYDOWN:
            case SDL_KEYUP:
                say("key %s %s (scancode %d, key %s)%s", e.type == SDL_KEYDOWN ? "down" : "up",
                    SDL_GetScancodeName(e.key.keysym.scancode), e.key.keysym.scancode,
                    SDL_GetKeyName(e.key.keysym.sym), e.key.repeat ? " repeat" : "");
                if (e.type != SDL_KEYDOWN || e.key.repeat) {
                    break;
                }
                if (e.key.keysym.sym == SDLK_ESCAPE) {
                    done = 1;
                } else if (e.key.keysym.sym == SDLK_f) {
                    SDL_SetWindowFullscreen(win, (SDL_GetWindowFlags(win) & SDL_WINDOW_FULLSCREEN) ?
                                                 0 : SDL_WINDOW_FULLSCREEN_DESKTOP);
                } else if (e.key.keysym.sym == SDLK_m) {
                    if (SDL_GetWindowFlags(win) & SDL_WINDOW_FULLSCREEN) {
                        SDL_SetWindowFullscreen(win, 0);
                    } else {
                        SDL_DisplayMode want_mode = { 0, 640, 480, 0, NULL }, mode;
                        if (SDL_GetClosestDisplayMode(0, &want_mode, &mode)) {
                            SDL_SetWindowDisplayMode(win, &mode);
                            SDL_SetWindowFullscreen(win, SDL_WINDOW_FULLSCREEN);
                            say("mode %dx%d", mode.w, mode.h);
                        } else {
                            say("mode: %s", SDL_GetError());
                        }
                    }
                } else if (e.key.keysym.sym == SDLK_t) {
                    tone(dev);
                } else if (e.key.keysym.sym == SDLK_c) {
                    char *t;
                    if (SDL_SetClipboardText("copied by sdl2test") < 0) {
                        say("clipboard: %s", SDL_GetError());
                    }
                    t = SDL_GetClipboardText();
                    say("clipboard \"%s\"", t ? t : "");
                    SDL_free(t);
                } else if (e.key.keysym.sym == SDLK_p) {
                    SDL_SetWindowPosition(win, 200, 150);
                    say("moved to 200,150");
                }
                break;
            case SDL_TEXTINPUT:
                say("text \"%s\"", e.text.text);
                break;
            case SDL_MOUSEMOTION:
                px = e.motion.x;
                py = e.motion.y;
                break;
            case SDL_MOUSEBUTTONDOWN:
            case SDL_MOUSEBUTTONUP:
                say("button %d %s at %d,%d", e.button.button,
                    e.type == SDL_MOUSEBUTTONDOWN ? "down" : "up", e.button.x, e.button.y);
                break;
            case SDL_MOUSEWHEEL:
                say("wheel %d", e.wheel.y);
                break;
            case SDL_WINDOWEVENT:
                switch (e.window.event) {
                case SDL_WINDOWEVENT_SIZE_CHANGED:
                    say("size changed %dx%d", e.window.data1, e.window.data2);
                    redraw = 1;
                    break;
                case SDL_WINDOWEVENT_FOCUS_GAINED:
                    say("focus gained");
                    break;
                case SDL_WINDOWEVENT_FOCUS_LOST:
                    say("focus lost");
                    break;
                case SDL_WINDOWEVENT_CLOSE:
                    say("close");
                    done = 1;
                    break;
                }
                break;
            }
        }
        if (surface) {
            SDL_Surface *s = SDL_GetWindowSurface(win);
            if (!s) {
                say("surface: %s", SDL_GetError());
                break;
            }
            if (redraw) {
                say("surface %dx%d", s->w, s->h);
                redraw = 0;
            }
            for (i = 0; i < 8; i++) {
                SDL_Rect r = { i * s->w / 8, 0, s->w / 8 + 1, s->h };
                Uint8 cr, cg, cb;
                bar_colour(i, n, &cr, &cg, &cb);
                SDL_FillRect(s, &r, SDL_MapRGB(s->format, cr, cg, cb));
            }
            {
                SDL_Rect r = { px - 10, py - 10, 20, 20 };
                SDL_FillRect(s, &r, SDL_MapRGB(s->format, 255, 255, 255));
            }
            SDL_UpdateWindowSurface(win);
            SDL_Delay(16);
        } else {
            SDL_GetRendererOutputSize(ren, &w, &h);
            if (redraw) {
                say("output %dx%d", w, h);
                redraw = 0;
            }
            for (i = 0; i < 8; i++) {
                SDL_Rect r = { i * w / 8, 0, w / 8 + 1, h };
                Uint8 cr, cg, cb;
                bar_colour(i, n, &cr, &cg, &cb);
                SDL_SetRenderDrawColor(ren, cr, cg, cb, 255);
                SDL_RenderFillRect(ren, &r);
            }
            {
                SDL_Rect r = { px - 10, py - 10, 20, 20 };
                SDL_SetRenderDrawColor(ren, 255, 255, 255, 255);
                SDL_RenderFillRect(ren, &r);
            }
            SDL_RenderPresent(ren);
        }
        n++;
    }
    say("%ld frames", n);
    if (dev) {
        SDL_CloseAudioDevice(dev);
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
