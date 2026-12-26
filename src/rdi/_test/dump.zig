//! Tests of the RDI text dump.

const std = @import("std");
const parse_ = @import("../parse.zig");
const dump_ = @import("../dump.zig");
const local = @import("../local.zig");
const format = @import("../format.zig");
const sample = @import("sample.zig");

const testing = std.testing;
const gpa = testing.allocator;

fn dumpSample(flags: u32) ![]u8 {
    const data = try sample.bytes(gpa);
    defer gpa.free(data);
    const p = try parse_.parse(data);
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    try dump_.dump(gpa, &out.writer, &p, flags);
    return out.toOwnedSlice();
}

test "rdi: dump of top-level info, file paths, scopes and name maps" {
    const text = try dumpSample(dump_.Subset.top_level_info.flag() | dump_.Subset.file_paths.flag() |
        dump_.Subset.scopes.flag() | dump_.Subset.name_maps.flag());
    defer gpa.free(text);
    // a scope's closing line ends in a space, kept out of the source here
    try testing.expectEqual(@as(usize, 3), std.mem.count(u8, text, "] \n"));
    const trimmed = try std.mem.replaceOwned(u8, gpa, text, "] \n", "]\n");
    defer gpa.free(trimmed);
    // as the reference, a root path node's brace is left open
    try testing.expectEqualStrings(
        \\////////////////////////////////
        \\//~ TOP LEVEL INFO
        \\
        \\top_level_info:
        \\{
        \\  arch:          X64
        \\  exe_name:      'test.exe'
        \\  voff_max:      0x003000
        \\  producer_name: 'clang'
        \\  guid:          03020100-0504-0706-0809-0A0B0C0D0E0F
        \\}
        \\
        \\////////////////////////////////
        \\//~ FILE PATHS
        \\
        \\file_paths:
        \\{
        \\  'c:': // file_path_node[1]
        \\  {
        \\    'src': // file_path_node[2]
        \\    {
        \\      'a.c': source_file: 1 // file_path_node[3]
        \\    }
        \\  }
        \\}
        \\
        \\////////////////////////////////
        \\//~ SCOPES
        \\
        \\scopes:
        \\{
        \\  // scope[1]
        \\  {
        \\    proc_idx: 1 // main
        \\    first_child_scope_idx: 2
        \\    next_sibling_scope_idx: 0
        \\    voff_ranges: [0x1000, 0x1100)
        \\    locals:
        \\    {
        \\    }
        \\    // scope[2]
        \\    {
        \\      proc_idx: 1 // main
        \\      first_child_scope_idx: 0
        \\      next_sibling_scope_idx: 0
        \\      voff_ranges: [0x1010, 0x1020)
        \\      locals:
        \\      {
        \\        'x': {type_idx: 1} // local_variable #1
        \\      }
        \\    } // scope[/2]
        \\  } // scope[/1]
        \\  // scope[3]
        \\  {
        \\    proc_idx: 2 // helper
        \\    first_child_scope_idx: 0
        \\    next_sibling_scope_idx: 0
        \\    voff_ranges: [0x1100, 0x1200)
        \\    locals:
        \\    {
        \\    }
        \\  } // scope[/3]
        \\}
        \\
        \\////////////////////////////////
        \\//~ NAME MAPS
        \\
        \\name_maps:
        \\{
        \\  // name_map[0] (NULL)
        \\  {
        \\  }
        \\
        \\  // name_map[1] (GlobalVariables)
        \\  {
        \\  }
        \\
        \\  // name_map[2] (ThreadVariables)
        \\  {
        \\  }
        \\
        \\  // name_map[3] (Constants)
        \\  {
        \\  }
        \\
        \\  // name_map[4] (Procedures)
        \\  {
        \\    0:
        \\    {
        \\      "main": 1
        \\      "helper": 2
        \\    }
        \\  }
        \\
        \\  // name_map[5] (Types)
        \\  {
        \\  }
        \\
        \\  // name_map[6] (LinkNameProcedures)
        \\  {
        \\  }
        \\
        \\  // name_map[7] (NormalSourcePaths)
        \\  {
        \\    0:
        \\    {
        \\      "c:/src/a.c": 1
        \\    }
        \\  }
        \\}
        \\
        \\
    , trimmed);
}

test "rdi: dump of binary sections, types and locals" {
    const text = try dumpSample(dump_.Subset.binary_sections.flag() | dump_.Subset.type_nodes.flag() | dump_.Subset.local_variables.flag());
    defer gpa.free(text);
    const expect = [_][]const u8{
        "  {  '.text'                          `Read|Execute`   0x1000       0x2000       0x400        0x1400        } // binary_section[1]\n",
        "  // type[2]\n  {\n    kind: Function\n    byte_size: 0\n    constructed__params: [1] // idx_run[0]\n    return_type: 1\n  }\n",
        "    name: 'ns::Point'\n    user_defined__direct_type: 0\n    user_defined__udt: 1\n",
        "  'x': // local_variables[1]\n  {\n    type_idx: 1\n    location:\n    {\n      kind: AddrRegPlusOff\n      range: *always*\n      reg: rsp\n      reg_off: -16 (0xfff0)\n    }\n  }\n",
    };
    for (expect) |e| {
        if (std.mem.find(u8, text, e) == null) {
            std.debug.print("missing from the dump:\n{s}\n", .{e});
            return error.TestUnexpectedResult;
        }
    }
    // the reference dumps local variables twice
    try testing.expectEqual(@as(usize, 2), std.mem.count(u8, text, "//~ LOCAL VARIABLES\n"));
    try testing.expectEqual(@as(?usize, null), std.mem.find(u8, text, "//~ PROCEDURES"));
}

test "rdi: dump of no subsets is empty" {
    const text = try dumpSample(0);
    defer gpa.free(text);
    try testing.expectEqualStrings("", text);
}

test "rdi: bytecode as text" {
    var buf: [256]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    // ModuleOff(0x40), ConstU8(3), Add(U), Stop
    try local.writeBytecode(&w, .x64, &.{ 0x07, 0x40, 0x00, 0x00, 0x00, 0x0b, 0x03, 0x15, 0x01, 0x00, 0x00, 0x0b, 0x09 });
    try testing.expectEqualStrings("RDI_EvalOp_ModuleOff(64), RDI_EvalOp_ConstU8(3), RDI_EvalOp_Add(U)", w.buffered());

    w = .fixed(&buf);
    try local.writeBytecode(&w, .x64, &.{ 0x0b, 0x03, 0x07, 0x01 });
    try testing.expectEqualStrings("RDI_EvalOp_ConstU8(3), (ERROR: not enough bytes to read immediate)", w.buffered());

    w = .fixed(&buf);
    try local.writeFlags(&w, 0, format.BinarySectionFlags.names);
    try testing.expectEqualStrings("None", w.buffered());
}
