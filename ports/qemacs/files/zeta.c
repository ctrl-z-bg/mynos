/*
 * Zeta language mode for QEmacs (MyNOS: ports/qemacs).
 *
 * Zeta is MyNOS's language for games on Z80 machines (packages/zeta:
 * doc/SPEC.md; its lexer, src/syntax.ml). Comments from # to the end of
 * the line; strings "..." with \ escapes, on one line; a character 'a';
 * numbers 10, 0x1F, 0b1010, 1_000, 1.5 (fixed point; 0..9 a range). The
 * words: control, the declarations' heads, the types, the commands and
 * the vocabulary (moves, hurt, fire...); the others are names.
 *
 * MIT licence, as QEmacs.
 */

#include "qe.h"

static char const zeta_keywords[] = {
    "|if|elif|else|when|for|in|while|loop|repeat|until|break|continue"
    "|return|and|or|not|has|true|false"
    "|unless"                        /* controls: a source unless NAME (SPEC B4) */
    "|"
};

static char const zeta_types[] = {
    "|u8|i8|u16|i16|bool|fix|ufix|str|enum|flags"
    "|"
};

/* the heads of the declarations */
static char const zeta_declarations[] = {
    "|game|main|actor|object|scene|screen|proc|inline|fn|const|var|let"
    "|type|rom|world|map|room|arena|image|palette|tiles|font|sprite|sprites"
    "|song|sfx|cheat|music|rules|hud|controls|control|waves|wave|formation"
    "|script|bank|asm|use|canvas|view"
    "|rooms|iso"                     /* world W = rooms/iso "FILE" (SPEC C14) */
    "|"
};

/* the commands, the events and the vocabulary */
static char const zeta_commands[] = {
    "|spawn|kill|update|draw|text|say|clear|wait|play|beep|fade|go"
    "|restart|over|done|lose|skip|pass|log|on|once|every|after|enter"
    "|vblank|tick|hit|hits|held|pressed|released|moves|hurt|harms"
    "|strikes|fire|anims|bounds|score|lives|hp"
    "|volume|tempo|resume"           /* music volume n, sound S volume n, music tempo d (SPEC B3), music resume S */
    "|walker|place|hide|refresh|turns|steps|stride|stand|slide|fall|bound|blocked|face_at" /* isometric worlds (SPEC C14) */
    "|backdrop|turn"                 /* the large sprites' background, a sheet turned (SPEC B2) */
    "|loading|title"                 /* game … loading "f.png" [title "t.png"]: the Spectrum's loading screen, the screen it ends on (SPEC A1) */
    "|cells"                         /* game … cells: the Spectrum's cells on the MSX's screen 2 (SPEC A1); a picture's cells */
    "|latch"                         /* controls: latch NAME = key K (SPEC B4) */
    "|"
};

enum {
    ZETA_STYLE_TEXT        = QE_STYLE_DEFAULT,
    ZETA_STYLE_COMMENT     = QE_STYLE_COMMENT,
    ZETA_STYLE_STRING      = QE_STYLE_STRING,
    ZETA_STYLE_NUMBER      = QE_STYLE_NUMBER,
    ZETA_STYLE_KEYWORD     = QE_STYLE_KEYWORD,
    ZETA_STYLE_TYPE        = QE_STYLE_TYPE,
    ZETA_STYLE_DECLARATION = QE_STYLE_FUNCTION,
    ZETA_STYLE_COMMAND     = QE_STYLE_KEYWORD,    /* (variable is near the text) */
};

static void zeta_colorize_line(QEColorizeContext *cp,
                               const char32_t *str, int n,
                               QETermStyle *sbuf, ModeDef *syn)
{
    int i = 0, start, len, style;
    char32_t c;
    char word[64];

    while (i < n) {
        start = i;
        c = str[i++];
        if (c == '#') {                       /* a comment, to the end */
            i = n;
            SET_STYLE(sbuf, start, i, ZETA_STYLE_COMMENT);
            continue;
        }
        if (c == '"') {                       /* a string, on its line */
            while (i < n) {
                c = str[i++];
                if (c == '\\' && i < n)
                    i++;
                else if (c == '"')
                    break;
            }
            SET_STYLE(sbuf, start, i, ZETA_STYLE_STRING);
            continue;
        }
        if (c == '\'' && i + 1 < n && str[i + 1] == '\'') {   /* 'a' */
            i += 2;
            SET_STYLE(sbuf, start, i, ZETA_STYLE_STRING);
            continue;
        }
        if (qe_isdigit(c)) {                  /* the lexer's: digits, letters, _ */
            while (i < n && qe_isalnum_(str[i]))
                i++;
            if (i + 1 < n && str[i] == '.' && qe_isdigit(str[i + 1])) {
                for (i += 1; i < n && (qe_isdigit(str[i]) || str[i] == '_'); i++)
                    continue;
            }
            SET_STYLE(sbuf, start, i, ZETA_STYLE_NUMBER);
            continue;
        }
        if (qe_isalpha_(c)) {
            len = 0;
            word[len++] = c;
            for (; i < n && qe_isalnum_(str[i]); i++) {
                if (len < countof(word) - 1)
                    word[len++] = str[i];
            }
            word[len] = '\0';
            if (strfind(syn->keywords, word))
                style = ZETA_STYLE_KEYWORD;
            else if (strfind(syn->types, word))
                style = ZETA_STYLE_TYPE;
            else if (strfind(zeta_declarations, word))
                style = ZETA_STYLE_DECLARATION;
            else if (strfind(zeta_commands, word))
                style = ZETA_STYLE_COMMAND;
            else
                continue;
            SET_STYLE(sbuf, start, i, style);
            continue;
        }
    }
}

static ModeDef zeta_mode = {
    .name = "Zeta",
    .extensions = "zt",
    .keywords = zeta_keywords,
    .types = zeta_types,
    .colorize_func = zeta_colorize_line,
};

static int zeta_init(QEmacsState *qs)
{
    qe_register_mode(qs, &zeta_mode, MODEF_SYNTAX);
    return 0;
}

qe_module_init(zeta_init);
