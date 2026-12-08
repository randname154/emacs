// SPDX-License-Identifier: GPL-3.0-or-later
//! Optional C libraries built or resolved by the Zig package graph.
const std = @import("std");
const Options = @import("win32-options.zig").Options;
const Build = std.Build;
const Path = Build.LazyPath;
const pins = @import("dependency-lock.zig");
const Selection = std.EnumSet(pins.Id);

pub const ManagedDeps = struct {
    include_dir: ?Path = null,
    bin_dir: ?Path = null,
    licenses: ?Path = null,
    gmp_import: ?Path = null,
    jit_sdk: ?Path = null,
    jit_headers: ?Path = null,
    includes_ucrt: bool = false,

    pub fn add(b: *Build, target: Build.ResolvedTarget, options: Options, archives: Archives) ManagedDeps {
        if (options.prefix != null) return .{};
        const inc = b.addWriteFiles();
        const bin = b.addWriteFiles();
        const licenses = b.addWriteFiles();
        var result: ManagedDeps = .{};
        if (options.libraries.contains(.zlib)) {
            const source = archives.source(pins.zlib_source, null);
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
            const source = archives.source(pins.sqlite_source, null);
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
            const source = archives.source(pins.tree_sitter_source, null);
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
            const sdk = archives.ucrt(packages, false);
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
            const sdk = archives.ucrt(jit_packages, true);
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

/// The same preparation graph serves fetch-deps, stage-only targets and builds.
pub const Archives = struct {
    b: *Build,
    ready: *Build.Step,
    unpack: *Build.Step.Compile,
    mirror: ?[]const u8,
    ucrt_mirror: ?[]const u8,

    pub fn init(b: *Build) Archives {
        const mirror = absoluteOption(b, "deps-archive-dir", "Use pinned archives from this directory without network access");
        const ucrt_mirror = absoluteOption(b, "managed-archive-dir", "Override the archive directory for managed UCRT packages");
        return .{
            .b = b,
            .ready = b.step("fetch-deps", "Fetch, verify and unpack the dependencies for the selected options"),
            .unpack = b.addExecutable(.{
                .name = "managed-ucrt-unpack",
                .root_module = b.createModule(.{
                    .root_source_file = b.path("nt/zig/managed-ucrt-unpack.zig"),
                    .target = b.graph.host,
                    .optimize = .ReleaseSafe,
                }),
            }),
            .mirror = mirror,
            .ucrt_mirror = ucrt_mirror orelse mirror,
        };
    }

    fn absoluteOption(b: *Build, name: []const u8, description: []const u8) ?[]const u8 {
        const path = b.option([]const u8, name, description);
        if (path) |value| if (!std.fs.path.isAbsolute(value))
            std.debug.panic("-D{s} must be an absolute path", .{name});
        return path;
    }

    pub fn tracy(archives: Archives) Path {
        const local = absoluteOption(archives.b, "tracy-archive", "Override the pinned Tracy archive with an absolute file path");
        return archives.source(pins.tracy_source, local);
    }

    pub fn texinfo(archives: Archives) Path {
        return archives.source(pins.texinfo_source, null);
    }

    fn source(archives: Archives, pin: pins.Source, override: ?[]const u8) Path {
        const b = archives.b;
        const local = override orelse if (archives.mirror) |dir| b.pathJoin(&.{ dir, pin.filename }) else null;
        const run = b.addRunArtifact(archives.unpack);
        run.step.name = b.fmt("prepare {s}", .{pin.filename});
        archives.ready.dependOn(&run.step);
        const out = run.addOutputDirectoryArg(pin.root);
        run.addArgs(&.{ "source", if (local == null) "https" else "offline", pin.root, pin.sha256 });
        if (local) |file| run.addFileArg(.{ .cwd_relative = file }) else run.addArg(pin.url);
        return out.path(b, pin.root);
    }

    fn ucrt(archives: Archives, packages: Selection, jit: bool) Path {
        const b = archives.b;
        const run = b.addRunArtifact(archives.unpack);
        run.step.name = if (jit) "prepare pinned GCC/libgccjit SDK" else "prepare pinned UCRT libraries";
        archives.ready.dependOn(&run.step);
        const sdk = run.addOutputDirectoryArg(if (jit) "managed-ucrt-jit" else "managed-ucrt");
        run.addArg(if (jit) "jit" else "libraries");
        run.addArg(if (archives.ucrt_mirror == null) "https" else "offline");
        var it = packages.iterator();
        while (it.next()) |id| {
            const package = pins.get(id);
            const filename = b.fmt("{s}{s}{s}", .{ pins.package_prefix, package.versioned_name, pins.package_suffix });
            run.addArgs(&.{ @tagName(id), package.sha256 });
            if (archives.ucrt_mirror) |dir|
                run.addFileArg(.{ .cwd_relative = b.pathJoin(&.{ dir, filename }) })
            else
                run.addArg(b.fmt("{s}{s}", .{ pins.ucrt_base, filename }));
        }
        return sdk;
    }

    /// A dependency of install alone is insufficient: Zig schedules siblings
    /// concurrently. Gate compile steps themselves, except the fetch bootstrap.
    pub fn gateCompiles(archives: Archives) void {
        var seen: std.AutoHashMapUnmanaged(*Build.Step, void) = .empty;
        for (archives.b.top_level_steps.values()) |top| archives.gate(&seen, &top.step);
    }

    fn gate(archives: Archives, seen: *std.AutoHashMapUnmanaged(*Build.Step, void), step: *Build.Step) void {
        if (step == archives.ready or step == &archives.unpack.step) return;
        if ((seen.getOrPut(archives.b.allocator, step) catch @panic("OOM")).found_existing) return;
        for (step.dependencies.items) |prereq| archives.gate(seen, prereq);
        if (step.cast(Build.Step.Compile)) |compile| {
            for (compile.getCompileDependencies(true)) |linked| archives.gate(seen, &linked.step);
            step.dependOn(archives.ready);
        }
    }
};
