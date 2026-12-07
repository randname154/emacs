// SPDX-License-Identifier: GPL-3.0-or-later
//! Native configure equivalents for the Windows x64 GNU/UCRT profile.
const std = @import("std");
const Build = std.Build;
const Feature = struct {
    name: []const u8,
    header: []const u8,
    alternate_header: ?[]const u8 = null,
    detail: []const u8,
};
const libraries = [_]Feature{
    .{ .name = "zlib", .header = "zlib.h", .detail = "zlib decompression" },
    .{ .name = "sqlite3", .header = "sqlite3.h", .detail = "SQLite built-ins" },
    .{ .name = "tree-sitter", .header = "tree_sitter/api.h", .detail = "Tree-sitter parser API" },
    .{ .name = "xml2", .header = "libxml/HTMLparser.h", .alternate_header = "libxml2/libxml/HTMLparser.h", .detail = "libxml2 HTML/XML parser" },
    .{ .name = "lcms2", .header = "lcms2.h", .detail = "Little CMS color management" },
    .{ .name = "gnutls", .header = "gnutls/gnutls.h", .detail = "GnuTLS secure connections" },
    .{ .name = "png", .header = "png.h", .alternate_header = "libpng16/png.h", .detail = "PNG decoding via libpng" },
    .{ .name = "jpeg", .header = "jpeglib.h", .detail = "JPEG decoding via libjpeg" },
    .{ .name = "gif", .header = "gif_lib.h", .detail = "GIF decoding via giflib" },
    .{ .name = "tiff", .header = "tiffio.h", .detail = "TIFF decoding via libtiff" },
    .{ .name = "webp", .header = "webp/demux.h", .detail = "WebP decoding and demuxing" },
    .{ .name = "xpm", .header = "X11/xpm.h", .detail = "Windows no-Xlib XPM decoding" },
    .{ .name = "rsvg", .header = "librsvg/rsvg.h", .alternate_header = "librsvg-2.0/librsvg/rsvg.h", .detail = "SVG decoding via librsvg and GDK-Pixbuf" },
    .{ .name = "harfbuzz", .header = "harfbuzz/hb.h", .alternate_header = "hb.h", .detail = "HarfBuzz text shaping" },
};

pub const NativeMode = enum { false, true, preload, aot };

pub const Options = struct {
    enabled: [libraries.len]bool,
    prefix: ?[]const u8,
    bundle: bool,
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
        const auto = b.option(bool, "with-all", "Enable the supported managed libraries (or those present in an explicit SDK); individual flags override") orelse false;
        if (prefix) |p| if (!std.fs.path.isAbsolute(p)) @panic("-Ddeps-prefix must be an absolute path");
        if (jit_prefix) |p| if (!std.fs.path.isAbsolute(p)) @panic("-Djit-prefix must be an absolute path");
        var enabled: [libraries.len]bool = @splat(false);
        for (libraries, 0..) |library, i| {
            const name = b.fmt("with-{s}", .{library.name});
            const explicit = b.option(bool, name, library.detail);
            const present = if (prefix) |p| hasHeader(b, p, library) else true;
            enabled[i] = explicit orelse (auto and present);
            if (enabled[i] and !present)
                @panic(b.fmt("-D{s}=true requires {s} in -Ddeps-prefix=<absolute path>/include", .{ name, library.header }));
        }
        const notify = b.option(enum { no, w32 }, "with-file-notification", "File-change notifications: no or w32") orelse .w32;
        const sqlite_ext = b.option(bool, "with-sqlite3-load-extension", "Enable the SQLite extension API when the SDK exports sqlite3_load_extension") orelse false;
        const native_mode = b.option(NativeMode, "with-native-compilation", "Native Lisp: false, true (JIT only), preload, or aot") orelse .false;
        const native_jobs = b.option(u16, "native-jobs", "Parallel GCC processes during built-in Lisp native compilation") orelse 4;
        if (native_jobs < 1 or native_jobs > 64) @panic("-Dnative-jobs must be between 1 and 64");
        var result: Options = .{
            .enabled = enabled,
            .system_gmp = b.option(bool, "with-libgmp", "Use GMP (managed or SDK override) instead of bundled mini-GMP") orelse false,
            .native_comp = native_mode != .false,
            .native_mode = native_mode,
            .native_jobs = native_jobs,
            .prefix = prefix,
            .jit_prefix = jit_prefix,
            .gmp_static = false,
            .bundle = bundle,
            .threads = b.option(bool, "with-threads", "Enable Emacs Lisp threads") orelse true,
            .modules = b.option(bool, "with-modules", "Enable Emacs native dynamic module loading") orelse true,
            .notify = notify == .w32,
            .native_image = b.option(bool, "with-native-image-api", "Enable Windows GDI+ image decoding") orelse true,
            .small_ja_dic = b.option(bool, "with-small-ja-dic", "Reduce the size of the Japanese input-method dictionary") orelse false,
            .sqlite_load_extension = sqlite_ext,
            .sound = b.option(bool, "with-sound", "Enable playback through the native Windows audio API") orelse true,
        };
        if (sqlite_ext and !result.has("sqlite3")) @panic("-Dwith-sqlite3-load-extension requires -Dwith-sqlite3");
        if (result.system_gmp and prefix != null) {
            const p = prefix.?;
            if (!exists(b, b.pathJoin(&.{ p, "include", "gmp.h" })))
                @panic("-Dwith-libgmp requires include/gmp.h in -Ddeps-prefix");
            result.gmp_static = !exists(b, b.pathJoin(&.{ p, "lib", "libgmp.dll.a" }));
            if (result.gmp_static and !exists(b, b.pathJoin(&.{ p, "lib", "libgmp.a" })))
                @panic("-Dwith-libgmp requires lib/libgmp.dll.a or lib/libgmp.a in -Ddeps-prefix");
        }
        if (result.native_comp) {
            if (!result.has("zlib")) @panic("-Dwith-native-compilation requires -Dwith-zlib");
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

    pub fn has(options: *const Options, name: []const u8) bool {
        for (libraries, options.enabled) |lib, set| {
            if (std.mem.eql(u8, lib.name, name)) return set;
        }
        unreachable;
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
        if (options.modules or options.native_comp or options.has("tree-sitter")) extra.append(b.allocator, "dynlib.c") catch @panic("OOM");
        if (options.notify) extra.append(b.allocator, "w32notify.c") catch @panic("OOM");
        if (options.native_image) extra.append(b.allocator, "w32image.c") catch @panic("OOM");
        if (options.has("harfbuzz")) extra.append(b.allocator, "hbfont.c") catch @panic("OOM");
        return extra.items;
    }
};

fn exists(b: *Build, name: []const u8) bool {
    std.Io.Dir.cwd().access(b.graph.io, name, .{}) catch return false;
    return true;
}

fn hasHeader(b: *Build, prefix: []const u8, library: Feature) bool {
    if (exists(b, b.pathJoin(&.{ prefix, "include", library.header }))) return true;
    if (library.alternate_header) |header|
        return exists(b, b.pathJoin(&.{ prefix, "include", header }));
    return false;
}
