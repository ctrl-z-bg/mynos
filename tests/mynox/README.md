# MyNOX's network tests (mynos-7wqy.17)

Used by `tools/run-tests.sh`, `sec_mynox` (lane c):

- `gitserve.py`: a git repository of one commit, written without git,
  served over HTTPS in git's dumb protocol, on the test container's
  loopback (MyNOX reaches it at 10.0.2.2).
- `ca.pem`: a certificate authority made for these tests alone, on
  2026-12-25, valid for 100 years. Its key was thrown away after signing.
- `server.pem`, `server.key`: a server certificate for 10.0.2.2 and
  localhost, signed by `ca.pem`.
- `wrong.pem`, `wrong.key`: one for another name (`other.example`), signed
  by the same authority, so it must be refused for its name.

The keys are test keys, published on purpose: nothing trusts `ca.pem`
outside these tests.
