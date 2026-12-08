// SPDX-License-Identifier: GPL-3.0-or-later
//! Fetch selected SHA-256-pinned source archives and UCRT SDK slices.
const std = @import("std");
const builtin = @import("builtin");
const Dir = std.Io.Dir;
const eq = std.mem.eql;
const Mode = enum { libraries, jit, source };

// MSYS2 uses 32 MiB windows, exceeding Zig 0.17's package fetcher's 8 MiB limit.
const window_len = 32 << 20;
const archive_limit = 64 << 20;

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(a);
    if (args.len < 7 or (args.len - 4) % 3 != 0) return error.InvalidArguments;
    const cwd = Dir.cwd();
    const out = try cwd.createDirPathOpen(io, args[1], .{});
    defer out.close(io);
    const mode = std.meta.stringToEnum(Mode, args[2]) orelse return error.InvalidMode;
    if (mode != .source) {
        for ([_][]const u8{ "include", "bin", "licenses" }) |sub| try out.createDirPath(io, sub);
    }
    const offline = if (eq(u8, args[3], "offline")) true else if (eq(u8, args[3], "https")) false else return error.InvalidMode;
    if (!offline and eq(u8, init.environ_map.get("EMACS_ZIG_DEPS_OFFLINE") orelse "", "1")) {
        std.log.err("dependency cache miss: run fetch-deps with the same build options first", .{});
        return error.OfflineDependencyCacheMiss;
    }
    var client: std.http.Client = .{ .allocator = init.gpa, .io = io };
    defer client.deinit();
    if (!offline) try client.initDefaultProxies(a, init.environ_map);

    const zstd_scratch: []u8 = if (mode == .source) &.{} else try a.alloc(u8, window_len + std.compress.zstd.block_size_max);
    var i: usize = 4;
    // Use the OS TLS downloader on Windows, with an explicit connection
    // and transfer deadline. The Zig HTTP path can block on HTTPS I/O.
    var use_curl = builtin.os.tag == .windows;
    while (i < args.len) : (i += 3) {
        const name = args[i];
        const expected = args[i + 1];
        const location = args[i + 2];
        std.debug.print("Reading pinned archive {s}\n", .{location});
        const compressed = (if (offline)
            cwd.readFileAlloc(io, location, init.gpa, .limited(archive_limit))
        else
            download(&client, init, location, &use_curl)) catch |err| {
            std.log.err("reading pinned package {s}: {t}", .{ location, err });
            return err;
        };
        defer init.gpa.free(compressed);

        var digest: [32]u8 = undefined;
        var expected_bytes: [32]u8 = undefined;
        _ = try std.fmt.hexToBytes(&expected_bytes, expected);
        std.crypto.hash.sha2.Sha256.hash(compressed, &digest, .{});
        if (!eq(u8, &digest, &expected_bytes)) {
            std.log.err("SHA-256 mismatch for {s}", .{location});
            return error.WrongArchiveHash;
        }
        const unpacked = if (mode == .source)
            extractSource(io, out, compressed)
        else
            extract(init.gpa, io, out, name, compressed, zstd_scratch, mode == .jit);
        unpacked catch |err| {
            std.log.err("extracting pinned package {s}: {t}", .{ location, err });
            return err;
        };
    }
}

fn download(client: *std.http.Client, init: std.process.Init, url: []const u8, use_curl: *bool) ![]u8 {
    if (!use_curl.*) {
        if (fetch(client, url)) |bytes| return bytes else |err| {
            // Some captive or enterprise proxies do not interoperate with Zig's
            // TLS client. Let the OS downloader use its native TLS settings.
            // No fallback for HTTP status/size/encoding errors.
            switch (err) {
                error.DownloadFailed, error.StreamTooLong, error.UnexpectedHttpEncoding => return err,
                else => {},
            }
            use_curl.* = true;
        }
    }
    const exe = if (builtin.os.tag == .windows) blk: {
        const root = init.environ_map.get("SystemRoot") orelse return error.SystemRootMissing;
        break :blk try std.fs.path.join(init.arena.allocator(), &.{ root, "System32", "curl.exe" });
    } else "curl";
    const result = try std.process.run(init.gpa, init.io, .{
        .argv = &.{ exe, "--fail", "--silent", "--show-error", "--location", "--max-redirs", "3", "--proto", "=https", "--proto-redir", "=https", "--retry", "2", "--connect-timeout", "20", "--max-time", "120", "--retry-max-time", "180", url },
        .stdout_limit = .limited(archive_limit),
        .stderr_limit = .limited(16 << 10),
        .timeout = (std.Io.Timeout{ .duration = .{ .raw = .fromSeconds(310), .clock = .awake } }).toDeadline(init.io),
    });
    defer init.gpa.free(result.stderr);
    if (result.term == .exited and result.term.exited == 0) return result.stdout;
    init.gpa.free(result.stdout);
    std.log.err("native curl could not fetch {s}: {s}", .{ url, result.stderr });
    return error.DownloadFailed;
}

fn fetch(client: *std.http.Client, url: []const u8) ![]u8 {
    var request = try client.request(.GET, try std.Uri.parse(url), .{
        .headers = .{ .accept_encoding = .{ .override = "identity" } },
        .redirect_behavior = @fromBackingInt(@intCast(3)),
        .keep_alive = false,
    });
    defer request.deinit();
    try request.sendBodiless();
    var redirect_buffer: [8 << 10]u8 = undefined;
    var response = try request.receiveHead(&redirect_buffer);
    if (response.head.status != .ok) {
        std.log.err("HTTP {d} fetching pinned package {s}", .{ @backingInt(response.head.status), url });
        return error.DownloadFailed;
    }
    if (response.head.content_encoding != .identity) return error.UnexpectedHttpEncoding;
    var read_buffer: [16 << 10]u8 = undefined;
    const reader = response.reader(&read_buffer);
    return reader.allocRemaining(client.allocator, .limited(archive_limit)) catch |err| switch (err) {
        error.ReadFailed => response.bodyErr() orelse err,
        else => err,
    };
}

fn extractSource(io: std.Io, out: Dir, bytes: []const u8) !void {
    var input = std.Io.Reader.fixed(bytes);
    var scratch: [std.compress.flate.max_window_len]u8 = undefined;
    var gzip: std.compress.flate.Decompress = .init(&input, .gzip, &scratch);
    // Use the original top-level directory unconditionally, independent of
    // HTTP headers, host OS, or Zig package root detection behavior.
    try std.tar.extract(io, out, &gzip.reader, .{ .strip_components = 0, .exclude_empty_directories = true });
}

fn extract(
    gpa: std.mem.Allocator,
    io: std.Io,
    out: Dir,
    pkg: []const u8,
    bytes: []const u8,
    scratch: []u8,
    jit: bool,
) !void {
    var source = std.Io.Reader.fixed(bytes);
    // SHA-256 already verified the whole archive above. Zig 0.17 does not
    // implement checksum verification for this buffered zstd reader.
    var zstd: std.compress.zstd.Decompress = .init(&source, scratch, .{ .window_len = window_len, .verify_checksum = false });
    var name_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    var link_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    var diagnostics: std.tar.Diagnostics = .{ .allocator = gpa };
    defer {
        for (diagnostics.errors.items) |entry| switch (entry) {
            .unsupported_file_type => |entry_info| gpa.free(entry_info.file_name),
            else => unreachable,
        };
        diagnostics.errors.deinit(gpa);
    }
    var archive = std.tar.Iterator.init(&zstd.reader, .{
        .file_name_buffer = &name_buffer,
        .link_name_buffer = &link_buffer,
        .diagnostics = &diagnostics,
    });
    while (try archive.next()) |node| {
        if (node.kind != .file) continue;
        const name = node.name;
        // The UCRT packages link against libz-1.dll.  Keep that ABI alias
        // while reserving zlib1.dll for the build-from-source recipe.
        if (!jit and (eq(u8, name, "ucrt64/bin/zlib1.dll") or eq(u8, name, "ucrt64/bin/libzlibwapi.dll")))
            continue;
        const relocated = if (jit and isJitInput(name))
            try gpa.dupe(u8, name["ucrt64/".len..])
        else if (std.mem.startsWith(u8, name, "ucrt64/include/"))
            try gpa.dupe(u8, name["ucrt64/".len..])
        else if (std.mem.startsWith(u8, name, "ucrt64/bin/") and std.ascii.endsWithIgnoreCase(name, ".dll"))
            try gpa.dupe(u8, name["ucrt64/".len..])
        else if (eq(u8, name, "ucrt64/lib/glib-2.0/include/glibconfig.h"))
            try gpa.dupe(u8, "include/glib-2.0/glibconfig.h")
        else if (eq(u8, name, "ucrt64/lib/libgmp.dll.a"))
            try gpa.dupe(u8, "lib/libgmp.dll.a")
        else if (std.mem.startsWith(u8, name, "ucrt64/share/licenses/"))
            try std.fmt.allocPrint(gpa, "licenses/{s}/{s}", .{ pkg, name["ucrt64/share/licenses/".len..] })
        else
            continue;
        defer gpa.free(relocated);

        try validatePath(relocated);
        const parent = std.fs.path.dirname(relocated) orelse return error.InvalidArchivePath;
        try out.createDirPath(io, parent);
        const dest = try out.createFile(io, relocated, .{ .exclusive = true });
        defer dest.close(io);
        var buffer: [16 << 10]u8 = undefined;
        var writer = dest.writer(io, &buffer);
        try archive.streamRemaining(node, &writer.interface);
        try writer.interface.flush();
    }
    // Current Zig tar discards hardlink targets. The immutable pins allow
    // reconstructing only audited aliases from gcc and binutils as file copies.
    for (diagnostics.errors.items) |entry| switch (entry) {
        .unsupported_file_type => |info| {
            if (@backingInt(info.file_type) != '1') return error.UnexpectedTarEntry;
            if (eq(u8, pkg, "libdeflate") and eq(u8, info.file_name, "ucrt64/bin/libdeflate-gzip.exe")) continue;
            if (!jit) return error.UnexpectedHardlink;
            var restored = false;
            for (jit_links) |link| {
                if (!eq(u8, pkg, link.package) or !std.mem.startsWith(u8, info.file_name, "ucrt64/") or
                    !eq(u8, info.file_name["ucrt64/".len..], link.alias)) continue;
                try out.copyFile(link.target, out, link.alias, io, .{ .make_path = true });
                restored = true;
                break;
            }
            if (!restored) {
                std.log.err("unrecognized pinned toolchain alias: {s}", .{info.file_name});
                return error.UnexpectedHardlink;
            }
        },
        else => return error.UnexpectedTarEntry,
    };
}

fn isJitInput(path: []const u8) bool {
    for ([_][]const u8{ "ucrt64/bin/", "ucrt64/lib/", "ucrt64/libexec/", "ucrt64/x86_64-w64-mingw32/", "ucrt64/etc/" }) |sub|
        if (std.mem.startsWith(u8, path, sub)) return true;
    return false;
}

fn validatePath(path: []const u8) !void {
    if (std.mem.indexOfAny(u8, path, "\\:") != null) return error.InvalidArchivePath;
    var components = std.mem.splitScalar(u8, path, '/');
    while (components.next()) |part| {
        if (part.len == 0 or eq(u8, part, ".") or eq(u8, part, "..")) return error.InvalidArchivePath;
    }
}

const jit_links = [_]struct { package: []const u8, alias: []const u8, target: []const u8 }{
    .{ .package = "binutils", .alias = "bin/ld.exe", .target = "bin/ld.bfd.exe" },
    .{ .package = "binutils", .alias = "x86_64-w64-mingw32/bin/ar.exe", .target = "bin/ar.exe" },
    .{ .package = "binutils", .alias = "x86_64-w64-mingw32/bin/as.exe", .target = "bin/as.exe" },
    .{ .package = "binutils", .alias = "x86_64-w64-mingw32/bin/dlltool.exe", .target = "bin/dlltool.exe" },
    .{ .package = "binutils", .alias = "x86_64-w64-mingw32/bin/ld.bfd.exe", .target = "bin/ld.bfd.exe" },
    .{ .package = "binutils", .alias = "x86_64-w64-mingw32/bin/ld.exe", .target = "bin/ld.bfd.exe" },
    .{ .package = "binutils", .alias = "x86_64-w64-mingw32/bin/nm.exe", .target = "bin/nm.exe" },
    .{ .package = "binutils", .alias = "x86_64-w64-mingw32/bin/objcopy.exe", .target = "bin/objcopy.exe" },
    .{ .package = "binutils", .alias = "x86_64-w64-mingw32/bin/objdump.exe", .target = "bin/objdump.exe" },
    .{ .package = "binutils", .alias = "x86_64-w64-mingw32/bin/ranlib.exe", .target = "bin/ranlib.exe" },
    .{ .package = "binutils", .alias = "x86_64-w64-mingw32/bin/readelf.exe", .target = "bin/readelf.exe" },
    .{ .package = "binutils", .alias = "x86_64-w64-mingw32/bin/strip.exe", .target = "bin/strip.exe" },
    .{ .package = "binutils", .alias = "x86_64-w64-mingw32/bin/windres.exe", .target = "bin/windres.exe" },
    .{ .package = "gcc", .alias = "bin/g++.exe", .target = "bin/c++.exe" },
    .{ .package = "gcc", .alias = "bin/gcc.exe", .target = "bin/cc.exe" },
    .{ .package = "gcc", .alias = "bin/x86_64-w64-mingw32-c++.exe", .target = "bin/c++.exe" },
    .{ .package = "gcc", .alias = "bin/x86_64-w64-mingw32-cc.exe", .target = "bin/cc.exe" },
    .{ .package = "gcc", .alias = "bin/x86_64-w64-mingw32-g++.exe", .target = "bin/c++.exe" },
    .{ .package = "gcc", .alias = "bin/x86_64-w64-mingw32-gcc-16.2.0.exe", .target = "bin/cc.exe" },
    .{ .package = "gcc", .alias = "bin/x86_64-w64-mingw32-gcc-ar.exe", .target = "bin/gcc-ar.exe" },
    .{ .package = "gcc", .alias = "bin/x86_64-w64-mingw32-gcc-nm.exe", .target = "bin/gcc-nm.exe" },
    .{ .package = "gcc", .alias = "bin/x86_64-w64-mingw32-gcc-ranlib.exe", .target = "bin/gcc-ranlib.exe" },
    .{ .package = "gcc", .alias = "bin/x86_64-w64-mingw32-gcc.exe", .target = "bin/cc.exe" },
    .{ .package = "gcc", .alias = "lib/gcc/x86_64-w64-mingw32/16.2.0/liblto_plugin.dll", .target = "lib/bfd-plugins/liblto_plugin.dll" },
};
