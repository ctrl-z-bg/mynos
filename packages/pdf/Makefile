# The PDF reader (doc/decisions/pdf.md): the package pdf (packages/pdf/spec,
# built by tools/pkg-build.sh). Its core does no input or output, so that it
# is checked on the host, in the dev container:
#
#   make test       the core's checks (test_pdf.ml)
#   make tables     pdf_tables.ml again (needs gs and TeX Live's glyph list)

CORE = pdf_tables.ml glyphs.ml mac_names.ml pdfobj.ml filters.ml pdffile.ml crypt.ml doc.ml \
	path.ml raster.ml truetype.ml cff.ml type1.ml cmap.ml font.ml fn.ml colour.ml render.ml

test: $(CORE) test_pdf.ml
	mkdir -p host
	cp $(CORE) test_pdf.ml host/
	cd host && ocamlc -o test_pdf $(CORE) test_pdf.ml && ./test_pdf

tables:
	python3 gen-tables.py > pdf_tables.ml

clean:
	rm -rf host *.cm[io]

.PHONY: test tables clean
