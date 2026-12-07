// SPDX-License-Identifier: GPL-3.0-or-later
// Based on GNU Emacs build recipes and generators.
// Copyright (C) 1994-2025 Free Software Foundation, Inc.
// Native equivalent of admin/charsets/Makefile.in and its map filters.
const std = @import("std");
const A = std.mem.Allocator;
const eq = std.mem.eql;
const starts = std.mem.startsWith;
const ends = std.mem.endsWith;
const Map = struct { code: u32, scalar: u32, ordinal: usize = 0 };
const Maps = std.ArrayList(Map);
const Bytes = std.Io.Writer.Allocating;

const Context = struct {
    gpa: A,
    io: std.Io,
    source: std.Io.Dir,
    stage: std.Io.Dir,

    fn read(c: Context, path: []const u8) ![]const u8 {
        const raw = try c.source.readFileAlloc(c.io, path, c.gpa, .limited(32 << 20));
        if (!ends(u8, path, ".gz")) return raw;
        var input = std.Io.Reader.fixed(raw);
        var window: [std.compress.flate.max_window_len]u8 = undefined;
        var decoder = std.compress.flate.Decompress.init(&input, .gzip, &window);
        return decoder.reader.allocRemaining(c.gpa, .limited(32 << 20)) catch |err| return decoder.err orelse err;
    }

    fn save(c: Context, name: []const u8, data: []const u8) !void {
        try c.stage.writeFile(c.io, .{ .sub_path = name, .data = data });
    }

    fn writeMap(c: Context, name: []const u8, input: []const u8, items: []const Map, compact: bool) !void {
        var out: Bytes = .init(c.gpa);
        try out.writer.print("# Generated from {s}\n", .{input});
        var i: usize = 0;
        while (i < items.len) {
            const first = items[i];
            i += 1;
            var last = first;
            if (compact) while (i < items.len and items[i].code == last.code + 1 and
                items[i].scalar == last.scalar + 1)
            {
                last = items[i];
                i += 1;
            };
            const width: usize = if (last.code <= 255) 2 else 4;
            try out.writer.print("0x{[value]X:0>[width]}", .{ .width = width, .value = first.code });
            if (last.code != first.code)
                try out.writer.print("-0x{[value]X:0>[width]}", .{ .width = width, .value = last.code });
            try out.writer.print(" 0x{X:0>4}\n", .{first.scalar});
        }
        try c.save(try std.fmt.allocPrint(c.gpa, "etc/charsets/{s}.map", .{name}), out.written());
    }
};

fn less(_: void, a: Map, b: Map) bool {
    return a.code < b.code or (a.code == b.code and
        (a.scalar < b.scalar or (a.scalar == b.scalar and a.ordinal < b.ordinal)));
}

fn hex(s: []const u8) !u32 {
    return std.fmt.parseInt(u32, if (starts(u8, s, "0x")) s[2..] else s, 16);
}

const Select = enum { single, ascii, vsc1, vsc2, high, cjk, jis_extra, cns_extra, big5_hkscs, gb18030 };
const Glibc = struct { name: []const u8, file: ?[]const u8 = null, select: Select = .single, compact: bool = true };
fn glibc(c: Context, rule: Glibc) !Maps {
    const name = rule.file orelse rule.name;
    const path = try std.fmt.allocPrint(c.gpa, "admin/charsets/glibc/{s}.gz", .{name});
    var lines = std.mem.tokenizeAny(u8, try c.read(path), "\r\n");
    var map: Maps = .empty;
    while (lines.next()) |line| {
        if (!starts(u8, line, "<U")) continue;
        const close = std.mem.indexOfScalar(u8, line, '>') orelse continue;
        const scalar = hex(line[2..close]) catch continue;
        var fields = std.mem.tokenizeAny(u8, line[close + 1 ..], " \t");
        const data = fields.next() orelse continue;
        if (!starts(u8, data, "/x") or data.len % 4 != 0) continue;
        var bytes: [4]u32 = @splat(0);
        const n = @min(data.len / 4, 4);
        for (0..n) |i| bytes[i] = try hex(data[4 * i + 2 ..][0..2]);
        const a = bytes[0];
        const b = bytes[1];
        const code: u32 = switch (rule.select) {
            .single => a,
            .ascii => if (n == 1 and a < 0xa0) a else continue,
            .vsc1 => if (n == 1) a else continue,
            .vsc2 => if (n == 1 and ((a >= 0x20 and a <= 0x7f) or a >= 0xa0)) a else continue,
            .high => if (n >= 2 and a >= 0x80) a * 256 + b else continue,
            .big5_hkscs => if (n >= 2 and a >= 0x80) a * 256 + b else continue,
            .cjk => if (n >= 2 and a >= 0xa0) (a & 127) * 256 + (b & 127) else continue,
            .jis_extra => if (n >= 3 and a == 0x8f) (b & 127) * 256 + (bytes[2] & 127) else continue,
            .cns_extra => if (n >= 4 and a == 0x8e and b == 0xaf) (bytes[2] & 127) * 256 + (bytes[3] & 127) else continue,
            .gb18030 => if (n == 2) a * 256 + b else continue,
        };
        try map.append(c.gpa, .{ .code = code, .scalar = scalar });
    }
    if (map.items.len == 0) return error.EmptyCharset;
    std.mem.sort(Map, map.items, {}, less);
    return map;
}

fn asciiMap(c: Context, file: []const u8, kind: enum { bulgarian, iana, adobe, kuten, cns }, plane: u8) !Maps {
    const path = try std.fmt.allocPrint(c.gpa, "admin/charsets/mapfiles/{s}", .{file});
    var lines = std.mem.tokenizeAny(u8, try c.read(path), "\r\n");
    var map: Maps = .empty;
    while (lines.next()) |line| {
        if (line[0] == '#') continue;
        var f = std.mem.tokenizeAny(u8, line, " \t");
        const x = f.next() orelse continue;
        const y = f.next() orelse continue;
        var code: u32 = undefined;
        var scalar: u32 = undefined;
        switch (kind) {
            .bulgarian => {
                if (!starts(u8, x, "=") or !starts(u8, y, "U+")) continue;
                code = hex(x[1..]) catch continue;
                scalar = hex(y[2..]) catch continue;
            },
            .iana => {
                if (!starts(u8, x, "0x") or !starts(u8, y, "0x")) continue;
                code = try hex(x);
                scalar = try hex(y);
            },
            .adobe => {
                code = hex(y) catch continue;
                scalar = hex(x) catch continue;
            },
            .kuten => {
                var col: ?[]const u8 = y;
                while (col) |token| : (col = f.next()) {
                    if (!starts(u8, token, "0-") or token.len != 6) continue;
                    code = (@as(u32, try std.fmt.parseInt(u8, token[2..4], 10)) + 32) * 256 +
                        @as(u32, try std.fmt.parseInt(u8, token[4..6], 10)) + 32;
                    scalar = try hex(x);
                    try map.append(c.gpa, .{ .code = code, .scalar = if (code == 0x2140) 0xff3c else scalar });
                    break;
                }
                continue;
            },
            .cns => {
                if (x.len != 7 or x[0] != 'C' or x[1] != plane or !starts(u8, y, "U+")) continue;
                code = try hex(x[3..]);
                scalar = try hex(y[2..]);
            },
        }
        try map.append(c.gpa, .{ .code = code, .scalar = scalar });
    }
    std.mem.sort(Map, map.items, {}, less);
    if (kind == .adobe) std.mem.reverse(Map, map.items);
    if (map.items.len == 0) return error.EmptyCharset;
    return map;
}

fn japanese(c: Context) !void {
    var map: Maps = .empty;
    var lines = std.mem.tokenizeAny(u8, try c.read("admin/charsets/mapfiles/CP932.TXT"), "\r\n");
    while (lines.next()) |line| {
        if (!starts(u8, line, "0x")) continue;
        var f = std.mem.tokenizeAny(u8, line, " \t");
        const code = try hex(f.next().?);
        if (code < 0x8000) continue;
        const scalar = hex(f.next() orelse continue) catch continue;
        const a = code >> 8;
        const b = code & 255;
        var group: usize = 0;
        if (a >= 0xf0) {
            group = 2;
        } else if (a == 0x89 or a == 0x88 or a == 0x81 or (a >= 0x82 and a <= 0x9f) or a == 0xe0 or (a >= 0xe1 and a <= 0xef)) {
            const row = a * 2 - @as(u32, if (a >= 0xe0) 353 else 225) + @intFromBool(b >= 0x9f);
            if (row == 45) group = 1;
            if (row >= 121 and row <= 124) group = 3;
        }
        try map.append(c.gpa, .{ .code = code, .scalar = scalar, .ordinal = group });
    }
    var pua: u32 = 0xe000;
    for (0xf0..0xfa) |a| for (0x40..0xfd) |b| {
        if (b == 0x7f) continue;
        try map.append(c.gpa, .{ .code = @intCast(a * 256 + b), .scalar = pua, .ordinal = 4 });
        pua += 1;
    };
    std.mem.sort(Map, map.items, {}, struct {
        fn byGroup(_: void, a: Map, b: Map) bool {
            return a.ordinal < b.ordinal or (a.ordinal == b.ordinal and less({}, a, b));
        }
    }.byGroup);
    var out: Bytes = .init(c.gpa);
    var pairs: Bytes = .init(c.gpa);
    try out.writer.writeAll("# Generated from admin/charsets/mapfiles/CP932.TXT\n");
    for (map.items) |m| {
        try out.writer.print("0x{X:0>4} 0x{X:0>4}", .{ m.code, m.scalar });
        if (m.ordinal == 1 or m.ordinal == 3) {
            const a = m.code >> 8;
            const b = m.code & 255;
            const row = a * 2 - @as(u32, if (a >= 0xe0) 353 else 225) + @intFromBool(b >= 0x9f);
            const col = b - @as(u32, if (b >= 0x9f) 126 else if (b >= 0x7f) 32 else 31);
            try out.writer.print(" # {d} {X:0>2}{X:0>2}", .{ m.ordinal, row, col });
            try pairs.writer.print("    (#x{X:0>2}{X:0>2} . #x{X:0>4})\n", .{ row, col, m.scalar });
        } else if (m.ordinal != 0) try out.writer.print(" # {d}", .{m.ordinal});
        try out.writer.writeByte('\n');
    }
    try c.save("etc/charsets/CP932-2BYTE.map", out.written());
    try translationTable(c, "cp51932", pairs.written());

    lines = std.mem.tokenizeAny(u8, try c.read("admin/charsets/glibc/EUC-JP-MS.gz"), "\r\n");
    pairs = .init(c.gpa);
    var state: u8 = 0;
    while (lines.next()) |line| {
        if (starts(u8, line, "% JIS X 0208")) {
            state = 1;
            continue;
        }
        if (starts(u8, line, "% JIS X 0212")) {
            state = 3;
            continue;
        }
        if (starts(u8, line, "END CHARMAP")) {
            state = 0;
            continue;
        }
        const v = if (starts(u8, line, "%IRREVERSIBLE%")) line[14..] else line;
        if (state == 0 or !starts(u8, v, "<U") or v.len < 7 or v[6] != '>') continue;
        var f = std.mem.tokenizeAny(u8, v[7..], " \t");
        const code = f.next() orelse continue;
        if (state == 1 and (eq(u8, code, "/xad/xa1") or eq(u8, code, "/xf5/xa1"))) state = 2;
        if (state == 3 and eq(u8, code, "/x8f/xf3/xf3")) state = 4;
        if (state == 2 and code.len == 8)
            try pairs.writer.print("    (#x{s}{s} . #x{s})\n", .{ code[2..4], code[6..8], v[2..6] });
        if (state == 2 and eq(u8, code, "/xad/xfc")) state = 1;
        if (state == 4 and code.len == 12)
            try pairs.writer.print("    (#x{s}{s} #x{s})\n", .{ code[6..8], code[10..12], v[2..6] });
    }
    try translationTable(c, "eucjp-ms", pairs.written());
}

fn translationTable(c: Context, name: []const u8, pairs: []const u8) !void {
    var out: Bytes = .init(c.gpa);
    try out.writer.print(";;; {s}.el --- generated Japanese translation table -*- lexical-binding: t -*-\n(let ((map '(\n{s})))\n", .{ name, pairs });
    if (eq(u8, name, "cp51932")) {
        try out.writer.writeAll("  (setq map (mapcar (lambda (x) (cons (decode-char 'japanese-jisx0208 (car x)) (cdr x))) map))\n");
    } else {
        try out.writer.writeAll(
            \\  (setq map (mapcar (lambda (x)
            \\    (let ((code (logand (car x) #x7f7f)))
            \\      (if (integerp (cdr x))
            \\          (cons (decode-char 'japanese-jisx0208 code) (cdr x))
            \\        (cons (decode-char 'japanese-jisx0212 code) (cadr x))))) map))
            \\
        );
    }
    try out.writer.print("  (define-translation-table '{s}-decode map)\n  (define-translation-table '{s}-encode (mapcar (lambda (x) (cons (cdr x) (car x))) map)))\n(provide '{s})\n", .{ name, name, name });
    try c.save(try std.fmt.allocPrint(c.gpa, "lisp/international/{s}.el", .{name}), out.written());
}

fn gbIndex(code: u32) u32 {
    return ((code >> 8) - 129) * 191 + (code & 255) - 64;
}
fn gbCode(i: u32) u32 {
    return ((i / 191 + 129) << 8) | (i % 191 + 64);
}
fn gbFour(i: u32) u32 {
    return ((i / 12600 + 129) << 24) | (((i / 1260) % 10 + 48) << 16) |
        (((i / 10) % 126 + 129) << 8) | (i % 10 + 48);
}

fn gb18030(c: Context) !void {
    const items = (try glibc(c, .{ .name = "GB180302", .file = "GB18030", .select = .gb18030 })).items;
    var used: [65536]bool = @splat(false);
    var two: Bytes = .init(c.gpa);
    var four: Bytes = .init(c.gpa);
    try two.writer.writeAll("# Generated from GB18030 in localedata/charmaps of glibc\n");
    try four.writer.writeAll("# Generated from GB18030 in localedata/charmaps of glibc\n");
    var i: usize = 0;
    while (i < items.len) {
        const m = items[i];
        const idx = gbIndex(m.code);
        var last = idx;
        i += 1;
        while (i < items.len and gbIndex(items[i].code) <= last + 1) {
            const n = gbIndex(items[i].code);
            if (n > last) {
                if (items[i].scalar != m.scalar + n - idx) break;
                last = n;
            }
            i += 1;
        }
        if (m.scalar <= 0xffff) @memset(used[m.scalar..@min(65536, m.scalar + last - idx + 1)], true);
        try two.writer.print("0x{X:0>4}", .{gbCode(idx)});
        if (last != idx) try two.writer.print("-0x{X:0>4}", .{gbCode(last)});
        try two.writer.print(" 0x{X:0>4}\n", .{m.scalar});
    }
    var code: u32 = 0;
    var u: u32 = 128;
    while (u < 65536) {
        if (used[u] or (u >= 0xd800 and u < 0xe000)) {
            u += 1;
            continue;
        }
        const first = u;
        const from = code;
        while (u < 65536 and !used[u] and u != 0xd800) {
            u += 1;
            code += 1;
        }
        try four.writer.print("0x{X:0>8}", .{gbFour(from)});
        if (code != from + 1) try four.writer.print("-0x{X:0>8}", .{gbFour(code - 1)});
        try four.writer.print("\t0x{X:0>4}\n", .{first});
    }
    try c.save("etc/charsets/GB180302.map", two.written());
    try c.save("etc/charsets/GB180304.map", four.written());
}

pub fn generate(gpa: A, io: std.Io, source: std.Io.Dir, stage: std.Io.Dir) !void {
    const c: Context = .{ .gpa = gpa, .io = io, .source = source, .stage = stage };
    try stage.createDirPath(io, "etc/charsets");
    const singles = "IBM037 IBM038 IBM256 IBM273 IBM274 IBM275 IBM277 IBM278 IBM280 IBM281 IBM284 IBM285 IBM290 IBM297 IBM420 IBM423 IBM424 IBM437 IBM500 IBM850 IBM851 IBM852 IBM855 IBM856 IBM857 IBM860 IBM861 IBM862 IBM863 IBM864 IBM865 IBM866 IBM868 IBM869 IBM870 IBM871 IBM874 IBM875 IBM880 IBM891 IBM903 IBM904 IBM905 IBM918 IBM1004 IBM1026 IBM1047 CP737 CP775 CP1125 CP1250 CP1251 CP1252 CP1253 CP1254 CP1255 CP1256 CP1257 CP1258 CP10007 KSC5636 KOI-8 KOI8-R KOI8-U KOI8-T TIS-620 VISCII HP-ROMAN8 NEXTSTEP MACINTOSH";
    var names = std.mem.tokenizeScalar(u8, singles, ' ');
    while (names.next()) |name| {
        const items = (try glibc(c, .{ .name = name })).items;
        try c.writeMap(name, name, items, true);
        if (eq(u8, name, "IBM866")) {
            const replacements = [_]u32{ 0x2019, 0x2018, 0x0301, 0x0300, 0x203a, 0x2039, 0x2191, 0x2193, 0xb1, 0xf7 };
            for (items) |*item| {
                if (item.code >= 0xf2 and item.code <= 0xfb) item.scalar = replacements[item.code - 0xf2];
            }
            try c.writeMap("ALTERNATIVNYJ", "IBM866.map (modified)", items, true);
        }
    }
    for (2..17) |i| {
        if (i == 12) continue;
        const name = try std.fmt.allocPrint(gpa, "8859-{d}", .{i});
        const file = try std.fmt.allocPrint(gpa, "ISO-{s}", .{name});
        try c.writeMap(name, file, (try glibc(c, .{ .name = name, .file = file })).items, true);
    }
    const variants = [_]Glibc{
        .{ .name = "KA-PS", .file = "GEORGIAN-PS" },
        .{ .name = "KA-ACADEMY", .file = "GEORGIAN-ACADEMY" },
        .{ .name = "EBCDICUK", .file = "EBCDIC-UK" },
        .{ .name = "EBCDICUS", .file = "EBCDIC-US" },
        .{ .name = "VSCII", .file = "TCVN5712-1", .select = .vsc1 },
        .{ .name = "VSCII-2", .file = "TCVN5712-1", .select = .vsc2 },
        .{ .name = "CP949-2BYTE", .file = "CP949", .select = .high },
        .{ .name = "GB2312", .select = .cjk },
        .{ .name = "GBK", .select = .high },
        .{ .name = "JISX0201", .file = "JIS_X0201", .select = .ascii },
        .{ .name = "JISX0208", .file = "EUC-JP", .select = .cjk, .compact = false },
        .{ .name = "JISX0212", .file = "EUC-JP", .select = .jis_extra },
        .{ .name = "JISX2131", .file = "EUC-JISX0213", .select = .cjk, .compact = false },
        .{ .name = "JISX2132", .file = "EUC-JISX0213", .select = .jis_extra, .compact = false },
        .{ .name = "KSC5601", .file = "EUC-KR", .select = .cjk },
        .{ .name = "BIG5", .select = .high, .compact = false },
        .{ .name = "BIG5-HKSCS", .select = .big5_hkscs },
        .{ .name = "JOHAB", .select = .high },
        .{ .name = "CNS-1", .file = "EUC-TW", .select = .cjk },
        .{ .name = "CNS-F", .file = "EUC-TW", .select = .cns_extra },
    };
    const jis_extra = try c.read("admin/charsets/mapfiles/JISX213A.map");
    var skip: std.AutoHashMapUnmanaged(u32, void) = .empty;
    var jis_lines = std.mem.tokenizeAny(u8, jis_extra, "\r\n");
    while (jis_lines.next()) |line| {
        if (line[0] == '#') continue;
        var fields = std.mem.tokenizeAny(u8, line, " \t");
        _ = fields.next();
        if (fields.next()) |f| if (hex(f)) |u| {
            try skip.put(gpa, u, {});
        } else |_| {};
    }
    for (variants) |r| {
        var map = try glibc(c, r);
        if (eq(u8, r.name, "VSCII-2")) {
            // Unlike VSCII, this mapping replaces ASCII with a null-origin range.
            var k: usize = 0;
            for (map.items) |m| if (m.code >= 128) {
                map.items[k] = m;
                k += 1;
            };
            map.shrinkRetainingCapacity(k);
            for (0..128) |code| try map.append(gpa, .{ .code = @intCast(code), .scalar = @intCast(code) });
            std.mem.sort(Map, map.items, {}, less);
        }
        if (eq(u8, r.name, "JISX0201")) {
            for (0xa1..0xe0) |code| try map.append(gpa, .{ .code = @intCast(code), .scalar = @intCast(0xff61 + code - 0xa1) });
        }
        if (eq(u8, r.name, "JISX0208") or eq(u8, r.name, "JISX2131")) {
            var k: usize = 0;
            for (map.items) |m| {
                if (eq(u8, r.name, "JISX2131") and skip.contains(m.scalar) and m.code != 0x213d) continue;
                map.items[k] = m;
                if (m.scalar == 0x2015) map.items[k].scalar = 0x2014;
                if (m.scalar == 0x2299 and eq(u8, r.name, "JISX2131")) map.items[k].scalar = 0x29bf;
                k += 1;
            }
            map.shrinkRetainingCapacity(k);
        }
        try c.writeMap(r.name, r.file orelse r.name, map.items, r.compact);
        if (eq(u8, r.name, "BIG5")) {
            var parts: [2]Maps = @splat(.empty);
            for (map.items) |m| {
                const a = m.code >> 8;
                const b = m.code & 255;
                const part: usize = @intFromBool(a >= 201);
                const idx = (a - 161) * 157 + b - @as(u32, if (b < 127) 64 else 98) -
                    @as(u32, if (part == 1) 6280 else 0);
                try parts[part].append(gpa, .{ .code = (idx / 94 + 33) * 256 + idx % 94 + 33, .scalar = m.scalar });
            }
            try c.writeMap("BIG5-1", "BIG5.map", parts[0].items, false);
            try c.writeMap("BIG5-2", "BIG5.map", parts[1].items, false);
        }
    }
    for ('2'..'8') |plane| {
        const name = try std.fmt.allocPrint(gpa, "CNS-{c}", .{@as(u8, @intCast(plane))});
        try c.writeMap(name, "cns2ucsdkw.txt", (try asciiMap(c, "cns2ucsdkw.txt", .cns, @intCast(plane))).items, true);
    }
    try c.writeMap("MIK", "bulgarian-mik.txt", (try asciiMap(c, "bulgarian-mik.txt", .bulgarian, 0)).items, true);
    try c.writeMap("PTCP154", "PTCP154", (try asciiMap(c, "PTCP154", .iana, 0)).items, true);
    try c.writeMap("stdenc", "stdenc.txt", (try asciiMap(c, "stdenc.txt", .adobe, 0)).items, false);
    try c.writeMap("symbol", "symbol.txt", (try asciiMap(c, "symbol.txt", .adobe, 0)).items, false);
    var kuten = try asciiMap(c, "Uni2JIS", .kuten, 0);
    try kuten.appendSlice(gpa, &.{ .{ .code = 0x3442, .scalar = 0x3d4e }, .{ .code = 0x374e, .scalar = 0x25874 }, .{ .code = 0x3764, .scalar = 0x28ef6 }, .{ .code = 0x513d, .scalar = 0x2f80f }, .{ .code = 0x7045, .scalar = 0x9724 } });
    try c.writeMap("JISC6226", "Uni2JIS", kuten.items, false);
    var copies = std.mem.tokenizeScalar(u8, "CP720 CP858 JISX213A MULE-ethiopic MULE-ipa MULE-is13194 MULE-sisheng MULE-tibetan MULE-lviscii MULE-uviscii", ' ');
    while (copies.next()) |name| {
        const input = try std.fmt.allocPrint(gpa, "admin/charsets/mapfiles/{s}.map", .{name});
        try c.save(try std.fmt.allocPrint(gpa, "etc/charsets/{s}.map", .{name}), try c.read(input));
    }
    try japanese(c);
    try gb18030(c);
}
