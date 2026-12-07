// SPDX-License-Identifier: GPL-3.0-or-later
const std = @import("std");
const charset = @import("charsets.zig");
const unicode = @import("unicode-early.zig");
const Dir = std.Io.Dir;
const eq = std.mem.eql;

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(a);
    if (args.len < 5) return error.ExpectedSourceStageTemacsDOC;
    var data_only = false;
    var deps: ?[]const u8 = null;
    var jit_bin: ?[]const u8 = null;
    for (args[5..]) |extra| {
        if (eq(u8, extra, "--data-only")) {
            data_only = true;
        } else if (std.mem.startsWith(u8, extra, "--deps=")) {
            deps = extra["--deps=".len..];
        } else if (std.mem.startsWith(u8, extra, "--jit-bin=")) {
            jit_bin = extra["--jit-bin=".len..];
        } else return error.UnknownOption;
    }
    const cwd = Dir.cwd();
    const root = try std.fs.path.resolve(a, &.{args[1]});
    const out = try std.fs.path.resolve(a, &.{args[2]});
    const source = try cwd.openDir(io, root, .{});
    const stage = try cwd.createDirPathOpen(io, out, .{});
    std.debug.print("Staging Lisp and runtime data\n", .{});
    for ([_][]const u8{ "lisp", "etc" }) |tree| {
        var from = try source.openDir(io, tree, .{ .iterate = true });
        defer from.close(io);
        var to = try stage.createDirPathOpen(io, tree, .{});
        defer to.close(io);
        var walker = try from.walk(a);
        defer walker.deinit();
        while (try walker.next(io)) |entry| {
            if (entry.kind != .file) continue;
            if (std.mem.endsWith(u8, entry.path, ".elc") or std.mem.endsWith(u8, entry.path, ".eln") or
                eq(u8, entry.basename, "Makefile") or eq(u8, entry.basename, "Makefile.in")) continue;
            if (eq(u8, tree, "lisp") and std.mem.endsWith(u8, entry.path, ".el")) {
                // Some sources specify utf-8-unix, including vc/log-edit.el.
                // Keep the staged copies readable regardless of Git's
                // Windows checkout settings or a source archive's line endings.
                const raw = try from.readFileAlloc(io, entry.path, init.gpa, .limited(32 << 20));
                defer init.gpa.free(raw);
                if (std.mem.indexOf(u8, raw, "\r\n") != null) {
                    const lf = try std.mem.replaceOwned(u8, init.gpa, raw, "\r\n", "\n");
                    defer init.gpa.free(lf);
                    if (std.fs.path.dirname(entry.path)) |parent| try to.createDirPath(io, parent);
                    try to.writeFile(io, .{ .sub_path = entry.path, .data = lf });
                    continue;
                }
            }
            try from.copyFile(entry.path, to, entry.path, io, .{ .make_path = true });
        }
    }
    try stage.createDirPath(io, "src");
    for ([_][]const u8{ "src/temacs.exe", "src/emacs.exe", "src/bootstrap-emacs.exe" }) |f|
        try cwd.copyFile(args[3], stage, f, io, .{});
    try cwd.copyFile(args[4], stage, "etc/DOC", io, .{});
    try charset.generate(a, io, source, stage);
    try unicode.generate(a, io, source, stage);
    if (data_only) return;
    const src = try std.fs.path.join(a, &.{ out, "src" });
    const etc = try std.fs.path.join(a, &.{ out, "etc" });
    const temacs = try std.fs.path.join(a, &.{ src, "temacs.exe" });
    const boot = try std.fs.path.join(a, &.{ src, "bootstrap-emacs.exe" });
    const editor = try std.fs.path.join(a, &.{ src, "emacs.exe" });
    const script = try std.fs.path.join(a, &.{ root, "nt/zig/editor-stage.el" });
    const env = init.environ_map;
    // Windows finds SDK DLLs beside the staging executables.  Do not
    // expose the SDK's unrelated commands to Lisp generators via PATH.
    if (deps) |bin| {
        var sdk = try cwd.openDir(io, bin, .{ .iterate = true });
        defer sdk.close(io);
        var it = sdk.iterate();
        while (try it.next(io)) |entry| {
            if (entry.kind == .file and std.ascii.endsWithIgnoreCase(entry.name, ".dll")) {
                const dest = try std.fs.path.join(a, &.{ "src", entry.name });
                try sdk.copyFile(entry.name, stage, dest, io, .{});
            }
        }
    }
    for ([_][]const u8{ "EMACSDATA", "EMACSDOC", "EMACSLOADPATH", "EMACSPATH", "EMACSNATIVELOADPATH", "EMACS_HEAP_EXEC" }) |name|
        _ = env.swapRemove(name);
    try env.put("EMACSDOC", etc);
    try env.put("EMACSDATA", etc);
    // The dumper uses PATH_DUMPLOADSEARCH; the bootstrapped executable
    // must find the staged Lisp even before the install layout exists.
    try env.put("EMACSLOADPATH", try std.fs.path.join(a, &.{ out, "lisp" }));
    try env.put("LC_ALL", "C");
    try env.put("EMACS_ZIG_SOURCE", root);
    try env.put("EMACS_ZIG_STAGE", out);
    const batch = [_][]const u8{ "--batch", "--no-site-file", "--no-site-lisp" };
    const dump = [_][]const u8{ "--bin-dest", "not-set", "--eln-dest", "not-set" };
    try run(io, env, src, &([_][]const u8{temacs} ++ batch ++ [_][]const u8{ "-l", "loadup", "--temacs=pbootstrap" } ++ dump));
    const bootstrap_settings = [_][]const u8{
        "--eval",
        "(setq vc-handled-backends nil load-no-native t native-comp-jit-compilation nil native-comp-enable-subr-trampolines nil)",
        "-l",
        script,
        "-f",
    };
    try run(io, env, src, &([_][]const u8{boot} ++ batch ++ bootstrap_settings ++ [_][]const u8{"emacs-zig-build-lisp"}));
    try run(io, env, src, &([_][]const u8{boot} ++ batch ++ bootstrap_settings ++ [_][]const u8{"emacs-zig-build-metadata"}));
    try run(io, env, src, &([_][]const u8{temacs} ++ batch ++ [_][]const u8{ "-l", "loadup", "--temacs=pdump" } ++ dump));
    if (jit_bin) |bin| {
        // Expose the GCC runtime only to native compilation and the re-dump,
        // never to Lisp generators.  Keep its normal bin/lib/libexec layout.
        const key = if (env.get("Path") != null) "Path" else "PATH";
        const old_path = env.get(key) orelse "";
        try env.put(key, try std.fmt.allocPrint(a, "{s};{s}", .{ bin, old_path }));
        _ = env.swapRemove("LISP_PRELOADED");
        const native_script = try std.fs.path.join(a, &.{ root, "nt/zig/native-stage.el" });
        try stage.createDirPath(io, "native-lisp");
        try runNativePhase(init, stage, src, editor, native_script, "emacs-zig-native-preload");
        // Preserve both the installed and the local-relative routes to
        // preloaded .eln in the dump.  The ZIP uses bin/ and native-lisp/.
        const install_bin = try std.fmt.allocPrint(a, "{s}/bin/", .{out});
        const install_root = try std.fmt.allocPrint(a, "{s}/", .{out});
        try run(io, env, src, &([_][]const u8{temacs} ++ batch ++ [_][]const u8{
            "-l",         "loadup",    "--temacs=pdump",
            "--bin-dest", install_bin, "--eln-dest",
            install_root,
        }));
        try run(io, env, src, &.{ editor, "-Q", "--batch", "-l", native_script, "-f", "emacs-zig-native-verify-preload" });
        if (eq(u8, env.get("EMACS_ZIG_NATIVE_MODE") orelse "", "aot"))
            try runNativePhase(init, stage, src, editor, native_script, "emacs-zig-native-aot");
    }
    _ = try stage.statFile(io, "src/emacs.pdmp", .{});
}

const NativeJob = struct {
    source: []const u8,
    kind: []const u8,
    failure: ?anyerror = null,
};

fn runNativePhase(init: std.process.Init, stage: Dir, src: []const u8, editor: []const u8, script: []const u8, phase: []const u8) !void {
    const a = init.arena.allocator();
    const io = init.io;
    const env = init.environ_map;
    const limit = try std.fmt.parseInt(usize, env.get("EMACS_ZIG_NATIVE_JOBS") orelse "4", 10);
    if (limit == 0 or limit > 64) return error.InvalidNativeJobs;
    try run(io, env, src, &.{ editor, "-Q", "--batch", "-l", script, "-f", phase });

    const plan = try stage.readFileAlloc(io, "native-plan.txt", a, .limited(4 << 20));
    var jobs: std.ArrayList(NativeJob) = .empty;
    var rows = std.mem.tokenizeScalar(u8, plan, '\n');
    while (rows.next()) |row| {
        const separator = std.mem.indexOfScalar(u8, row, '\t') orelse return error.InvalidNativePlan;
        const kind = row[0..separator];
        const source = row[separator + 1 ..];
        if ((!eq(u8, kind, "preloaded") and !eq(u8, kind, "ordinary")) or source.len == 0)
            return error.InvalidNativePlan;
        try jobs.append(a, .{ .source = source, .kind = kind });
    }
    // Keep a bounded pool outside Emacs so an incomplete Windows pipe or
    // a stuck GCC child cannot silently hold up every later compilation.
    var failures: usize = 0;
    for (0..(jobs.items.len + limit - 1) / limit) |chunk| {
        const begin = chunk * limit;
        const end = @min(begin + limit, jobs.items.len);
        var group: std.Io.Group = .init;
        defer group.cancel(io);
        for (jobs.items[begin..end]) |*job|
            try group.concurrent(io, runNativeJob, .{ io, env, src, editor, script, job });
        try group.await(io);
        for (jobs.items[begin..end]) |job| {
            if (job.failure) |err| {
                std.log.err("{s}: {s} failed: {t}", .{ phase, job.source, err });
                failures += 1;
            }
        }
        if (chunk % 5 == 0 or end == jobs.items.len)
            std.debug.print("{s}: {d}/{d} ({d} failed)\n", .{ phase, end, jobs.items.len, failures });
        // If the compiler is broken for every input, fail promptly instead
        // of launching thousands of identical failing child processes.
        if (failures >= 20 and failures * 2 >= end) break;
    }
    if (failures != 0) return error.NativeLispWorkerFailed;
}

fn runNativeJob(io: std.Io, env: *const std.process.Environ.Map, src: []const u8, editor: []const u8, script: []const u8, job: *NativeJob) void {
    const gpa = std.heap.page_allocator;
    const result = std.process.run(gpa, io, .{
        .argv = &.{
            editor,   "-Q",                                                                                              "--batch",
            "--eval", "(setq native-comp-jit-compilation nil native-comp-enable-subr-trampolines nil load-no-native t)", "-l",
            script,   "-f",                                                                                              "emacs-zig--native-worker",
            job.kind, job.source,
        },
        .cwd = .{ .path = src },
        .environ_map = env,
        .stdout_limit = .limited(4 << 20),
        .stderr_limit = .limited(4 << 20),
        .timeout = (std.Io.Timeout{ .duration = .{ .raw = .fromSeconds(600), .clock = .awake } }).toDeadline(io),
    }) catch |err| {
        job.failure = err;
        return;
    };
    defer gpa.free(result.stdout);
    defer gpa.free(result.stderr);
    if (result.term != .exited or result.term.exited != 0) {
        std.debug.print("Native Lisp worker failed: {s} ({any})\n{s}{s}\n", .{ job.source, result.term, result.stdout, result.stderr });
        job.failure = error.NativeLispWorkerFailed;
    }
}

fn run(io: std.Io, env: *const std.process.Environ.Map, cwd: []const u8, args: []const []const u8) !void {
    std.debug.print("Running {s} {s}\n", .{ std.fs.path.basename(args[0]), args[args.len - 1] });
    var child = try std.process.spawn(io, .{ .argv = args, .cwd = .{ .path = cwd }, .environ_map = env });
    const term = try child.wait(io);
    if (term != .exited or term.exited != 0) {
        std.debug.print("Emacs build subprocess failed: {any}\n", .{term});
        return error.EmacsBuildSubprocessFailed;
    }
}
