# Chromium for Plasma Mobile

The branch `tuxling-156` of this fork is Chromium 156.0.8078.114 with the
Debian packaging, built into arm64 Debian packages for Linux phones that run
Plasma Mobile on Debian testing (Mobian). The packages `chromium`,
`chromium-common`, `chromium-l10n` and `chromium-sandbox` replace those of
Debian; their versions end in `+pd<n>`.

On top of the upstream tag the branch carries:

- the patches of the Debian package (salsa chromium-team, 156.0.8078.114-1)
  as one commit each; the hunks for DEPS subprojects, which are not part of
  this repository, stay in `debian/patches`;
- Wayland whenever a compositor is reachable, also without
  `XDG_SESSION_TYPE`;
- the Qt 6 integration (`use_qt6`), built against libstdc++ while the
  browser uses the system libc++ (`use_system_libcxx`);
- VA-API video decoding on SoC GPUs (render node of a platform device, e.g.
  Mali with libva-v4l2-request), without extra switches;
- `--use-mobile-user-agent` on Linux (enabled in `/etc/chromium.d/mobile`)
  and overlay scrollbars by default;
- code tuned for Cortex-A76/A55 (`debian/rules`).

The packages are built by the workflow `deb` (`.github/workflows`) on
GitHub's arm64 runners in several consecutive jobs; the last one uploads the
packages as the artifact `chromium_<version>_arm64` and the build tree as
`base`, from which the next build only rebuilds what changed. `debian/ci/source.sh`
prepares the same source tree locally: the release tarball of
chromium-linux-tarballs without the files Debian excludes, plus the diff of
this branch against the upstream tag.

This fork was developed with heavy AI assistance; review and release on the
device are done by a human.

---

# ![Logo](chrome/app/theme/chromium/product_logo_64.png) Chromium

Chromium is an open-source browser project that aims to build a safer, faster,
and more stable way for all users to experience the web.

The project's web site is https://www.chromium.org.

To check out the source code locally, don't use `git clone`! Instead,
follow [the instructions on how to get the code](docs/get_the_code.md).

Documentation in the source is rooted in [docs/README.md](docs/README.md).

Learn how to [Get Around the Chromium Source Code Directory
Structure](https://www.chromium.org/developers/how-tos/getting-around-the-chrome-source-code).

For historical reasons, there are some small top level directories. Now the
guidance is that new top level directories are for product (e.g. Chrome,
Android WebView, Ash). Even if these products have multiple executables, the
code should be in subdirectories of the product.

If you found a bug, please file it at https://crbug.com/new.
