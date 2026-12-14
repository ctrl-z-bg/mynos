# jsd-v8

MyNOS's JavaScript service, `js`, on V8 13.6 (Chrome's and Node.js's
engine) in place of QuickJS-ng. Ariadne's pages use it with nothing to
set: it answers the same requests (js/1) as the built-in `jsd`.

    pkg install jsd-v8      V8 serves js: at once if no page is open, else
                            from the next boot
    pkg use js              which engines there are, and the one in use
    pkg use js jsd          back to the built-in one
    pkg use js jsd-v8       V8 again
    pkg remove jsd-v8       the built-in one serves again

V8 compiles the JavaScript that runs often, so heavy pages respond sooner;
it takes more memory and disk. For x86-64 and AArch64 (the Raspberry Pi 4
and 400). MyNOS 2.1 or later (on 2.0.1 and 2.0.x, the build for 2.0).

If it ends more than a few times in a minute, init starts the built-in
engine in its place, and says so in the log.

jsd-v8 itself is GPL-2.0-or-later (LICENSE). V8 is under the BSD licence,
ICU under the Unicode licence, mbedTLS under Apache-2.0 or GPL-2.0-or-later:
their texts are in licenses/.
