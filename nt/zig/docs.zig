// SPDX-License-Identifier: GPL-3.0-or-later
//! Build the installed Info tree with the pinned native Texinfo compiler.
const std = @import("std");
const Dir = std.Io.Dir;
const eq = std.mem.eql;

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const io = init.io;
    const argv = try init.minimal.args.toSlice(a);
    if (argv.len != 6) return error.ExpectedSourceOutputMakeinfoEditorVersion;
    const cwd = Dir.cwd();
    const root = argv[1];
    const output = argv[2];
    const makeinfo = argv[3];
    const emacs = argv[4];
    var src = try cwd.openDir(io, root, .{});
    defer src.close(io);
    var target = try cwd.createDirPathOpen(io, output, .{});
    defer target.close(io);
    const doc = try std.fs.path.join(a, &.{ output, "texi" });
    const info = try std.fs.path.join(a, &.{ output, "info" });
    try target.createDirPath(io, "info");
    var upstream = try src.openDir(io, "doc", .{ .iterate = true });
    defer upstream.close(io);
    var inputs = try target.createDirPathOpen(io, "texi", .{});
    defer inputs.close(io);
    var walk = try upstream.walk(a);
    defer walk.deinit();
    while (try walk.next(io)) |entry| {
        const name = entry.basename;
        if (entry.kind != .file or !(std.mem.endsWith(u8, name, ".texi") or
            std.mem.endsWith(u8, name, ".org") or eq(u8, name, "emacsver.texi.in") or
            std.mem.startsWith(u8, name, "elisp_type_hierarchy.")))
            continue;
        try upstream.copyFile(entry.path, inputs, entry.path, io, .{ .make_path = true });
    }
    try src.copyFile("lisp/org/org.el", target, "lisp/org/org.el", io, .{ .make_path = true });
    try inputs.writeFile(io, .{ .sub_path = "emacs/emacsver.texi", .data = try std.fmt.allocPrint(a, "@set EMACSVER {s}\n", .{argv[5]}) });
    const emacs_docs = try std.fs.path.join(a, &.{ doc, "emacs" });
    const misc_docs = try std.fs.path.join(a, &.{ doc, "misc" });
    const env = init.environ_map;
    for ([_][]const u8{ "EMACSDATA", "EMACSDOC", "EMACSLOADPATH", "EMACSPATH" }) |name|
        _ = env.swapRemove(name);
    const stage = std.fs.path.dirname(std.fs.path.dirname(emacs).?).?;
    const etc = try std.fs.path.join(a, &.{ stage, "etc" });
    try env.put("EMACSDATA", etc);
    try env.put("EMACSLOADPATH", try std.fs.path.join(a, &.{ stage, "lisp" }));
    try env.put("EMACSDOC", etc);
    try env.put("LC_ALL", "C");
    for ([_][]const u8{ "org", "modus-themes" }) |name| {
        try run(io, env, misc_docs, &.{ emacs, "--batch", "-Q", "--eval", "(setq vc-handled-backends nil gc-cons-threshold 50000000 org-confirm-babel-evaluate nil org-id-track-globally nil)", "-l", "ox-texinfo", "-f", "org-texinfo-export-to-texinfo-batch", try std.fmt.allocPrint(a, "{s}.org", .{name}), try std.fmt.allocPrint(a, "{s}.texi", .{name}) });
    }
    var dir: std.Io.Writer.Allocating = .init(a);
    try dir.writer.writeAll("This is the top of the INFO tree.\n\n\x1f\nFile: dir, Node: Top, This is the top of the INFO tree\n\n* Menu:\n");
    const common = "auth autotype bovine calc ccmode cl dbus dired-x ebrowse ede ediff edt efaq efaq-w32 eglot eieio emacs-gnutls emacs-mime epa erc ert eshell eudc eww flymake forms gnus htmlfontify idlwave ido info mairix-el message mh-e modus-themes newsticker nxml-mode octave-mode org pcl-cvs pgg rcirc reftex remember sasl sc semantic ses sieve smtpmail speedbar srecode todo-mode tramp transient url use-package vhdl-mode vip viper vtable widget wisent woman";
    const rules = "emacs eintr elisp " ++ common;
    var manuals = std.mem.tokenizeScalar(u8, rules, ' ');
    while (manuals.next()) |name| {
        const sub: []const u8 = if (eq(u8, name, "emacs")) "emacs" else if (eq(u8, name, "eintr")) "lispintro" else if (eq(u8, name, "elisp")) "lispref" else "misc";
        const title: []const u8 = if (eq(u8, name, "eintr")) "emacs-lisp-intro" else if (eq(u8, name, "ccmode")) "cc-mode" else name;
        const here = try std.fs.path.join(a, &.{ doc, sub });
        const texi = try std.fmt.allocPrint(a, "{s}.texi", .{title});
        const file = try std.fmt.allocPrint(a, "{s}.info", .{name});
        const dest = try std.fs.path.join(a, &.{ info, file });
        try run(io, env, here, &.{ makeinfo, "--force", "--no-split", "--enable-encoding", "-I", emacs_docs, "-I", here, "-o", dest, texi });
        const data = try cwd.readFileAlloc(io, dest, a, .limited(30 << 20));
        var lines = std.mem.tokenizeAny(u8, data, "\r\n");
        var menu = false;
        while (lines.next()) |line| {
            if (eq(u8, line, "START-INFO-DIR-ENTRY")) {
                menu = true;
                try dir.writer.writeByte('\n');
                continue;
            }
            if (eq(u8, line, "END-INFO-DIR-ENTRY")) {
                menu = false;
                continue;
            }
            if (menu) try dir.writer.print("{s}\n", .{line});
        }
    }
    try target.writeFile(io, .{ .sub_path = "info/dir", .data = dir.written() });
    for ([_][]const u8{ "elisp_type_hierarchy.jpg", "elisp_type_hierarchy.txt" }) |name|
        try src.copyFile(try std.fmt.allocPrint(a, "doc/lispref/{s}", .{name}), target, try std.fmt.allocPrint(a, "info/{s}", .{name}), io, .{});
}

fn run(io: std.Io, env: *const std.process.Environ.Map, cwd: []const u8, args: []const []const u8) !void {
    var child = try std.process.spawn(io, .{ .cwd = .{ .path = cwd }, .argv = args, .environ_map = env });
    const status = try child.wait(io);
    if (status != .exited or status.exited != 0) {
        std.debug.print("{s}: {s}: {any}\n", .{ args[0], args[args.len - 1], status });
        return error.DocumentationBuildFailed;
    }
}
