/* displayd's text in an antialiased TrueType face (aafont.c, mynos-uqow) */
int aa_load(const char * regular, const char * bold);
const unsigned char * aa_glyph(unsigned int u, int bold, int * w, int * h, int * left, int * top);
