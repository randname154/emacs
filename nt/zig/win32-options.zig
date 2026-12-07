// SPDX-License-Identifier: GPL-3.0-or-later
//! Native configure equivalents for the Windows x64 GNU/UCRT profile.
const std = @import("std");
const Build = std.Build;
const Package = @import("managed-ucrt-pins.zig").Id;

pub const Library = enum {
    gif,
    gnutls,
    harfbuzz,
    jpeg,
    lcms2,
    xml2,
    png,
    rsvg,
    sqlite3,
    tiff,
    tree_sitter,
    webp,
    xpm,
    zlib,

    pub const all = std.enums.values(Library);

    pub const Spec = struct {
        header: []const u8,
        detail: []const u8,
        summary: []const u8,
        macros: []const []const u8,
        alternate_header: ?[]const u8 = null,
        // Null denotes a library built from source by Zig.
        archive: ?Package = null,
    };

    pub fn flagName(library: Library) []const u8 {
        return if (library == .tree_sitter) "tree-sitter" else @tagName(library);
    }

    pub fn spec(library: Library) Spec {
        return switch (library) {
            .gif => .{ .header = "gif_lib.h", .detail = "GIF decoding via giflib", .summary = "GIF", .macros = &.{"HAVE_GIF"}, .archive = .giflib },
            .gnutls => .{ .header = "gnutls/gnutls.h", .detail = "GnuTLS secure connections", .summary = "GNUTLS", .macros = &.{"HAVE_GNUTLS"}, .archive = .gnutls },
            .harfbuzz => .{ .header = "harfbuzz/hb.h", .alternate_header = "hb.h", .detail = "HarfBuzz text shaping", .summary = "HARFBUZZ", .macros = &.{"HAVE_HARFBUZZ"}, .archive = .harfbuzz },
            .jpeg => .{ .header = "jpeglib.h", .detail = "JPEG decoding via libjpeg", .summary = "JPEG", .macros = &.{"HAVE_JPEG"}, .archive = .libjpeg_turbo },
            .lcms2 => .{ .header = "lcms2.h", .detail = "Little CMS color management", .summary = "LCMS2", .macros = &.{"HAVE_LCMS2"}, .archive = .lcms2 },
            .xml2 => .{ .header = "libxml/HTMLparser.h", .alternate_header = "libxml2/libxml/HTMLparser.h", .detail = "libxml2 HTML/XML parser", .summary = "LIBXML2", .macros = &.{"HAVE_LIBXML2"}, .archive = .libxml2 },
            .png => .{ .header = "png.h", .alternate_header = "libpng16/png.h", .detail = "PNG decoding via libpng", .summary = "PNG", .macros = &.{ "HAVE_PNG", "HAVE_DECL_PNG_LONGJMP" }, .archive = .libpng },
            .rsvg => .{ .header = "librsvg/rsvg.h", .alternate_header = "librsvg-2.0/librsvg/rsvg.h", .detail = "SVG decoding via librsvg and GDK-Pixbuf", .summary = "RSVG", .macros = &.{"HAVE_RSVG"}, .archive = .librsvg },
            .sqlite3 => .{ .header = "sqlite3.h", .detail = "SQLite built-ins", .summary = "SQLITE3", .macros = &.{"HAVE_SQLITE3"} },
            .tiff => .{ .header = "tiffio.h", .detail = "TIFF decoding via libtiff", .summary = "TIFF", .macros = &.{"HAVE_TIFF"}, .archive = .libtiff },
            .tree_sitter => .{ .header = "tree_sitter/api.h", .detail = "Tree-sitter parser API", .summary = "TREE_SITTER", .macros = &.{"HAVE_TREE_SITTER"} },
            .webp => .{ .header = "webp/demux.h", .detail = "WebP decoding and demuxing", .summary = "WEBP", .macros = &.{"HAVE_WEBP"}, .archive = .libwebp },
            .xpm => .{ .header = "X11/xpm.h", .detail = "Windows no-Xlib XPM decoding", .summary = "XPM", .macros = &.{"HAVE_XPM"}, .archive = .xpm_nox },
            .zlib => .{ .header = "zlib.h", .detail = "zlib decompression", .summary = "ZLIB", .macros = &.{"HAVE_ZLIB"} },
        };
    }
};

pub const NativeMode = enum { false, true, preload, aot };
const NativeOption = enum {
    false,
    true,
    no,
    yes,
    preload,
    aot,

    fn resolve(option: NativeOption) NativeMode {
        return switch (option) {
            .false, .no => .false,
            .true => .true,
            .yes, .preload => .preload,
            .aot => .aot,
        };
    }
};
const Profile = enum { minimal, upstream };

pub const Options = struct {
    libraries: std.EnumSet(Library),
    prefix: ?[]const u8,
    bundle: bool,
    acl: bool,
    threads: bool,
    modules: bool,
    notify: bool,
    native_image: bool,
    small_ja_dic: bool,
    sound: bool,
    sqlite_load_extension: bool,
    native_comp: bool,
    native_mode: NativeMode,
    native_jobs: u16,
    system_gmp: bool,
    gmp_static: bool,
    jit_prefix: ?[]const u8,

    pub fn parse(b: *Build) Options {
        const prefix = b.option([]const u8, "deps-prefix", "Override Zig-managed libraries with a dedicated Windows x64 SDK");
        const jit_prefix = b.option([]const u8, "jit-prefix", "Windows x64 libgccjit/GCC toolchain (independent of managed libraries)") orelse prefix;
        const bundle = b.option(bool, "bundle-deps", "Install the selected runtime DLLs (default for Zig-managed libraries)") orelse (prefix == null);
        const profile = b.option(Profile, "profile", "minimal or upstream (Windows with all documented dependencies)") orelse .minimal;
        const upstream = profile == .upstream;
        const auto = b.option(bool, "with-all", "Enable the supported managed libraries (or those present in an explicit SDK); individual flags override") orelse upstream;
        if (prefix) |p| if (!std.fs.path.isAbsolute(p)) @panic("-Ddeps-prefix must be an absolute path");
        if (jit_prefix) |p| if (!std.fs.path.isAbsolute(p)) @panic("-Djit-prefix must be an absolute path");
        var libraries: std.EnumSet(Library) = .empty;
        for (Library.all) |library| {
            const spec = library.spec();
            const name = b.fmt("with-{s}", .{library.flagName()});
            const explicit = b.option(bool, name, spec.detail);
            const present = if (prefix) |p| hasHeader(b, p, spec) else true;
            if (explicit orelse (auto and present)) {
                if (!present)
                    @panic(b.fmt("-D{s}=true requires {s} in -Ddeps-prefix=<absolute path>/include", .{ name, spec.header }));
                libraries.insert(library);
            }
        }
        const notify = b.option(enum { no, w32 }, "with-file-notification", "File-change notifications: no or w32") orelse .w32;
        // The managed SQLite recipe can enable its extension API; for an
        // external SDK we cannot infer exports from sqlite3.h alone.
        const sqlite_ext = b.option(bool, "with-sqlite3-load-extension", "Enable the SQLite extension API when the SDK exports sqlite3_load_extension") orelse
            (upstream and prefix == null and libraries.contains(.sqlite3));
        const native_option: NativeOption = b.option(NativeOption, "with-native-compilation", "Native Lisp: no, true (JIT only), yes (preload), or aot") orelse
            (if (upstream and libraries.contains(.zlib)) .yes else .no);
        const native_mode = native_option.resolve();
        const native_jobs = b.option(u16, "native-jobs", "Parallel GCC processes during built-in Lisp native compilation") orelse 4;
        if (native_jobs < 1 or native_jobs > 64) @panic("-Dnative-jobs must be between 1 and 64");
        var result: Options = .{
            .libraries = libraries,
            .system_gmp = b.option(bool, "with-libgmp", "Use GMP (managed or SDK override) instead of bundled mini-GMP") orelse upstream,
            .native_comp = native_mode != .false,
            .native_mode = native_mode,
            .native_jobs = native_jobs,
            .prefix = prefix,
            .jit_prefix = jit_prefix,
            .gmp_static = false,
            .bundle = bundle,
            .acl = b.option(bool, "enable-acl", "Enable native Windows file access control lists") orelse true,
            .threads = b.option(bool, "with-threads", "Enable Emacs Lisp threads") orelse true,
            .modules = b.option(bool, "with-modules", "Enable Emacs native dynamic module loading") orelse true,
            .notify = notify == .w32,
            .native_image = b.option(bool, "with-native-image-api", "Enable Windows GDI+ image decoding") orelse true,
            .small_ja_dic = b.option(bool, "with-small-ja-dic", "Reduce the size of the Japanese input-method dictionary") orelse false,
            .sqlite_load_extension = sqlite_ext,
            .sound = b.option(bool, "with-sound", "Enable playback through the native Windows audio API") orelse true,
        };
        if (sqlite_ext and !result.libraries.contains(.sqlite3)) @panic("-Dwith-sqlite3-load-extension requires -Dwith-sqlite3");
        if (result.system_gmp and prefix != null) {
            const p = prefix.?;
            if (!exists(b, b.pathJoin(&.{ p, "include", "gmp.h" })))
                @panic("-Dwith-libgmp requires include/gmp.h in -Ddeps-prefix");
            result.gmp_static = !exists(b, b.pathJoin(&.{ p, "lib", "libgmp.dll.a" }));
            if (result.gmp_static and !exists(b, b.pathJoin(&.{ p, "lib", "libgmp.a" })))
                @panic("-Dwith-libgmp requires lib/libgmp.dll.a or lib/libgmp.a in -Ddeps-prefix");
        }
        if (result.native_comp) {
            if (!result.libraries.contains(.zlib)) @panic("-Dwith-native-compilation requires -Dwith-zlib");
            if (jit_prefix) |p| {
                if (!exists(b, b.pathJoin(&.{ p, "include", "libgccjit.h" })))
                    @panic("-Dwith-native-compilation requires libgccjit.h in the supplied toolchain's include directory");
            }
        }
        return result;
    }

    pub fn precompile(options: Options) bool {
        return options.native_mode == .preload or options.native_mode == .aot;
    }

    pub fn configure(options: Options, b: *Build, m: *Build.Module) void {
        if (options.prefix) |p| {
            m.addSystemIncludePath(.{ .cwd_relative = b.pathJoin(&.{ p, "include" }) });
            for ([_][]const u8{ "libxml2", "harfbuzz", "librsvg-2.0", "gdk-pixbuf-2.0", "glib-2.0", "cairo" }) |sub| {
                const full = b.pathJoin(&.{ p, "include", sub });
                if (exists(b, full)) m.addSystemIncludePath(.{ .cwd_relative = full });
            }
            const glib_config = b.pathJoin(&.{ p, "lib", "glib-2.0", "include" });
            if (exists(b, glib_config)) m.addSystemIncludePath(.{ .cwd_relative = glib_config });
        }
        if (options.native_comp) {
            if (options.jit_prefix) |p| {
                if (options.prefix == null or !std.mem.eql(u8, options.prefix.?, p))
                    m.addSystemIncludePath(.{ .cwd_relative = b.pathJoin(&.{ p, "include" }) });
            }
        }
        if (options.system_gmp and options.prefix != null) {
            const archive = if (options.gmp_static) "libgmp.a" else "libgmp.dll.a";
            m.addObjectFile(.{ .cwd_relative = b.pathJoin(&.{ options.prefix.?, "lib", archive }) });
        }
    }

    pub fn extraSources(options: Options, b: *Build) []const []const u8 {
        var extra: std.ArrayList([]const u8) = .empty;
        if (options.modules) extra.append(b.allocator, "emacs-module.c") catch @panic("OOM");
        if (options.modules or options.native_comp or options.libraries.contains(.tree_sitter)) extra.append(b.allocator, "dynlib.c") catch @panic("OOM");
        if (options.notify) extra.append(b.allocator, "w32notify.c") catch @panic("OOM");
        if (options.native_image) extra.append(b.allocator, "w32image.c") catch @panic("OOM");
        if (options.libraries.contains(.harfbuzz)) extra.append(b.allocator, "hbfont.c") catch @panic("OOM");
        return extra.items;
    }
};

fn exists(b: *Build, name: []const u8) bool {
    std.Io.Dir.cwd().access(b.graph.io, name, .{}) catch return false;
    return true;
}

fn hasHeader(b: *Build, prefix: []const u8, library: Library.Spec) bool {
    if (exists(b, b.pathJoin(&.{ prefix, "include", library.header }))) return true;
    if (library.alternate_header) |header|
        return exists(b, b.pathJoin(&.{ prefix, "include", header }));
    return false;
}
