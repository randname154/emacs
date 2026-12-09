# GNU Emacs master: Windows-native Zig build

Base: upstream `master` at `8cf6961d42f66a0a20648ea915b542e458b424d8` (32.0.50).
The editor version is read from `configure.ac`. Pin Zig 0.17.0 and the
`x86_64-windows-gnu` baseline. The GNU ABI uses Zig's bundled MinGW-w64
headers/import libraries and the Windows UCRT. It is not an MSYS2 build.

## Build and package on native x64 Windows

Run from a fresh Git checkout, using the pinned Zig 0.17.0. No MSYS2,
shell recipes, Make, configure, pkg-config, or separate SDK are used for
the Zig build graph. Zig fetches the pinned GNU Texinfo source archive
to build the documentation tool; pass `-Dinfo=false` to skip the manuals
and that dependency:

```powershell
zig build --summary all
zig build package-win32 --summary all
.\zig-out\bin\emacs.exe -Q --batch --eval '(princ emacs-version)'
```

The install layout has `bin/emacs.exe`, its exact matching
`bin/emacs.pdmp`, `bin/runemacs.exe`, clients and utilities, and the Lisp
and data under `share/emacs/<version>`. `package-win32` archives that tree as
`emacs-<version>-x86_64-windows.zip` using standard ZIP Deflate compression.
Extract it wherever it will be used, then
run `bin/runemacs.exe`. It does not change the registry. Use a fresh
`--prefix` for distribution so stale files from earlier builds do not
enter the ZIP.

### Build stages

1. Compile the native build tools and C core; generate `globals.h` and
   `etc/DOC`, then stamp the executable's portable dump fingerprint.
2. In an isolated build-cache tree, generate charset maps and the early
   Unicode script/emoji tables from the checked-in source data. The
   source checkout is not used as an output directory.
3. Make `bootstrap-emacs.pdmp` with `temacs`. The resulting bootstrap
   Emacs generates the remaining Unicode Lisp, input methods,
   Semantic parsers, autoloads, custom/finder metadata and byte code.
4. Dump the final editor against the byte-compiled Lisp tree and
   install the matched executable and image. CI unpacks the ZIP in a
   different directory and checks the dump, Unicode, GBK, Lisp and
   runtime data from that location.
5. With Info enabled, build native `makeinfo` from pinned GNU Texinfo
   4.13a, the minimum supported by the initial migration baseline. Generate the
   Org-based manuals with the freshly built editor, render the manuals,
   and create the Info menu before archiving the install tree.

`win32-tools`, `win32-generators`, `win32-doc`, `win32-core`,
`win32-stamped-core`, `win32-utilities` and `test-win32` remain useful
diagnostic targets. The final editor graph executes Windows binaries
and requires a Windows host; cross-build diagnostics are not an
acceptance test.

## Generated Windows configuration

Zig emits the editor's `config.h` from the selected target and build
options. There is no frozen minimal editor config. Native features that
need no third-party SDK (Lisp threads, dynamic modules, Windows file
notifications, file ACLs, native image decoding and audio) are on by default and
can be disabled explicitly. Win32 toolkit scroll bars are mandatory
as in upstream. Use `-Denable-checking=true` for internal assertions. `zig build win32-config`
writes the generated header to `zig-out/build-config/config.h` without
building the editor. The built editor reports resolved feature switches in
`system-configuration-features` and `system-configuration-options`.

`win32-abi.zig` records the Windows GNU/UCRT ABI and Emacs/Gnulib port
contract; `profile/lib/` retains version-matched Gnulib wrapper headers.
Header availability is evaluated by the target C compiler. The ABI table
and wrappers are tied to this source snapshot and target, not a general
replacement for upstream configure probes on every OS/compiler. Review
them on Emacs, Zig or MinGW updates. The resource file, `epaths.h`,
`buildobj.h` and `globals.h` are generated separately. The Gnulib archive
used by the editor omits `regex.c`: the editor has its own implementation
and the taggers compile the Gnulib replacement separately.

## Linux cross-build verification

The C compilers/linkers target Windows. On Linux the editor steps need
explicit, matching *host* tools: the matching Emacs source's native make-docfile and a
native make-fingerprint rebuilt with this patch (supports `-o`). These
can be built once with the original Linux build; the Windows-native Zig
path uses the generators it builds itself.

```sh
zig build win32-tools win32-generators win32-doc win32-core win32-stamped-core \
  -Dhost-make-docfile=/absolute/path/to/host/make-docfile \
  -Dhost-make-fingerprint=/absolute/path/to/host/make-fingerprint
```

Cross-compiling and inspecting a PE file is not a Windows runtime test.

## Windows `configure` options and third-party dependencies

### Match a full upstream Windows configuration

The default stays dependency-light. To request the native Windows feature set
with the libraries listed in `nt/INSTALL.W64`, use:

```powershell
zig build package-win32 -Dprofile=upstream -Doptimize=ReleaseSafe
```

This enables the managed optional libraries, GMP, native Lisp preloading and
the managed SQLite extension API. Individual switches override the profile.
The native Lisp value `yes` is an alias for `preload` (upstream's default
when libgccjit is available), `no` is an alias for `false`, and the existing
`true` remains JIT-only. For a distribution ZIP comparable to a full GNU
Windows release, add `-Dwith-native-compilation=aot` to include the
remaining bundled native Lisp, not only the preloads. The separate GCC/JIT
SDK is not bundled inside the portable ZIP. To review package sizes and
contents without launching an executable, run
`python nt/zig/package-inventory.py <installed-dir-or-zip> --manifest files.tsv`.
The bundled TIFF library is named `libtiff-6.dll`. This upstream revision
only lists the older filenames in its Windows DLL lookup table. The isolated
CI records the stock result and also probes that same upstream executable with
the current filename registered for the probe only. The Zig package must find
its bundled DLL without this override and with GDI+ disabled.

Upstream's exact feature mix varies with its SDK and
configure flags; this profile is a starting point, not a claim of exact parity.

Use the same upstream source commit, Windows host, feature configuration and
DLL/toolchain availability for both installations. The comparison prints
configuration and runtime differences and exits nonzero when they disagree:

```powershell
pwsh -NoProfile -File nt/zig/compare-windows.ps1 -Upstream C:\upstream-emacs -ZigBuild C:\zig-emacs
```

It compares the configured feature set and probes library loading, native
compilation availability, Windows file watch registration, threads, modules,
IME API presence and DirectWrite availability. It does not test GUI rendering,
IME behavior, or every editor command. The package includes upstream's
`addpm.exe` and `rcs2log`; neither is run during build or installation.
Running `addpm.exe` explicitly can create shortcuts and write registry settings.

### Detailed library switches

Select libraries individually, or use `-Dwith-all=true` for the supported
optional-library set. Explicit false switches always take precedence.
Zig resolves enabled, version-pinned dependencies without searching
the machine's PATH, registry or pkg-config. The default with no library
switches uses only built-in Windows features. The installed editor
loads most optional libraries dynamically exactly as upstream does.

```powershell
zig build package-win32 -Doptimize=ReleaseSafe `
  -Dwith-zlib=true -Dwith-sqlite3=true -Dwith-tree-sitter=true

zig build package-win32 -Doptimize=ReleaseSafe -Dwith-all=true -Dwith-libgmp=true
```

Start with the same dependency switches you intend to build with:

```powershell
zig build fetch-deps -Dprofile=upstream -Dwith-native-compilation=aot -Dwith-tracy=true -Dinfo=true --summary all
```

`fetch-deps` downloads, verifies SHA-256, and extracts the selected archives
into Zig's build cache. It builds only the host-side preparation helper,
not Emacs or the dependency libraries. Normal builds also wait for this
stage before compiling. Options select only the required archives and
their transitive dependencies. Use the same options and caches when
building after prefetch. To fail on a cache miss rather than download
during that build, set `$env:EMACS_ZIG_DEPS_OFFLINE = '1'`.

`nt/zig/dependency-lock.zig` holds the source URLs, archive names,
SHA-256 hashes, and UCRT package versions and transitive dependencies.
Zig compiles zlib, SQLite, Tree-sitter, and the optional Tracy and makeinfo
tools from pinned sources. The remaining managed libraries and GCC SDK
are native x64 UCRT archives; MSYS2 is not installed or executed.

Use `-Ddeps-archive-dir=C:\archives` with a flat directory of the exact
archives to prepare dependencies on a disconnected machine. Files are
checked against the same pins. The existing `-Dmanaged-archive-dir` and
`-Dtracy-archive` flags override that directory for UCRT and Tracy,
respectively. A user-supplied SDK is not an archive managed by Zig.

`zig build win32-deps` with the same feature switches stages just the
managed DLLs. Full builds include managed DLLs by default. Passing
`-Dbundle-deps=false` keeps them out of the installation, but does not
skip dependencies needed to run the editor during the build. Bundled
licenses are not a substitute for satisfying each library's terms,
including any corresponding-source requirements when redistributing.

To override managed libraries, supply an **absolute** x64 UCRT SDK
`-Ddeps-prefix=C:\sdk\emacs-x64` with matching headers and DLLs in
`include/` and `bin/`. In this mode `-Dwith-all` selects the headers
found in that SDK only; an explicit true with a missing header fails
during configuration. Bundling is opt-in for this override and copies
its `bin/*.dll` as-is, so use a dedicated redistribution SDK. License
files under `share/licenses/` are installed when present.

| Original Windows configure switch | Zig option |
| --- | --- |
| `--with-zlib`, `--with-sqlite3`, `--with-tree-sitter` | `-Dwith-zlib`, `-Dwith-sqlite3`, `-Dwith-tree-sitter` |
| `--with-xml2`, `--with-lcms2`, `--with-gnutls` | `-Dwith-xml2`, `-Dwith-lcms2`, `-Dwith-gnutls` |
| `--with-png`, `--with-jpeg`, `--with-gif`, `--with-tiff`, `--with-webp` | Same names with the `-D` prefix |
| `--with-harfbuzz`, `--with-rsvg`, `--with-xpm` | Same names with the `-D` prefix |
| `--with-sound=yes` | `-Dwith-sound=true` (Windows native audio) |
| `--disable-acl` | `-Denable-acl=false` disables the Windows ACL API |
| `--with-modules`, `--with-threads` | `-Dwith-modules`, `-Dwith-threads` |
| `--with-file-notification=w32` | `-Dwith-file-notification=w32` |
| `--with-native-image-api`, `--with-small-ja-dic` | Same names with the `-D` prefix |
| `--with-libgmp` | `-Dwith-libgmp=true` replaces bundled mini-GMP with GMP (`lib/libgmp.dll.a` preferred, `lib/libgmp.a` fallback) |
| `--with-native-compilation=yes/no/aot` | `-Dwith-native-compilation=yes/no/aot`; `true` additionally selects JIT-only |

`-Dwith-modules` installs the generated `include/emacs-module.h`. The
SQLite extension API is a separate explicit switch,
`-Dwith-sqlite3-load-extension=true`; enable it only if the selected DLL
exports that API. Tree-sitter grammars are separate runtime DLLs.

Native Lisp compilation and replacing mini-GMP are explicit opt-ins
independent of `-Dwith-all`. Zig can also fetch the pinned GCC/libgccjit
runtime and install it as a separate tree, not part of the editor ZIP.
Keep that tree intact so GCC can find its tools and libraries:

```powershell
zig build package-win32 win32-jit-sdk -Dwith-zlib=true -Dwith-native-compilation=true
$env:Path = "$(Join-Path $PWD 'zig-out/jit-sdk/bin');$env:Path"
.\zig-out\bin\emacs.exe
```

To precompile Emacs's own Lisp, choose
`-Dwith-native-compilation=preload` or `-Dwith-native-compilation=aot`
instead of `true`. The former compiles the preliminary dump's preloads
and the compiler support files before creating the final dump. The latter
also compiles every remaining bundled file that has bytecode and permits
native compilation. Both modes include the resulting `native-lisp/`
tree in the ZIP. `-Dnative-jobs=4` sets the parallel worker limit;
full AOT takes longer and produces a larger package. The separate
`win32-jit-sdk` target is not necessary to build or run these ZIPs unless
you also want to retain the toolchain for runtime compilation.

Alternatively, supply a matching Windows toolchain through an absolute
`-Djit-prefix` (`include/libgccjit.h`); an override SDK can also provide
it through `-Ddeps-prefix`. For on-demand compilation with an installed
editor, put that toolchain's `bin/` on the runtime PATH. Zig builds Emacs
itself; GCC/libgccjit still compiles Lisp. Non-Windows backends are not
implemented by this Zig graph.

### Optional Tracy profiling

Build the full Windows x64 portable ZIP, including bundled optional DLLs,
native Lisp and the Info manuals:

```powershell
zig build package-win32 -Dwith-tracy=true -Dprofile=upstream -Dwith-native-compilation=aot -Dinfo=true -Doptimize=ReleaseSafe
$env:EMACS_TRACY = '1'
.\zig-out\bin\runemacs.exe
```

The portable ZIP is in `zig-out`. Live editor and manual build output is
enabled by default; use `-Dlive-build-output=false` for quiet, cacheable
staging steps.

Tracy 0.15.0 is built statically by Zig
from a SHA-256-pinned source archive; `-Dtracy-archive=<absolute file>`
uses an exact offline mirror. Normal builds do not include Tracy. When
compiled in, `EMACS_TRACY=1` starts a localhost-only on-demand Tracy
client. Open the Tracy 0.15.0 viewer beforehand and connect to localhost
as soon as Emacs starts. With profiling explicitly enabled, Emacs waits
up to five seconds for the handshake before running startup Lisp so the
live trace can include `early-init.el`. If no viewer connects, startup
continues; connecting later cannot recover events that already happened.
There is no separate Lisp switch or file exporter.

The main thread shows key sequence handling, pre/post-command hooks,
command dispatch, redisplay, GC, input/process waits and Lisp calls that
have an Emacs backtrace frame. The separate 60 Hz heartbeat is a reference
grid, not a render loop. Tracy has one **Frames** track. The independent
heartbeat marks a nominal 60 Hz cadence while the editor is ready. If
work spans a deadline, the interval stays open until the main thread can
process input again, including pending post-command work and redisplay
that Emacs performs before taking input. It does not wait for the input
queue to empty. Nested keyboard macro commands are not separate frames.
The main thread publishes readiness without a lock; the heartbeat alone
writes frame marks. A long frame includes watchdog wake latency. Use
the underlying zones for exact command and redisplay durations.
`Load Lisp file` zones carry the actual selected path as zone text,
including file loads triggered by `require`. A previously provided
feature performs no file load and adds no file zone. `Load request` and
`Require feature` show the original filename or feature argument, even
for file misses and already-provided features; `Require feature` also
shows an explicit filename. Internal C phase zones separate lookup,
evaluation, and other load work.

While connected, an `openp probes` child zone summarizes each completed
lookup, including `locate-file`. `attr`, `open`, and `eln-open` report
success / definite miss (`ENOENT` or `ENOTDIR`) / other error. The
remaining fields count attempts: descriptor stats, directory checks,
handler or predicate dispatches and the source-name checks before native
Lisp lookup. Counts refer to the Emacs wrappers, not the Windows API calls
nested within them. No per-candidate trace events are emitted by default.
For a short targeted capture set e.g.
`$env:EMACS_TRACY_OPENP_DETAIL = 'your-library-name'` before launching
Emacs. Matching requests attach candidate paths and operation labels to
Tracy Messages. Remove the filter for performance measurements; the
summary and detail do not require ETW or a PDB.

With Tracy enabled, Windows CPU stack sampling can supplement
instrumented zones. It samples native CPU stacks, not interpreted Lisp
function names. It uses Windows ETW; launch Emacs from an elevated
PowerShell with `EMACS_TRACY=1` and attach the viewer. Without elevation,
ordinary zone profiling still works. The connection message reports
whether ETW started. Sampling defaults to 1 kHz and can be excluded at
build time with `-Dtracy-sampling=false`. Fetch the matching symbols artifact
or add `win32-tracy-symbols` alongside `package-win32` in the same build
command, then copy `zig-out/symbols/temacs-unstamped.pdb` beside
`bin/emacs.exe`. The PDB is separate from the portable ZIP.

Lisp symbols cache an index in a fixed process-lifetime source-location pool; no per-call heap
allocation or hash lookup is needed by the Emacs instrumentation. The
Tracy recorder still has its own queue and overhead. Unnamed callables
are omitted rather than sharing a generic label; any named calls inside
them remain visible. Symbols beyond the fixed pool use a generic label;
native-inlined calls without backtrace frames are not covered.

You can add custom ranges in your init file. These are Tracy Sections, not extra frame tracks.
Use the token returned by
`tracy-zone-begin` with `tracy-zone-end`; nil or stale tokens are harmless:

```elisp
(let ((token (and (fboundp 'tracy-zone-begin)
                  (tracy-zone-begin "my-init"))))
  (unwind-protect
      (load "my-extra-config")
    (when token (tracy-zone-end token))))
```

Custom ranges appear in Tracy on their own named interval tracks, so they
can span any number of normal CPU zones. The two Lisp marker functions
are not themselves recorded as call zones. On non-local exits the C
runtime closes abandoned ranges across the unwound boundary; normal exit
closes remaining ranges. A reconnect invalidates tokens from the previous
capture. Use `unwind-protect` when possible.
