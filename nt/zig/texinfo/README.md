# Native GNU Texinfo build tool

This target builds the standalone C `makeinfo` from GNU Texinfo 4.13a
for the Zig Windows x64 GNU/UCRT toolchain. It is only a build dependency
and is not bundled with Emacs.

The pinned GNU source is identified by the package URL and hash in
`build.zig.zon`. The generated configuration snapshot is under
`profile/`. It was captured from the original Texinfo release with
`configure --host=x86_64-w64-mingw32 --disable-nls --disable-rpath`
and Zig 0.17.0 as the cross compiler. The ordinary Zig build does not run
that script. The Windows `sys/stat.h` wrapper explicitly includes
`direct.h`, so the CRT's `_mkdir` declaration is in scope. The build
keeps Texinfo's application `error` separate from Gnulib's function with
the same name but a different signature.
