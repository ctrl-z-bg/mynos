# Ariadne, MyNOS's new browser (doc/decisions/browser.md, BROWSER-TODO.md).
# Built in the dev container (tools/build-all.sh); it runs from the system
# RAM disk.
#
#   make            ariadne.byte, for MyNOS
#   make test       the core's checks and html5lib-tests, run here
#                   (in the container: tools/test-ariadne.sh)
#   make test-html5lib-verbose   every failure of html5lib-tests, explained
#   make expected   (re)write tests/expected/NAME.txt for every test page: read them!

OCAMLC = ocamlc -use-prims ../mynos-runtime/primitives -I ../mynos-lib/ocaml -I +unix -I +threads -noautolink
MYNOS = ../mynos-lib/ocaml/mynos.cmi ../mynos-lib/ocaml/mynos.cma ../mynos-runtime/primitives

PAGES = $(sort $(wildcard pages/*.html))
EXPECTED = $(sort $(wildcard tests/expected/*.txt))
EXPECTED_LAYOUT = $(sort $(wildcard tests/expected-layout/*.txt))

# the engine's core: no input or output (the plan's rule 5), so it is
# built and checked on the host too
CORE = argb.cmo sha1.cmo par.cmo url.cmo request.cmo encoding_data.cmo encoding.cmo entities_data.cmo tokenizer.cmo dom.cmo nodes.cmo xml.cmo treebuilder.cmo \
	html.cmo text.cmo css.cmo css_data.cmo cssgrammar.cmo selector.cmo style.cmo ttf.cmo inflate.cmo brotli_data.cmo brotli.cmo woff2.cmo fonts.cmo forms.cmo cookies.cmo httpcache.cmo webvtt.cmo snap.cmo core_digest.cmo dom_api.cmo svg.cmo layout.cmo find.cmo places.cmo pages.cmo

all: ariadne.byte

core: $(CORE) expected.cmo expected_layout.cmo

ariadne.byte: $(CORE) loader.ml waker.ml websocket.ml media_element.ml check_images.ml check_js.ml js_prelude.ml js_webaudio.ml js_webrtc.ml scripts.ml ariadne.ml $(MYNOS)
	$(OCAMLC) mynos.cma unix.cma threads.cma -o $@ $(CORE) loader.ml waker.ml websocket.ml media_element.ml check_images.ml check_js.ml js_prelude.ml js_webaudio.ml js_webrtc.ml scripts.ml ariadne.ml

# generated at every make, replaced only when they change (so that a file
# copied back with an older date, as rsync does, still counts): the test
# pages, built into ariadne (about:test/NAME), their dumps, and the HTML
# Standard's named character references
pages.ml: FORCE
	sh gen-strings.sh pages $(PAGES) > $@.new
	cmp -s $@.new $@ && rm $@.new || mv $@.new $@
expected.ml: FORCE
	sh gen-strings.sh expected $(EXPECTED) > $@.new
	cmp -s $@.new $@ && rm $@.new || mv $@.new $@
expected_layout.ml: FORCE
	sh gen-strings.sh expected_layout $(EXPECTED_LAYOUT) > $@.new
	cmp -s $@.new $@ && rm $@.new || mv $@.new $@
# a colour's representation, the compiler's word size's (argb.mli,
# mynos-67if): an int on a 64-bit OCaml, an Int64 on a 32-bit one
argb.ml: FORCE
	cp argb_$$(ocamlc -config-var word_size).ml $@.new
	cmp -s $@.new $@ && rm $@.new || mv $@.new $@
argb.cmo: argb.cmi
sha1.ml: FORCE
	cp sha1_$$(ocamlc -config-var word_size).ml $@.new
	cmp -s $@.new $@ && rm $@.new || mv $@.new $@
sha1.cmo: sha1.cmi
brotli_data.ml: FORCE
	ocaml gen-brotli.ml ../third_party/brotli > $@.new
	cmp -s $@.new $@ && rm $@.new || mv $@.new $@
brotli.cmo: brotli_data.cmo
encoding_data.ml: FORCE
	ocaml gen-encodings.ml ../third_party/whatwg-encoding/encodings.json ../third_party/whatwg-encoding/indexes.json > $@.new
	cmp -s $@.new $@ && rm $@.new || mv $@.new $@
encoding.cmo: encoding_data.cmo
# the DOM's code, its digest: jsd keeps copies of the trees and answers
# their reads with this code (doc/decisions/libdom.md); only if its digest
# is this Ariadne's (the 64-bit builds compile jsd with the same rule)
DIGESTED = tokenizer.mli tokenizer.ml dom.mli dom.ml nodes.ml xml.ml treebuilder.ml html.mli html.ml text.mli text.ml \
	css.ml css_data.ml cssgrammar.ml selector.ml style.ml forms.ml webvtt.ml dom_api.ml
core_digest.ml: FORCE
	echo "let v = \"$$(cat $(DIGESTED) | md5sum | cut -c1-32)\"" > $@.new
	cmp -s $@.new $@ && rm $@.new || mv $@.new $@
entities_data.ml: FORCE
	sh gen-entities.sh ../third_party/whatwg-entities/entities.json > $@.new
	cmp -s $@.new $@ && rm $@.new || mv $@.new $@

%.cmi: %.mli
	ocamlc -c $<
%.cmo: %.ml
	ocamlc -c $<

# what each module needs
dom.cmo: dom.cmi
tokenizer.cmi: tokenizer.mli
tokenizer.cmo: tokenizer.cmi encoding.cmo entities_data.cmo
nodes.cmo: dom.cmi
xml.cmo: dom.cmi nodes.cmo entities_data.cmo
treebuilder.cmo: tokenizer.cmi dom.cmi nodes.cmo
html.cmi: dom.cmi encoding.cmo
html.cmo: html.cmi treebuilder.cmo encoding.cmo
text.cmi: dom.cmi
text.cmo: text.cmi
css.cmo: encoding.cmo
cssgrammar.cmo: css.cmo css_data.cmo
selector.cmo: css.cmo dom.cmi nodes.cmo
style.cmo: argb.cmo par.cmo css.cmo cssgrammar.cmo selector.cmo dom.cmi nodes.cmo
fonts.cmo: ttf.cmo inflate.cmo woff2.cmo style.cmo
forms.cmo: dom.cmi nodes.cmo text.cmo url.cmo fonts.cmo
webvtt.cmo: entities_data.cmo
dom_api.cmo: core_digest.cmo webvtt.cmo dom.cmi nodes.cmo xml.cmo cssgrammar.cmo style.cmo html.cmi selector.cmo css.cmo forms.cmo text.cmo ttf.cmo fonts.cmo
svg.cmo: style.cmo dom.cmi dom_api.cmo
layout.cmo: par.cmo style.cmo fonts.cmo forms.cmo svg.cmo dom.cmi nodes.cmo dom_api.cmo
find.cmo: layout.cmo fonts.cmo dom.cmi
places.cmo: url.cmo

# the checks, on the host's ocamlrun: the core's (tests/run_tests.ml), and
# html5lib-tests (tests/html5lib.ml, with a copy of MyNOS's Json)
tests/run_tests.byte: $(CORE) expected.cmo expected_layout.cmo tests/run_tests.ml
	ocamlc -I . -o $@ $(CORE) expected.cmo expected_layout.cmo tests/run_tests.ml

tests/json.ml: ../mynos-lib/ocaml/json.ml
	cp $< $@
tests/json.mli: ../mynos-lib/ocaml/json.mli
	cp $< $@
tests/html5lib.byte: $(CORE) tests/json.ml tests/json.mli tests/html5lib.ml
	ocamlc -I . -I tests -c tests/json.mli
	ocamlc -I . -I tests -o $@ $(CORE) tests/json.ml tests/html5lib.ml

# a page rendered to an image, as the window paints it (for comparing with
# a reference browser): ocamlrun tests/render.byte OUT.ppm W H FILE.html [CSS...]
tests/cssvalid.byte: $(CORE) tests/cssvalid.ml
	ocamlc -I . -o $@ $(CORE) tests/cssvalid.ml

tests/render.byte: $(CORE) tests/render.ml
	ocamlc -I . -o $@ $(CORE) tests/render.ml

# the stages timed on saved pages: ocamlrun tests/bench.byte FILE...
tests/bench.byte: $(CORE) tests/bench.ml
	ocamlc -I . -I +unix -o $@ unix.cma $(CORE) tests/bench.ml

# a CSS animation's frames timed (restyle, relayout): ocamlrun tests/anim_bench.byte FILE [FRAMES]
tests/anim_bench.byte: $(CORE) tests/anim_bench.ml
	ocamlc -I . -I +unix -o $@ unix.cma $(CORE) tests/anim_bench.ml

# a sheet a script grows, parsed again at each change: ocamlrun tests/sheet_bench.byte [RULES]
tests/sheet_bench.byte: $(CORE) tests/sheet_bench.ml
	ocamlc -I . -I +unix -o $@ unix.cma $(CORE) tests/sheet_bench.ml
# a large sheet parsed whole and in parts, compared: ocamlrun tests/sheet_split.byte FILE.css...
tests/sheet_split.byte: $(CORE) tests/sheet_split.ml
	ocamlc -I . -I +unix -o $@ unix.cma $(CORE) tests/sheet_split.ml

# the stages in several domains at once (mynos-3a9g.70): ocamlrun tests/parbench.byte DIR...
tests/parbench.byte: $(CORE) tests/parbench.ml $(MYNOS)
	$(OCAMLC) -I . -o $@ unix.cma $(CORE) tests/parbench.ml

HTML5LIB = ../third_party/html5lib-tests/tokenizer ../third_party/wpt-html-parsing

test: tests/run_tests.byte tests/html5lib.byte
	ocamlrun tests/run_tests.byte
	ocamlrun tests/html5lib.byte --fail-under 99.9 $(HTML5LIB)

test-html5lib-verbose: tests/html5lib.byte
	ocamlrun tests/html5lib.byte -v $(HTML5LIB)

expected: tests/run_tests.byte
	for f in $(PAGES); do n=$$(basename $$f .html); \
	  ocamlrun tests/run_tests.byte --print $$n > tests/expected/$$n.txt; \
	  ocamlrun tests/run_tests.byte --print-layout $$n > tests/expected-layout/$$n.txt; done

clean:
	rm -f *.cm[io] tests/*.cm[io] *.byte tests/*.byte *.new
	rm -f argb.ml sha1.ml brotli_data.ml pages.ml expected.ml expected_layout.ml entities_data.ml encoding_data.ml tests/json.ml tests/json.mli

FORCE:
.PHONY: all core test test-html5lib-verbose expected clean FORCE
