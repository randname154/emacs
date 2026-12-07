// SPDX-License-Identifier: GPL-3.0-or-later
//! Optional C libraries built or resolved by the Zig package graph.
const std = @import("std");
const Options = @import("win32-options.zig").Options;
const Build = std.Build;
const Path = Build.LazyPath;
const pins = @import("managed-ucrt-pins.zig");
const Selection = std.EnumSet(pins.Id);

pub const ManagedDeps = struct {
    include_dir: ?Path = null,
    bin_dir: ?Path = null,
    licenses: ?Path = null,
    gmp_import: ?Path = null,
    jit_sdk: ?Path = null,
    jit_headers: ?Path = null,
    includes_ucrt: bool = false,

    pub fn add(b: *Build, target: Build.ResolvedTarget, options: Options, live_output: bool) ManagedDeps {
        const archive_dir = b.option([]const u8, "managed-archive-dir", "Use pre-downloaded files from this directory for the pinned managed UCRT packages");
        if (archive_dir) |dir| if (!std.fs.path.isAbsolute(dir)) @panic("-Dmanaged-archive-dir must be absolute");
        if (options.prefix != null) return .{};
        const unpack = unpackTool(b);
        const inc = b.addWriteFiles();
        const bin = b.addWriteFiles();
        const licenses = b.addWriteFiles();
        var result: ManagedDeps = .{};
        if (options.libraries.contains(.zlib)) {
            const source = sourceArchive(b, unpack, live_output, "zlib-1.3.1", "https://zlib.net/fossils/zlib-1.3.1.tar.gz", "9a93b2b7dfdac77ceba5a558a580e74667dd6fede4585b91eefb60f03b72df23");
            const lib = dll(b, target, "zlib1");
            lib.root_module.addCSourceFiles(.{
                .root = source,
                .files = &.{
                    "adler32.c", "compress.c", "crc32.c",   "deflate.c",
                    "gzclose.c", "gzlib.c",    "gzread.c",  "gzwrite.c",
                    "infback.c", "inffast.c",  "inflate.c", "inftrees.c",
                    "trees.c",   "uncompr.c",  "zutil.c",
                },
                .flags = &.{"-std=c11"},
            });
            _ = inc.addCopyFile(source.path(b, "zlib.h"), "zlib.h");
            _ = inc.addCopyFile(source.path(b, "zconf.h"), "zconf.h");
            _ = bin.addCopyFile(lib.getEmittedBin(), "zlib1.dll");
            _ = licenses.addCopyFile(source.path(b, "LICENSE"), "zlib/LICENSE");
        }
        if (options.libraries.contains(.sqlite3)) {
            const source = sourceArchive(b, unpack, live_output, "sqlite-autoconf-3500400", "https://www.sqlite.org/2025/sqlite-autoconf-3500400.tar.gz", "a3db587a1b92ee5ddac2f66b3edb41b26f9c867275782d46c3a088977d6a5b18");
            const lib = dll(b, target, "sqlite3");
            const mod = lib.root_module;
            mod.addCMacro("SQLITE_API", "__declspec(dllexport)");
            if (!options.sqlite_load_extension) mod.addCMacro("SQLITE_OMIT_LOAD_EXTENSION", "1");
            mod.addCSourceFile(.{ .file = source.path(b, "sqlite3.c"), .flags = &.{"-std=c11"} });
            _ = inc.addCopyFile(source.path(b, "sqlite3.h"), "sqlite3.h");
            _ = bin.addCopyFile(lib.getEmittedBin(), "sqlite3.dll");
            _ = licenses.add("sqlite/LICENSE", "SQLite is dedicated to the public domain. See https://sqlite.org/copyright.html\n");
        }
        if (options.libraries.contains(.tree_sitter)) {
            const source = sourceArchive(b, unpack, live_output, "tree-sitter-0.25.10", "https://codeload.github.com/tree-sitter/tree-sitter/tar.gz/refs/tags/v0.25.10", "ad5040537537012b16ef6e1210a572b927c7cdc2b99d1ee88d44a7dcdc3ff44c");
            const lib = dll(b, target, "tree-sitter");
            const mod = lib.root_module;
            mod.addIncludePath(source.path(b, "lib/include"));
            mod.addIncludePath(source.path(b, "lib/src"));
            mod.addCSourceFile(.{ .file = source.path(b, "lib/src/lib.c"), .flags = &.{"-std=c11"} });
            _ = inc.addCopyFile(source.path(b, "lib/include/tree_sitter/api.h"), "tree_sitter/api.h");
            _ = bin.addCopyFile(lib.getEmittedBin(), "tree-sitter.dll");
            _ = licenses.addCopyFile(source.path(b, "LICENSE"), "tree-sitter/LICENSE");
        }
        var packages: Selection = .empty;
        var libraries = options.libraries.iterator();
        while (libraries.next()) |library| {
            if (library.spec().archive) |archive| requirePackage(&packages, archive);
        }
        if (options.system_gmp) requirePackage(&packages, .gmp);
        if (packages.count() != 0) {
            const sdk = stageUcrt(b, unpack, packages, archive_dir, false, live_output);
            _ = inc.addCopyDirectory(sdk.path(b, "include"), ".", .{
                .exclude_extensions = if (options.libraries.contains(.zlib)) &.{ "zlib.h", "zconf.h" } else &.{},
            });
            _ = bin.addCopyDirectory(sdk.path(b, "bin"), ".", .{});
            _ = licenses.addCopyDirectory(sdk.path(b, "licenses"), "ucrt", .{});
            result.includes_ucrt = true;
            if (options.system_gmp) result.gmp_import = sdk.path(b, "lib/libgmp.dll.a");
        }
        if (options.native_comp and options.jit_prefix == null) {
            var jit_packages: Selection = .empty;
            requirePackage(&jit_packages, .gcc);
            const sdk = stageUcrt(b, unpack, jit_packages, archive_dir, true, live_output);
            result.jit_sdk = sdk;
            // Keep the GCC SDK's MinGW headers out of Zig's own CRT build.
            const hdr = b.addWriteFiles();
            _ = hdr.addCopyFile(sdk.path(b, "include/libgccjit.h"), "libgccjit.h");
            result.jit_headers = hdr.getDirectory();
        }
        if (inc.copies.items.len != 0 or inc.directories.items.len != 0) result.include_dir = inc.getDirectory();
        if (bin.copies.items.len != 0 or bin.directories.items.len != 0) result.bin_dir = bin.getDirectory();
        if (licenses.copies.items.len != 0 or licenses.directories.items.len != 0 or licenses.embeds.items.len != 0)
            result.licenses = licenses.getDirectory();
        return result;
    }

    pub fn configure(deps: ManagedDeps, module: *Build.Module) void {
        if (deps.include_dir) |dir| {
            module.addSystemIncludePath(dir);
            if (deps.includes_ucrt) {
                for ([_][]const u8{ "libxml2", "harfbuzz", "librsvg-2.0", "gdk-pixbuf-2.0", "glib-2.0", "cairo", "libpng16" }) |sub|
                    module.addSystemIncludePath(dir.path(module.owner, sub));
            }
        }
        if (deps.gmp_import) |file| module.addObjectFile(file);
        if (deps.jit_headers) |dir| module.addSystemIncludePath(dir);
    }

    pub fn install(deps: ManagedDeps, b: *Build) void {
        if (deps.bin_dir) |dir| b.installDirectory(.{
            .source_dir = dir,
            .install_dir = .bin,
            .install_subdir = "",
        });
        if (deps.licenses) |dir| b.installDirectory(.{
            .source_dir = dir,
            .install_dir = .prefix,
            .install_subdir = "share/licenses",
        });
    }
};

fn dll(b: *Build, target: Build.ResolvedTarget, name: []const u8) *Build.Step.Compile {
    return b.addLibrary(.{
        .name = name,
        .linkage = .dynamic,
        .root_module = b.createModule(.{
            .target = target,
            .optimize = .ReleaseFast,
            .link_libc = true,
        }),
    });
}

fn requirePackage(set: *Selection, id: pins.Id) void {
    if (set.contains(id)) return;
    set.insert(id);
    for (pins.get(id).requires) |dep| requirePackage(set, dep);
}

fn unpackTool(b: *Build) *Build.Step.Compile {
    return b.addExecutable(.{
        .name = "managed-ucrt-unpack",
        .root_module = b.createModule(.{
            .root_source_file = b.path("nt/zig/managed-ucrt-unpack.zig"),
            .target = b.graph.host,
            .optimize = .ReleaseSafe,
        }),
    });
}

/// Source-only archive with the same digest check for an offline mirror.
pub fn pinnedSource(b: *Build, root: []const u8, url: []const u8, sha256: []const u8, local: ?[]const u8) Path {
    const tool = unpackTool(b);
    if (local) |file| {
        if (!std.fs.path.isAbsolute(file)) @panic("source archive location must be absolute");
        const run = b.addRunArtifact(tool);
        const archive = run.addOutputDirectoryArg(root);
        run.addArgs(&.{ "source", "offline", root, sha256 });
        run.addFileArg(.{ .cwd_relative = file });
        return archive.path(b, root);
    }
    return sourceArchive(b, tool, false, root, url, sha256);
}

fn sourceArchive(b: *Build, unpack: *Build.Step.Compile, live_output: bool, root: []const u8, url: []const u8, sha256: []const u8) Path {
    const run = b.addRunArtifact(unpack);
    if (live_output) run.stdio = .inherit;
    const archive = run.addOutputDirectoryArg(root);
    run.addArgs(&.{ "source", "https", root, sha256, url });
    return archive.path(b, root);
}

fn stageUcrt(b: *Build, unpack: *Build.Step.Compile, packages: Selection, archive_dir: ?[]const u8, jit: bool, live_output: bool) Path {
    const run = b.addRunArtifact(unpack);
    if (live_output) run.stdio = .inherit;
    const sdk = run.addOutputDirectoryArg(if (jit) "managed-ucrt-jit" else "managed-ucrt");
    run.addArg(if (jit) "jit" else "libraries");
    run.addArg(if (archive_dir == null) "https" else "offline");
    var it = packages.iterator();
    while (it.next()) |id| {
        const package = pins.get(id);
        const archive = b.fmt("{s}{s}{s}", .{ pins.package_prefix, package.versioned_name, pins.package_suffix });
        run.addArgs(&.{ @tagName(id), package.sha256 });
        if (archive_dir) |dir|
            run.addFileArg(.{ .cwd_relative = b.pathJoin(&.{ dir, archive }) })
        else
            run.addArg(archive);
    }
    return sdk;
}
