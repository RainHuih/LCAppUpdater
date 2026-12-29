# Vendored md4c

- Upstream: https://github.com/mity/md4c
- Version: v0.6.0
- License: MIT (see LICENSE.md; copyright notices also remain in md4c.c/md4c.h)
- Vendored files: `md4c.c`, `md4c.h`, `LICENSE.md` (unmodified upstream parser)
- Local integration: `Sources/LCUpdaterMarkdownPolicy.m` maps md4c callbacks to
  LCAppUpdater's attributed-string renderer. The HTML renderer (md4c-html)
  is not vendored.
