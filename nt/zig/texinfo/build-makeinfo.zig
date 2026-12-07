// SPDX-License-Identifier: GPL-3.0-or-later
const std = @import("std");

/// Compile the original standalone C implementation of makeinfo.
pub fn add(b: *std.Build, target: std.Build.ResolvedTarget) ?*std.Build.Step.Compile {
    const upstream = b.lazyDependency("texinfo", .{}) orelse return null;
    const m = b.createModule(.{ .target = target, .optimize = .ReleaseFast, .link_libc = true });
    configure(b, m, upstream);
    const gnulib = b.createModule(.{ .target = target, .optimize = .ReleaseFast, .link_libc = true });
    configure(b, gnulib, upstream);
    m.linkLibrary(b.addLibrary(.{ .name = "texinfo-gnulib", .root_module = gnulib }));
    const flags = [_][]const u8{ "-std=gnu17", "-Wno-error=implicit-function-declaration", "-Wno-error=incompatible-function-pointer-types" };
    m.addCSourceFiles(.{ .root = upstream.path("makeinfo"), .files = &.{
        "cmds.c",  "defun.c",    "files.c", "float.c", "footnote.c",   "html.c", "index.c", "insertion.c", "lang.c",
        "macro.c", "makeinfo.c", "multi.c", "node.c",  "sectioning.c", "toc.c",  "xml.c",   "xref.c",
    }, .flags = &flags });
    m.addCSourceFiles(.{ .root = upstream.path("lib"), .files = &.{ "substring.c", "xexit.c" }, .flags = &flags });
    m.addCSourceFile(.{ .file = b.path("nt/zig/texinfo/compat.c") });
    gnulib.addCSourceFiles(.{ .root = upstream.path("gnulib/lib"), .files = &.{
        "argz.c",        "error.c",          "exitfail.c", "gettimeofday.c", "localcharset.c", "malloc.c",
        "memmem.c",      "mkstemp.c",        "setenv.c",   "stpcpy.c",       "strnlen.c",      "strnlen1.c",
        "tempname.c",    "uniwidth/width.c", "unsetenv.c", "wcwidth.c",      "xalloc-die.c",   "xmalloc.c",
        "xsetenv.c",     "malloca.c",        "mbchar.c",   "mbscasecmp.c",   "mbschr.c",       "mbslen.c",
        "mbsncasecmp.c", "mbsstr.c",         "mbswidth.c",
    }, .flags = &(flags ++ [_][]const u8{"-Derror=texinfo_gnulib_error"}) });
    return b.addExecutable(.{ .name = "makeinfo", .root_module = m });
}

fn configure(b: *std.Build, m: *std.Build.Module, upstream: *std.Build.Dependency) void {
    m.addIncludePath(b.path("nt/zig/texinfo/profile"));
    m.addIncludePath(upstream.path(""));
    m.addIncludePath(upstream.path("gnulib/lib"));
    m.addCMacro("HAVE_CONFIG_H", "1");
    m.addCMacro("LOCALEDIR", "\".\"");
}
