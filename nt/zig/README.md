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
`emacs-<version>-x86_64-windows.zip`; extract it wherever it will be used, then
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

The managed source recipes for zlib, SQLite and Tree-sitter in
`win32-deps.zig` download SHA-256-pinned upstream archives and compile
their DLLs with Zig. The other libraries and their DLL dependencies
come from version-pinned native x64 UCRT binary archives.
`managed-ucrt-pins.zig` lists their SHA-256 digests and DLL dependency
edges. A host tool compiled by Zig verifies each archive before
extracting it. Nothing from MSYS2 is installed or executed. A local
mirror of the exact UCRT binary archives can be supplied with
`-Dmanaged-archive-dir=...`; the same digests are checked.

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

```powershell
zig build package-win32 -Dwith-tracy=true -Doptimize=ReleaseSafe
$env:EMACS_TRACY = '1'
$env:EMACS_TRACY_LISP_TRACE = "$PWD\lisp-trace.tsv" # optional, independently enabled
.\zig-out\bin\runemacs.exe -Q
```

Tracy 0.14.1 is built statically by Zig from a SHA-256-pinned source archive.
Use `-Dtracy-archive=<absolute file>` to build offline with the same archive.
Ordinary builds do not compile or link a profiler. Even in an instrumented
build, the client and its additional heartbeat thread start only with
`EMACS_TRACY=1`. The client listens on localhost only, does not broadcast
discovery, and does not collect OS call stacks.

Connect the Tracy 0.14.1 viewer to localhost. The main thread shows key
sequence handling, pre/post-command hooks, command dispatch, redisplay, GC
and the input/process I/O wait. The independent 60 Hz heartbeat is a
reference grid, **not** the editor's actual frame rate. It uses monotonic
deadlines and skips missed ticks, rather than emitting a burst of late
markers. It plots the age of instrumented main-thread work and flags spans
above 16.67 ms observed on a tick; an explicit select wait suspends the
busy clock. Compare the plot with the zones: this is a stall indicator for
covered editor work, not a measure of every interval the OS descheduled
the main thread.

The separately enabled Lisp recorder reuses the main thread's existing
`specpdl` backtrace frames, including returns, throws and errors. A call
takes two QPC reads and writes to fixed-size storage; no per-call heap
allocation, hash lookup, or file I/O. It retains 65,536 completed intervals:
older intervals are overwritten and the output reports this. Symbol names
are copied (up to 64 bytes); anonymous functions are marked and object
pointers are never retained. Direct/native calls and inlined operations
that do not create an Emacs backtrace frame are not covered.

On normal exit, the raw capture is written to the requested file. It is
separate from the live Tracy stream: dynamic Tracy zone text/names would
allocate in the Lisp hot path. It includes command/GC/redisplay intervals
and, when the client is enabled, heartbeat ticks on the same clock as the
Lisp calls. Convert it for Perfetto/Chrome Trace with:

```powershell
python nt/zig/tracy-lisp-trace.py lisp-trace.tsv lisp-trace.json
```

If you prefer the Tracy viewer, use the
[Tracy Chrome importer](https://github.com/wolfpld/tracy/blob/v0.14.1/manual/tracy.md#trace-import)
to run `tracy-import-chrome lisp-trace.json lisp-trace.tracy`.
