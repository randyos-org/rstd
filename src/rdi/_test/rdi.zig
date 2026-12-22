//! Tests of the RDI reader on a file written byte by byte.

const std = @import("std");
const format = @import("../format.zig");
const location = @import("../location.zig");
const regs = @import("../regs.zig");
const parse_ = @import("../parse.zig");
const local = @import("../local.zig");
const File = @import("file.zig").File;
const sample = @import("sample.zig");

const testing = std.testing;
const gpa = testing.allocator;

test {
    _ = @import("dump.zig");
    _ = @import("compress.zig");
}

test "rdi: parse refuses what is not an RDI file" {
    try testing.expectError(error.WrongMagic, parse_.parse(""));
    try testing.expectError(error.WrongMagic, parse_.parse("not an rdi file at all, no"));

    const data = try sample.bytes(gpa);
    defer gpa.free(data);
    data[0] ^= 1;
    try testing.expectError(error.WrongMagic, parse_.parse(data));
    data[0] ^= 1;
    _ = try parse_.parse(data);

    var f: File = .{ .version = format.encoding_version - 1 };
    defer f.deinit(gpa);
    const old = try f.bytes(gpa);
    defer gpa.free(old);
    try testing.expectError(error.UnknownVersion, parse_.parse(old));

    // a section table running past the end
    try testing.expectError(error.SectionPastEnd, parse_.parse(data[0 .. @sizeOf(format.Header) + 40]));
    const huge = try gpa.dupe(u8, data);
    defer gpa.free(huge);
    std.mem.writeInt(u32, huge[16..20], std.math.maxInt(u32), .little);
    try testing.expectError(error.SectionPastEnd, parse_.parse(huge));
}

test "rdi: a section past the end reads as nil, not a crash" {
    const data = try sample.bytes(gpa);
    defer gpa.free(data);
    // the scopes section's offset, moved past the end of the file
    const at = @sizeOf(format.Header) + @backingInt(format.SectionKind.scopes) * @sizeOf(format.Section) + 8;
    std.mem.writeInt(u64, data[at..][0..8], data.len + 100, .little);
    const p = try parse_.parse(data);
    try testing.expectEqual(@as(u64, 1), p.table(.scopes).len);
    try testing.expectEqualStrings("", p.nameFromProcedure(p.procedureFromVoff(0x1015)));
    try testing.expectError(error.SectionPastEnd, p.decompressAlloc(gpa));
}

test "rdi: address to unit, procedure and scope" {
    const data = try sample.bytes(gpa);
    defer gpa.free(data);
    const p = try parse_.parse(data);

    const unit = p.unitFromVoff(0x1050);
    try testing.expectEqualStrings("unit_a", p.stringFromIdx(unit.unit_name_string_idx));
    try testing.expectEqual(format.Language.c, unit.language);
    try testing.expectEqual(@as(u32, 0), p.unitFromVoff(0x1200).unit_name_string_idx);
    try testing.expectEqual(@as(u32, 0), p.unitFromVoff(0xfff).unit_name_string_idx);

    try testing.expectEqualStrings("main", p.nameFromProcedure(p.procedureFromVoff(0x1000)));
    try testing.expectEqualStrings("main", p.nameFromProcedure(p.procedureFromVoff(0x1015)));
    try testing.expectEqualStrings("main", p.nameFromProcedure(p.procedureFromVoff(0x10ff)));
    try testing.expectEqualStrings("helper", p.nameFromProcedure(p.procedureFromVoff(0x1150)));
    try testing.expectEqualStrings("", p.nameFromProcedure(p.procedureFromVoff(0x1200)));

    // the inner scope holds the local; its parent is the procedure's root
    try testing.expectEqual(@as(u64, 2), p.scopeIdxFromVoff(0x1015));
    const inner = p.scopeFromVoff(0x1015);
    try testing.expectEqual(@as(u32, 1), inner.local_count);
    try testing.expectEqual(@as(u64, 0x1010), p.firstVoffFromScope(inner));
    try testing.expectEqual(@as(u64, 0x1020), p.oplVoffFromScope(inner));
    const outer = p.parentFromScope(inner);
    try testing.expectEqual(@as(u32, 2), outer.first_child_scope_idx);
    try testing.expectEqual(@as(u64, 1), p.scopeIdxFromVoff(0x1030));

    const x = p.element(.local_variables, inner.local_first);
    try testing.expectEqualStrings("x", p.stringFromIdx(x.name_string_idx));
    try testing.expectEqual(location.LocationKind.addr_reg_plus_off, location.kind(x.location));
    try testing.expectEqual(@backingInt(regs.RegCodeX64.rsp), location.regCode(x.location));
    try testing.expectEqual(@as(i64, -16), location.regOff(x.location));

    const counter = p.globalVariableFromVoff(0x2000);
    try testing.expectEqualStrings("counter", p.stringFromIdx(counter.name_string_idx));
    try testing.expectEqual(@as(u64, 0x2000), location.voff(counter.location));
    try testing.expectEqual(@as(u32, 0), p.globalVariableFromVoff(0x2004).name_string_idx);
}

test "rdi: name to procedure and source file" {
    const data = try sample.bytes(gpa);
    defer gpa.free(data);
    const p = try parse_.parse(data);

    const helper = p.procedureFromName("helper");
    try testing.expectEqualStrings("helper", p.nameFromProcedure(helper));
    try testing.expectEqual(@as(u64, 0x1100), p.firstVoffFromProcedure(helper));
    try testing.expectEqual(@as(u64, 0x1200), p.oplVoffFromProcedure(helper));
    const main = p.procedureFromName("main");
    try testing.expectEqual(@as(u64, 0x1000), p.firstVoffFromProcedure(main));
    try testing.expectEqual(@as(u32, 0), p.procedureFromName("nope").name_string_idx);
    try testing.expectEqual(@as(u32, 0), p.procedureFromName("").name_string_idx);

    const file = p.sourceFileFromNormalPath("c:/src/a.c");
    try testing.expectEqual(@as(u32, 1), file.source_line_map_idx);
    try testing.expectEqualStrings("c:/src/a.c", p.normalPathFromSourceFile(file));
    const node = p.filePathNodeFromSourceFile(file);
    try testing.expectEqualStrings("a.c", p.nameFromFilePathNode(node));
    try testing.expectEqualStrings("src", p.nameFromFilePathNode(p.parentFromFilePathNode(node)));
    try testing.expectEqual(@as(u32, 0), p.sourceFileIdxFromNormalPath("c:/src/b.c"));
}

test "rdi: line to address and back" {
    const data = try sample.bytes(gpa);
    defer gpa.free(data);
    const p = try parse_.parse(data);

    try testing.expectEqual(@as(u32, 10), p.lineFromVoff(0x1005).line_num);
    const line = p.lineFromVoff(0x1012);
    try testing.expectEqual(@as(u32, 11), line.line_num);
    const file = p.sourceFileFromLine(line);
    try testing.expectEqualStrings("c:/src/a.c", p.normalPathFromSourceFile(file));
    // as in the reference, the last line's range is not searched
    try testing.expectEqual(@as(u32, 0), p.lineFromVoff(0x1050).line_num);

    try testing.expectEqual(@as(u64, 0x1010), p.firstVoffFromSourceFileLineNum(file, 11));
    try testing.expectEqual(@as(u64, 0x1000), p.firstVoffFromSourceFileLineNum(file, 10));
    // a line with no code goes to the next that has some
    try testing.expectEqual(@as(u64, 0x1020), p.firstVoffFromSourceFileLineNum(file, 12));
    // as in the reference, past the last line is the last line, before the first the first
    try testing.expectEqual(@as(u64, 0x1020), p.firstVoffFromSourceFileLineNum(file, 21));
    try testing.expectEqual(@as(u64, 0x1000), p.firstVoffFromSourceFileLineNum(file, 5));
}

test "rdi: paths and qualified names" {
    const data = try sample.bytes(gpa);
    defer gpa.free(data);
    const p = try parse_.parse(data);

    const path = try local.pathFromPathNodeIdx(gpa, &p, 3);
    defer gpa.free(path);
    try testing.expectEqualStrings("c:/src/a.c", path);

    const main = try local.fullyQualifiedSymbol(gpa, &p, p.procedureFromName("main"));
    defer gpa.free(main);
    try testing.expectEqualStrings("ns::main", main);
    const point = try local.fullyQualifiedUdt(gpa, &p, p.element(.udts, 1));
    defer gpa.free(point);
    try testing.expectEqualStrings("ns::Point", point);
}

test "rdi: a container cycle ends the qualified name" {
    var f: File = .{};
    defer f.deinit(gpa);
    try sample.fill(gpa, &f);
    f.sections[@backingInt(format.SectionKind.namespaces)].data.clearRetainingCapacity();
    try f.put(gpa, .namespaces, &.{ .{}, .{ .name_string_idx = sample.str("ns"), .container_flags = format.ContainerKind.namespace, .container_idx = 1 } });
    const data = try f.bytes(gpa);
    defer gpa.free(data);
    const p = try parse_.parse(data);
    const name = try local.fullyQualifiedSymbol(gpa, &p, p.procedureFromName("main"));
    defer gpa.free(name);
    try testing.expectEqualStrings("ns::main", name);
}
