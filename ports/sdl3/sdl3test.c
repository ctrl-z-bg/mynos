/*
 * sdl3test (ports/sdl3): SDL 3 on MyNOS, looked at.
 *
 * A resizable window drawn by SDL's renderer (software, on the window's
 * framebuffer): eight bars that move, a square that follows the pointer.
 * Every key (scancode and keycode), text typed, button, wheel and window
 * event is written to stdout and to the log, if one is given. A tone of
 * 440 Hz on SDL's audio stream at the start (--tone), and on T. F: the
 * whole screen and back. Esc, or the window's close: the end.
 *
 *   sdl3test [--frames N] [--log FILE] [--tone]
 *
 * MyNOS team, 2026. zlib licence, as SDL 3.
 */
#include <SDL3/SDL.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static FILE *logfile;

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

int main(int argc, char **argv)
{
    SDL_Window *win;
    SDL_Renderer *ren;
    SDL_AudioStream *audio = NULL;
    SDL_AudioSpec spec = { SDL_AUDIO_F32, 1, 48000 };
    long frames = -1, n = 0;
    int i, done = 0, want_tone = 0;
    float px = -100, py = -100;

    for (i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "--frames") && i + 1 < argc) {
            frames = atol(argv[++i]);
        } else if (!strcmp(argv[i], "--log") && i + 1 < argc) {
            logfile = fopen(argv[++i], "w");
        } else if (!strcmp(argv[i], "--tone")) {
            want_tone = 1;
        }
    }
    setvbuf(stdout, NULL, _IONBF, 0);
    if (!SDL_Init(SDL_INIT_VIDEO | SDL_INIT_AUDIO)) {
        say("init: %s", SDL_GetError());
        return 1;
    }
    say("SDL %d.%d.%d, video %s, audio %s", SDL_MAJOR_VERSION, SDL_MINOR_VERSION, SDL_MICRO_VERSION,
        SDL_GetCurrentVideoDriver(), SDL_GetCurrentAudioDriver());
    if (!SDL_CreateWindowAndRenderer("SDL 3 on MyNOS", 480, 300, SDL_WINDOW_RESIZABLE, &win, &ren)) {
        say("window: %s", SDL_GetError());
        return 1;
    }
    say("renderer %s", SDL_GetRendererName(ren));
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
                if (e.type == SDL_EVENT_KEY_DOWN && e.key.key == SDLK_ESCAPE) {
                    done = 1;
                } else if (e.type == SDL_EVENT_KEY_DOWN && e.key.key == SDLK_F && !e.key.repeat) {
                    SDL_SetWindowFullscreen(win, !(SDL_GetWindowFlags(win) & SDL_WINDOW_FULLSCREEN));
                } else if (e.type == SDL_EVENT_KEY_DOWN && e.key.key == SDLK_T && !e.key.repeat) {
                    tone(audio);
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
        SDL_GetRenderOutputSize(ren, &w, &h);
        for (i = 0; i < 8; i++) {
            SDL_FRect r = { (float)(i * w / 8), 0, (float)(w / 8 + 1), (float)h };
            SDL_SetRenderDrawColor(ren, (Uint8)((i & 1) * 255 ^ (n & 255)), (Uint8)((i & 2) * 127),
                                   (Uint8)((i & 4) * 63), 255);
            SDL_RenderFillRect(ren, &r);
        }
        {
            SDL_FRect r = { px - 10, py - 10, 20, 20 };
            SDL_SetRenderDrawColor(ren, 255, 255, 255, 255);
            SDL_RenderFillRect(ren, &r);
        }
        SDL_RenderPresent(ren);
        SDL_Delay(16);
        n++;
    }
    say("%ld frames", n);
    if (audio) {
        SDL_DestroyAudioStream(audio);
    }
    SDL_DestroyRenderer(ren);
    SDL_DestroyWindow(win);
    SDL_Quit();
    if (logfile) {
        fclose(logfile);
    }
    return 0;
}
