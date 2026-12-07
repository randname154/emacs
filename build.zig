// SPDX-License-Identifier: GPL-3.0-or-later
const std = @import("std");
const Options = @import("nt/zig/win32-options.zig").Options;
const Version = @import("nt/zig/version.zig");
const ManagedDeps = @import("nt/zig/win32-deps.zig").ManagedDeps;

// Native Windows x64 build for the pinned GNU/UCRT profile.
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{ .default_target = .{
        .cpu_arch = .x86_64,
        .os_tag = .windows,
        .abi = .gnu,
    } });
    if (target.result.os.tag != .windows or target.result.cpu.arch != .x86_64 or
        target.result.abi != .gnu)
        std.debug.panic("this build supports x86_64-windows-gnu only", .{});

    const version = Version.read(b);
    const optimize = b.standardOptimizeOption(.{});
    const options = Options.parse(b);
    const live_output = b.option(bool, "live-build-output", "Stream download and editor-stage output for CI diagnostics (reruns those steps)") orelse false;
    const managed = ManagedDeps.add(b, target, options, live_output);
    const dep_step = b.step("win32-deps", "Build or fetch and stage just the selected Zig-managed DLLs");
    if (managed.bin_dir) |bin| dep_step.dependOn(&b.addInstallDirectory(.{
        .source_dir = bin,
        .install_dir = .bin,
        .install_subdir = "",
    }).step);
    const jit_step = b.step("win32-jit-sdk", "Install the optional GCC/libgccjit runtime under the prefix's jit-sdk directory");
    if (managed.jit_sdk) |sdk| {
        jit_step.dependOn(&b.addInstallDirectory(.{
            .source_dir = sdk,
            .install_dir = .prefix,
            .install_subdir = "jit-sdk",
            .exclude_extensions = &.{".pkg.tar.zst"},
        }).step);
    } else {
        jit_step.dependOn(&b.addFail("win32-jit-sdk requires -Dwith-native-compilation=true -Dwith-zlib=true and no custom SDK override.").step);
    }
    const support = b.step("win32-tools", "Build and install Emacs's Win32 helpers (not the editor)");
    b.getInstallStep().dependOn(support);
    const headers = b.addWriteFiles();
    const config = headers.addCopyFile(b.path("nt/zig/helper-config.h"), "config.h");

    const resource = b.addConfigHeader(.{
        .style = .{ .autoconf_at = b.path("nt/emacs.rc.in") },
        .include_path = "emacs.rc",
    }, .{});
    version.addResourceValues(b, resource);

    const tools = [_]struct { name: []const u8, gui: bool }{
        .{ .name = "runemacs", .gui = true },
        .{ .name = "cmdproxy", .gui = false },
        .{ .name = "ddeclient", .gui = false },
    };
    var launcher: ?*std.Build.Step.Compile = null;
    for (tools) |tool| {
        const module = b.createModule(.{
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        });
        module.addIncludePath(config.dirname());
        module.addCSourceFile(.{
            .file = b.path(b.fmt("nt/{s}.c", .{tool.name})),
            .flags = &.{"-std=gnu17"},
        });
        if (tool.gui) module.addWin32ResourceFile(.{
            .file = resource.getOutputFile(),
            .flags = &.{"/DWIN64"},
            .include_paths = &.{b.path("nt")},
        });

        const exe = b.addExecutable(.{ .name = tool.name, .root_module = module });
        exe.subsystem = if (tool.gui) .windows else .console;
        if (tool.gui) launcher = exe;
        support.dependOn(&b.addInstallArtifact(exe, .{}).step);
        if (!tool.gui) b.getInstallStep().dependOn(&b.addInstallFile(exe.getEmittedBin(), b.fmt("{s}/{s}.exe", .{ version.libexec(b), tool.name })).step);
    }

    const editor_config = @import("nt/zig/win32-config.zig").add(b, target, options, version.text);
    const config_step = b.step("win32-config", "Write the generated editor config to the install prefix for inspection");
    config_step.dependOn(&b.addInstallFile(editor_config, "build-config/config.h").step);
    config_step.dependOn(&b.addInstallFile(editor_config.dirname().path(b, "win32-portability.h"), "build-config/win32-portability.h").step);
    const generators = addGeneratorSteps(b, target, optimize, options.system_gmp, editor_config);
    addUserTools(b, target, optimize, generators.gnu, editor_config, version);
    const native = b.graph.host.result.os.tag == .windows and b.graph.host.result.cpu.arch == .x86_64;
    const info = b.option(bool, "info", "Generate and install the GNU Info manuals") orelse native;
    const makeinfo_step = b.step("win32-makeinfo", "Build the optional makeinfo helper (-Dinfo=true)");
    const makeinfo = if (info) @import("nt/zig/texinfo/build-makeinfo.zig").add(b, target) else null;
    if (makeinfo) |exe| makeinfo_step.dependOn(&b.addInstallArtifact(exe, .{}).step);
    const package = b.step("package-win32", "Create a portable ZIP of the installed Windows editor");
    if (addCoreStep(b, target, optimize, generators, resource.getOutputFile(), options, managed, editor_config, version)) |core| {
        if (native) {
            const external_bin = dependencyBin(b, options);
            const jit: ?std.Build.LazyPath = if (options.precompile())
                managed.jit_sdk orelse std.Build.LazyPath{ .cwd_relative = options.jit_prefix orelse @panic("Precompilation requires a GCC/libgccjit runtime") }
            else
                null;
            const stage = addEditorStep(b, core, options, managed.bin_dir orelse external_bin, jit, live_output, version);
            if (makeinfo) |exe| addInfoStep(b, stage, exe, version);
            if (options.bundle and options.prefix == null) managed.install(b);
            if (options.bundle and options.prefix != null) {
                b.installDirectory(.{
                    .source_dir = external_bin.?,
                    .install_dir = .bin,
                    .install_subdir = "",
                    .include_extensions = &.{".dll"},
                });
                const licenses = b.pathJoin(&.{ options.prefix.?, "share", "licenses" });
                if (std.Io.Dir.cwd().access(b.graph.io, licenses, .{})) |_| {
                    b.installDirectory(.{
                        .source_dir = .{ .cwd_relative = licenses },
                        .install_dir = .prefix,
                        .install_subdir = "share/licenses",
                    });
                } else |_| {}
            }
            addPackageStep(b, package, options.precompile(), version);
        }
    }
    if (!native) {
        package.dependOn(b.getInstallStep());
        b.getInstallStep().dependOn(&b.addFail(
            "Full editor build requires a native x86_64 Windows host; use win32-* for cross-build diagnostics.",
        ).step);
    }

    const smoke = b.step("test-win32", "Run the Win32 launcher smoke test on a native Windows host");
    if (b.graph.host.result.os.tag == .windows and b.graph.host.result.cpu.arch == .x86_64) {
        const stub = b.addExecutable(.{
            .name = "emacs",
            .root_module = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true }),
        });
        stub.root_module.addCSourceFile(.{ .file = b.path("nt/zig/launch-probe.c") });

        const launch_files = b.addWriteFiles();
        const probe_launcher = launch_files.addCopyFile(launcher.?.getEmittedBin(), "path with spaces/runemacs.exe");
        _ = launch_files.addCopyFile(stub.getEmittedBin(), "path with spaces/emacs.exe");

        const run = b.addRunFile(probe_launcher);
        run.addArgs(&.{ "-wait", "hello windows" });
        run.expectExitCode(42);
        smoke.dependOn(&run.step);
    } else {
        const fail = b.addFail("Native launcher smoke test requires an x86_64 Windows build host.");
        smoke.dependOn(&fail.step);
    }
}

fn configureModule(b: *std.Build, module: *std.Build.Module, config: std.Build.LazyPath) void {
    module.addIncludePath(config.dirname());
    for ([_][]const u8{ "nt/inc", "nt/zig/profile/lib", "lib", "src" }) |dir|
        module.addIncludePath(b.path(dir));
}

const Generators = struct { gnu: *std.Build.Step.Compile, doc: *std.Build.Step.Compile, stamp: *std.Build.Step.Compile };

fn addGeneratorSteps(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, system_gmp: bool, config: std.Build.LazyPath) Generators {
    const support = b.step("win32-generators", "Build the pinned Win32 Gnulib archive and build-time generators");
    const gnu_mod = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true });
    configureModule(b, gnu_mod, config);
    gnu_mod.addCSourceFiles(.{
        .root = b.path("lib"),
        .files = &.{
            "fingerprint.c",
            "memmem.c",
            "mempcpy.c",
            "mktime.c",
            "binary-io.c",
            "boot-time.c",
            "byteswap.c",
            "c-ctype.c",
            "c-strcasecmp.c",
            "c-strncasecmp.c",
            "close-stream.c",
            "md5-stream.c",
            "md5.c",
            "sha1.c",
            "sha256.c",
            "sha512.c",
            "sha3.c",
            "dtoastr.c",
            "dtotimespec.c",
            "endian.c",
            "execinfo.c",
            "filemode.c",
            "filevercmp.c",
            "fpending.c",
            "getdelim.c",
            "getline.c",
            "getopt.c",
            "getopt1.c",
            "getrandom.c",
            "gettime.c",
            "gettimeofday.c",
            "malloc/dynarray_at_failure.c",
            "malloc/dynarray_emplace_enlarge.c",
            "malloc/dynarray_finalize.c",
            "malloc/dynarray_resize.c",
            "malloc/dynarray_resize_clear.c",
            "memrchr.c",
            "mkostemp.c",
            "nstrftime.c",
            "qcopy-acl.c",
            "sig2str.c",
            "sigdescr_np.c",
            "stat-time.c",
            "stdbit.c",
            "stdc_bit_width.c",
            "stdc_count_ones.c",
            "stdc_leading_zeros.c",
            "stdc_trailing_zeros.c",
            "stpcpy.c",
            "tempname.c",
            "time_r.c",
            "time_rz.c",
            "timegm.c",
            "tzsanitize.c",
            "timespec.c",
            "timespec-add.c",
            "timespec-sub.c",
            "u64.c",
        },
        .flags = &.{"-std=gnu17"},
    });
    if (!system_gmp) gnu_mod.addCSourceFile(.{
        .file = b.path("lib/mini-gmp-gnulib.c"),
        .flags = &.{"-std=gnu17"},
    });
    const gnu = b.addLibrary(.{ .name = "gnu", .root_module = gnu_mod });
    support.dependOn(&b.addInstallArtifact(gnu, .{}).step);
    var doc: ?*std.Build.Step.Compile = null;
    var stamp: ?*std.Build.Step.Compile = null;
    for ([_][]const u8{ "make-docfile", "make-fingerprint" }) |name| {
        const module = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true });
        configureModule(b, module, config);
        module.addCSourceFile(.{
            .file = b.path(b.fmt("lib-src/{s}.c", .{name})),
            .flags = &.{"-std=gnu17"},
        });
        module.linkLibrary(gnu);
        const exe = b.addExecutable(.{ .name = name, .root_module = module });
        exe.subsystem = .console;
        if (std.mem.eql(u8, name, "make-docfile")) doc = exe else stamp = exe;
        support.dependOn(&b.addInstallArtifact(exe, .{}).step);
    }
    return .{ .gnu = gnu, .doc = doc.?, .stamp = stamp.? };
}

fn addUserTools(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, gnu: *std.Build.Step.Compile, config: std.Build.LazyPath, version: Version) void {
    const utilities = b.step("win32-utilities", "Build and install the editor client, taggers and runtime utilities");
    b.getInstallStep().dependOn(utilities);
    const rc = b.addConfigHeader(.{
        .style = .{ .autoconf_at = b.path("nt/emacsclient.rc.in") },
        .include_path = "emacsclient.rc",
    }, .{});
    version.addResourceValues(b, rc);
    const path = version.libexec(b);
    for ([_][]const u8{ "etags", "ebrowse", "emacsclient", "emacsclientw", "hexl", "movemail" }) |name| {
        const m = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true });
        configureModule(b, m, config);
        m.addIncludePath(b.path("lib-src"));
        if (std.mem.eql(u8, name, "etags"))
            m.addCSourceFile(.{ .file = b.path("lib/regex.c"), .flags = &.{"-std=gnu17"} });
        const gui = std.mem.eql(u8, name, "emacsclientw");
        const file = if (gui) "emacsclient" else name;
        m.addCSourceFile(.{ .file = b.path(b.fmt("lib-src/{s}.c", .{file})), .flags = &.{"-std=gnu17"} });
        m.addCSourceFile(.{ .file = b.path("lib-src/ntlib.c"), .flags = &.{"-std=gnu17"} });
        if (std.mem.eql(u8, name, "movemail"))
            m.addCSourceFile(.{ .file = b.path("lib-src/pop.c"), .flags = &.{"-std=gnu17"} });
        if (gui) m.addWin32ResourceFile(.{ .file = rc.getOutputFile(), .include_paths = &.{b.path("nt")} });
        m.linkLibrary(gnu);
        m.linkSystemLibrary("ws2_32", .{ .use_pkg_config = .no });
        m.linkSystemLibrary("comctl32", .{ .use_pkg_config = .no });
        const exe = b.addExecutable(.{ .name = name, .root_module = m });
        exe.subsystem = if (gui) .windows else .console;
        if (std.mem.eql(u8, name, "movemail") or std.mem.eql(u8, name, "hexl")) {
            utilities.dependOn(&b.addInstallFile(exe.getEmittedBin(), b.fmt("{s}/{s}.exe", .{ path, name })).step);
        } else utilities.dependOn(&b.addInstallArtifact(exe, .{}).step);
    }
}

const doc_sources = [_][]const u8{
    "dispnew.c",
    "frame.c",
    "scroll.c",
    "xdisp.c",
    "menu.c",
    "window.c",
    "charset.c",
    "coding.c",
    "category.c",
    "ccl.c",
    "character.c",
    "chartab.c",
    "bidi.c",
    "term.c",
    "terminal.c",
    "xfaces.c",
    "emacs.c",
    "keyboard.c",
    "macros.c",
    "keymap.c",
    "sysdep.c",
    "bignum.c",
    "buffer.c",
    "filelock.c",
    "insdel.c",
    "marker.c",
    "minibuf.c",
    "fileio.c",
    "dired.c",
    "cmds.c",
    "casetab.c",
    "casefiddle.c",
    "indent.c",
    "search.c",
    "regex-emacs.c",
    "undo.c",
    "alloc.c",
    "pdumper.c",
    "data.c",
    "doc.c",
    "editfns.c",
    "callint.c",
    "eval.c",
    "floatfns.c",
    "fns.c",
    "sort.c",
    "font.c",
    "print.c",
    "lread.c",
    "syntax.c",
    "bytecode.c",
    "comp.c",
    "process.c",
    "gnutls.c",
    "callproc.c",
    "region-cache.c",
    "sound.c",
    "timefns.c",
    "atimer.c",
    "doprnt.c",
    "intervals.c",
    "textprop.c",
    "composite.c",
    "xml.c",
    "lcms.c",
    "profiler.c",
    "decompress.c",
    "thread.c",
    "systhread.c",
    "sqlite.c",
    "treesit.c",
    "itree.c",
    "json.c",
    "w32fns.c",
    "w32menu.c",
    "w32reg.c",
    "w32font.c",
    "w32term.c",
    "w32xfns.c",
    "w32select.c",
    "w32uniscribe.c",
    "w32dwrite.c",
    "w32cygwinx.c",
    "w32.c",
    "w32console.c",
    "w32heap.c",
    "w32inevt.c",
    "w32proc.c",
    "fontset.c",
    "fringe.c",
    "image.c",
};

const cross_platform_doc_inputs = [_]struct { arg: []const u8, source: []const u8 }{
    .{ .arg = "dosfns.o", .source = "dosfns.c" },
    .{ .arg = "msdos.o", .source = "msdos.c" },
    .{ .arg = "xterm.o", .source = "xterm.c" },
    .{ .arg = "xfns.o", .source = "xfns.c" },
    .{ .arg = "xmenu.o", .source = "xmenu.c" },
    .{ .arg = "xselect.o", .source = "xselect.c" },
    .{ .arg = "xrdb.o", .source = "xrdb.c" },
    .{ .arg = "xsmfns.o", .source = "xsmfns.c" },
    .{ .arg = "fringe.o", .source = "fringe.c" },
    .{ .arg = "image.o", .source = "image.c" },
    .{ .arg = "fontset.o", .source = "fontset.c" },
    .{ .arg = "dbusbind.o", .source = "dbusbind.c" },
    .{ .arg = "cygw32.o", .source = "cygw32.c" },
    .{ .arg = "nsterm.o", .source = "nsterm.m" },
    .{ .arg = "nsfns.o", .source = "nsfns.m" },
    .{ .arg = "nsmenu.o", .source = "nsmenu.m" },
    .{ .arg = "nsselect.o", .source = "nsselect.m" },
    .{ .arg = "nsimage.o", .source = "nsimage.m" },
    .{ .arg = "nsfont.o", .source = "nsfont.m" },
    .{ .arg = "macfont.o", .source = "macfont.m" },
    .{ .arg = "nsxwidget.o", .source = "nsxwidget.m" },
    .{ .arg = "w32.o", .source = "w32.c" },
    .{ .arg = "w32console.o", .source = "w32console.c" },
    .{ .arg = "w32cygwinx.o", .source = "w32cygwinx.c" },
    .{ .arg = "w32fns.o", .source = "w32fns.c" },
    .{ .arg = "w32heap.o", .source = "w32heap.c" },
    .{ .arg = "w32inevt.o", .source = "w32inevt.c" },
    .{ .arg = "w32notify.o", .source = "w32notify.c" },
    .{ .arg = "w32menu.o", .source = "w32menu.c" },
    .{ .arg = "w32proc.o", .source = "w32proc.c" },
    .{ .arg = "w32reg.o", .source = "w32reg.c" },
    .{ .arg = "w32select.o", .source = "w32select.c" },
    .{ .arg = "w32term.o", .source = "w32term.c" },
    .{ .arg = "w32xfns.o", .source = "w32xfns.c" },
    .{ .arg = "w16select.o", .source = "w16select.c" },
    .{ .arg = "widget.o", .source = "widget.c" },
    .{ .arg = "xfont.o", .source = "xfont.c" },
    .{ .arg = "ftfont.o", .source = "ftfont.c" },
    .{ .arg = "xftfont.o", .source = "xftfont.c" },
    .{ .arg = "gtkutil.o", .source = "gtkutil.c" },
    .{ .arg = "xsettings.o", .source = "xsettings.c" },
    .{ .arg = "xgselect.o", .source = "xgselect.c" },
    .{ .arg = "termcap.o", .source = "termcap.c" },
    .{ .arg = "hbfont.o", .source = "hbfont.c" },
    .{ .arg = "haikuterm.o", .source = "haikuterm.c" },
    .{ .arg = "haikufns.o", .source = "haikufns.c" },
    .{ .arg = "haikumenu.o", .source = "haikumenu.c" },
    .{ .arg = "haikufont.o", .source = "haikufont.c" },
    .{ .arg = "androidterm.o", .source = "androidterm.c" },
    .{ .arg = "androidfns.o", .source = "androidfns.c" },
    .{ .arg = "androidfont.o", .source = "androidfont.c" },
    .{ .arg = "androidselect.c", .source = "androidselect.c" },
    .{ .arg = "androidvfs.c", .source = "androidvfs.c" },
    .{ .arg = "sfntfont-android.c", .source = "sfntfont-android.c" },
    .{ .arg = "sfntfont.c", .source = "sfntfont.c" },
};

fn makeDocRun(b: *std.Build, doc: *std.Build.Step.Compile, host: ?[]const u8) ?*std.Build.Step.Run {
    const run = if (b.graph.host.result.os.tag == .windows and b.graph.host.result.cpu.arch == .x86_64)
        b.addRunArtifact(doc)
    else if (host) |path|
        b.addRunFile(.{ .cwd_relative = path })
    else
        return null;
    run.setCwd(b.path("src"));
    return run;
}

const Core = struct { temacs: std.Build.LazyPath, doc: std.Build.LazyPath };

fn addCoreStep(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, deps: Generators, resource: std.Build.LazyPath, options: Options, managed: ManagedDeps, config: std.Build.LazyPath, version: Version) ?Core {
    const core = b.step("win32-core", "Build the temacs C executable (without a Lisp dump)");
    const doc_data = b.step("win32-doc", "Generate the platform-independent etc/DOC");
    const stamp_core = b.step("win32-stamped-core", "Stamp temacs.exe as input for the portable dumper");
    const host_stamp = b.option([]const u8, "host-make-fingerprint", "Absolute path to a patched host-native make-fingerprint (cross compilation only)");
    const host_makedoc = b.option([]const u8, "host-make-docfile", "Absolute path to a matching host-native make-docfile (cross compilation only)");
    const gen = makeDocRun(b, deps.doc, host_makedoc) orelse {
        const missing = b.addFail("Cross-building win32-core or win32-doc requires a matching Emacs host-native make-docfile; pass -Dhost-make-docfile=<absolute path>.");
        core.dependOn(&missing.step);
        doc_data.dependOn(&missing.step);
        stamp_core.dependOn(&missing.step);
        return null;
    };
    const doc = makeDocRun(b, deps.doc, host_makedoc).?;
    for (cross_platform_doc_inputs) |input| {
        doc.addArg(input.arg);
        doc.addFileInput(b.path("src").path(b, input.source));
    }
    gen.addArg("-g");
    const extra = options.extraSources(b);
    const filenames = b.allocator.alloc([]const u8, doc_sources.len + extra.len) catch @panic("OOM");
    @memcpy(filenames[0..doc_sources.len], &doc_sources);
    @memcpy(filenames[doc_sources.len..], extra);
    var all_sources: std.ArrayList([]const u8) = .empty;
    all_sources.appendSlice(b.allocator, filenames) catch @panic("OOM");
    all_sources.appendSlice(b.allocator, &.{"tparam.c"}) catch @panic("OOM");
    var object_names: std.ArrayList(u8) = .empty;
    for (all_sources.items) |c| {
        const o = b.fmt("{s}.o", .{c[0 .. c.len - 2]});
        object_names.appendSlice(b.allocator, b.fmt("\"{s}\",\n", .{o})) catch @panic("OOM");
    }
    for (filenames) |c| {
        const o = b.fmt("{s}.o", .{c[0 .. c.len - 2]});
        gen.addArg(o);
        doc.addArg(o);
        gen.addFileInput(b.path("src").path(b, c));
        doc.addFileInput(b.path("src").path(b, c));
    }
    const doc_out = doc.captureStdOut(.{});
    doc_data.dependOn(&b.addInstallFile(doc_out, b.fmt("share/emacs/{s}/etc/DOC", .{version.text})).step);
    const headers = b.addWriteFiles();
    _ = headers.addCopyFile(gen.captureStdOut(.{}), "globals.h");
    _ = headers.add("buildobj.h", object_names.items);
    if (options.modules) {
        const module_header = headers.add("emacs-module.h", makeModuleHeader(b, version));
        b.getInstallStep().dependOn(&b.addInstallHeaderFile(module_header, "emacs-module.h").step);
    }
    const paths = b.addConfigHeader(.{
        .style = .{ .autoconf_at = b.path("nt/epaths.nt") },
        .include_path = "epaths.h",
    }, .{
        .CFG = .@"x86_64-w64-mingw32",
        .SRC = .@"..",
    });
    paths.addIdent("VER", version.text);

    const module = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true });
    configureModule(b, module, config);
    options.configure(b, module);
    managed.configure(module);
    module.addIncludePath(headers.getDirectory());
    module.addConfigHeader(paths);
    module.addCMacro("emacs", "1");
    module.addCSourceFiles(.{
        .root = b.path("src"),
        .files = all_sources.items,
        .flags = &.{
            "-std=gnu17",
            "-Wno-tautological-constant-out-of-range-compare",
            "-Wno-pointer-sign",
            "-Wno-implicit-const-int-float-conversion",
            "-Wno-initializer-overrides",
            "-Wno-constant-conversion",
        },
    });
    module.addWin32ResourceFile(.{
        .file = resource,
        .flags = &.{"/DWIN64"},
        .include_paths = &.{b.path("nt")},
    });
    module.linkLibrary(deps.gnu);
    for ([_][]const u8{ "winmm", "gdi32", "comdlg32", "mpr", "winspool", "ole32", "comctl32" }) |lib|
        module.linkSystemLibrary(lib, .{ .use_pkg_config = .no });
    const temacs = b.addExecutable(.{ .name = "temacs-unstamped", .root_module = module });
    temacs.subsystem = .console;
    temacs.entry = .{ .symbol_name = "__start" };
    temacs.stack_size = 0x00800000;
    temacs.image_base = 0x400000000;
    core.dependOn(&b.addInstallArtifact(temacs, .{}).step);
    const stamp = if (b.graph.host.result.os.tag == .windows and b.graph.host.result.cpu.arch == .x86_64)
        b.addRunArtifact(deps.stamp)
    else if (host_stamp) |path|
        b.addRunFile(.{ .cwd_relative = path })
    else {
        stamp_core.dependOn(&b.addFail("Cross-building win32-stamped-core requires -Dhost-make-fingerprint=<absolute path> to the patched host utility.").step);
        return null;
    };
    stamp.addArg("-o");
    const output = stamp.addOutputFileArg2("temacs.exe", .{});
    stamp.addFileArg(temacs.getEmittedBin());
    stamp_core.dependOn(&b.addInstallBinFile(output, "temacs.exe").step);
    return .{ .temacs = output, .doc = doc_out };
}

fn addEditorStep(b: *std.Build, core: Core, options: Options, dependency_bin: ?std.Build.LazyPath, jit: ?std.Build.LazyPath, live_output: bool, version: Version) std.Build.LazyPath {
    const driver = b.addExecutable(.{
        .name = "emacs-editor-stage",
        .root_module = b.createModule(.{
            .root_source_file = b.path("nt/zig/editor-stage.zig"),
            .target = b.graph.host,
            .optimize = .ReleaseSafe,
        }),
    });
    const run = b.addRunArtifact(driver);
    run.setName("bootstrap, generate and byte-compile Lisp, dump the editor");
    if (live_output) run.stdio = .inherit;
    run.addDirectoryArg2(b.path("."), .{ .make_absolute = true });
    const stage = run.addOutputDirectoryArg2("editor", .{ .make_absolute = true });
    run.addFileArg2(core.temacs, .{ .make_absolute = true });
    run.addFileArg2(core.doc, .{ .make_absolute = true });
    run.addFileInput(b.path("nt/zig/editor-stage.el"));
    if (options.small_ja_dic) run.setEnvironmentVariable("EMACS_ZIG_SMALL_JA_DIC", "yes");
    if (dependency_bin) |bin| addStagedDlls(b, run, bin);
    if (jit) |sdk| {
        run.addDirectoryArg2(sdk.path(b, "bin"), .{ .prefix = "--jit-bin=", .make_absolute = true });
        run.setEnvironmentVariable("EMACS_ZIG_NATIVE_MODE", @tagName(options.native_mode));
        run.setEnvironmentVariable("EMACS_ZIG_NATIVE_JOBS", b.fmt("{d}", .{options.native_jobs}));
        run.addFileInput(b.path("nt/zig/native-stage.el"));
        if (options.jit_prefix != null) trackSdkBin(b, run, sdk.path(b, "bin"));
    }
    for ([_][]const u8{ "lisp", "etc", "leim", "admin/charsets", "admin/unidata", "admin/grammars" }) |name|
        trackEditorInputs(b, run, name);
    const install = b.getInstallStep();
    install.dependOn(&b.addInstallBinFile(stage.path(b, "src/emacs.exe"), "emacs.exe").step);
    install.dependOn(&b.addInstallBinFile(stage.path(b, "src/emacs.pdmp"), "emacs.pdmp").step);
    if (options.precompile()) install.dependOn(&b.addInstallDirectory(.{
        .source_dir = stage.path(b, "native-lisp"),
        .install_dir = .prefix,
        .install_subdir = "native-lisp",
        .include_extensions = &.{".eln"},
    }).step);
    for ([_][]const u8{ "lisp", "etc" }) |tree|
        install.dependOn(&b.addInstallDirectory(.{
            .source_dir = stage.path(b, tree),
            .install_dir = .prefix,
            .install_subdir = b.fmt("share/emacs/{s}/{s}", .{ version.text, tree }),
        }).step);
    install.dependOn(&b.addInstallDirectory(.{
        .source_dir = b.path("doc/man"),
        .install_dir = .prefix,
        .install_subdir = "share/man/man1",
        .include_extensions = &.{".1"},
        .exclude_extensions = &.{"ChangeLog.1"},
    }).step);
    return stage;
}

fn trackEditorInputs(b: *std.Build, run: *std.Build.Step.Run, name: []const u8) void {
    const io = b.graph.io;
    const dir = b.root.root_dir.handle.openDir(io, b.pathJoin(&.{ b.root.sub_path, name }), .{ .iterate = true }) catch
        @panic("missing editor build input directory");
    defer dir.close(io);
    var walker = dir.walk(b.allocator) catch @panic("OOM");
    defer walker.deinit();
    while (walker.next(io) catch @panic("cannot enumerate editor build inputs")) |entry| {
        if (entry.kind != .file) continue;
        if (std.mem.endsWith(u8, entry.path, ".elc") or std.mem.endsWith(u8, entry.path, ".eln"))
            continue;
        run.addFileInput(b.path(b.pathJoin(&.{ name, entry.path })));
    }
}

fn addPackageStep(b: *std.Build, step: *std.Build.Step, precompile: bool, version: Version) void {
    const exe = b.addExecutable(.{
        .name = "emacs-zip",
        .root_module = b.createModule(.{
            .root_source_file = b.path("nt/zig/package.zig"),
            .target = b.graph.host,
            .optimize = .ReleaseSafe,
        }),
    });
    const run = b.addRunArtifact(exe);
    run.step.dependOn(b.getInstallStep());
    run.has_side_effects = true;
    run.addDirectoryArg2(.{ .relative = .{ .base = .install_prefix } }, .{ .make_absolute = true });
    if (precompile) run.addArg("--native-lisp");
    const filename = b.fmt("emacs-{s}-x86_64-windows.zip", .{version.text});
    const archive = run.addOutputFileArg2(filename, .{ .make_absolute = true });
    step.dependOn(&b.addInstallFile(archive, filename).step);
}

fn addInfoStep(b: *std.Build, stage: std.Build.LazyPath, makeinfo: *std.Build.Step.Compile, version: Version) void {
    const exe = b.addExecutable(.{
        .name = "emacs-info-stage",
        .root_module = b.createModule(.{
            .root_source_file = b.path("nt/zig/docs.zig"),
            .target = b.graph.host,
            .optimize = .ReleaseSafe,
        }),
    });
    const run = b.addRunArtifact(exe);
    run.addDirectoryArg2(b.path("."), .{ .make_absolute = true });
    const output = run.addOutputDirectoryArg2("manuals", .{ .make_absolute = true });
    run.addFileArg2(makeinfo.getEmittedBin(), .{ .make_absolute = true });
    run.addFileArg2(stage.path(b, "src/emacs.exe"), .{ .make_absolute = true });
    run.addFileInput(stage.path(b, "src/emacs.pdmp"));
    run.addArg(version.text);
    trackEditorInputs(b, run, "doc");

    b.getInstallStep().dependOn(&b.addInstallDirectory(.{
        .source_dir = output.path(b, "info"),
        .install_dir = .prefix,
        .install_subdir = "share/info",
    }).step);
}

fn makeModuleHeader(b: *std.Build, version: Version) []const u8 {
    const io = b.graph.io;
    const dir = b.root.root_dir.handle;
    const base = b.pathJoin(&.{ b.root.sub_path, "src" });
    var body: []const u8 = dir.readFileAlloc(io, b.pathJoin(&.{ base, "emacs-module.in.h" }), b.allocator, .limited(1 << 20)) catch @panic("cannot read module header template");
    body = std.mem.replaceOwned(u8, b.allocator, body, "@emacs_major_version@", b.fmt("{d}", .{version.major})) catch @panic("OOM");
    for (25..@as(usize, version.major) + 1) |v| {
        const snippet = dir.readFileAlloc(io, b.pathJoin(&.{ base, b.fmt("module-env-{d}.h", .{v}) }), b.allocator, .limited(1 << 20)) catch @panic("cannot read module environment snippet");
        body = std.mem.replaceOwned(u8, b.allocator, body, b.fmt("@module_env_snippet_{d}@", .{v}), snippet) catch @panic("OOM");
    }
    return body;
}

fn dependencyBin(b: *std.Build, options: Options) ?std.Build.LazyPath {
    const root = options.prefix orelse return null;
    const bin = b.pathJoin(&.{ root, "bin" });
    std.Io.Dir.cwd().access(b.graph.io, bin, .{}) catch {
        if (options.bundle) @panic("-Dbundle-deps requires a bin directory in the SDK");
        return null;
    };
    return .{ .cwd_relative = bin };
}

fn addStagedDlls(b: *std.Build, run: *std.Build.Step.Run, bin: std.Build.LazyPath) void {
    run.addDirectoryArg2(bin, .{ .prefix = "--deps=", .make_absolute = true });
    trackSdkBin(b, run, bin);
}

fn trackSdkBin(b: *std.Build, run: *std.Build.Step.Run, bin: std.Build.LazyPath) void {
    // Generated paths are graph dependencies. Explicit external paths also
    // need to track changed DLL content, not just the unchanged SDK path.
    const name = switch (bin) {
        .cwd_relative => |path| path,
        else => return,
    };
    var dir = std.Io.Dir.cwd().openDir(b.graph.io, name, .{ .iterate = true }) catch @panic("cannot open SDK bin");
    defer dir.close(b.graph.io);
    var it = dir.iterate();
    while (it.next(b.graph.io) catch @panic("cannot enumerate SDK bin")) |entry| {
        if (entry.kind == .file and (std.ascii.endsWithIgnoreCase(entry.name, ".dll") or std.ascii.endsWithIgnoreCase(entry.name, ".exe")))
            run.addFileInput(.{ .cwd_relative = b.pathJoin(&.{ name, entry.name }) });
    }
}
