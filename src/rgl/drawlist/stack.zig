//! A stack of one implicit parameter, with the value it has when nothing is
//! pushed: a bucket's (filter, transform, clip, transparency) and an
//! interface's. A value set with `setNext` is marked for its user to pop
//! after the next thing it applies to.
//!
//! After the stacks `src/draw/draw.mdesk` and `src/ui/ui.mdesk` generate
//! (`DR_StackPushImpl` and the rest in `src/draw/draw.c`; `UI_StackTopImpl`,
//! `UI_StackBottomImpl`, `UI_StackPushImpl`, `UI_StackPopImpl` and
//! `UI_StackSetNextImpl` in `src/ui/ui_core.c`), commit d33d0a49 of
//! EpicGames/raddebugger; MIT, Copyright (c) Epic Games Tools.

const std = @import("std");

const Allocator = std.mem.Allocator;

pub fn Stack(comptime T: type) type {
    return struct {
        const Self = @This();
        pub const Value = T;

        /// What `top` gives when nothing is pushed (the reference's nil node).
        default: T,
        items: std.ArrayList(T) = .empty,
        /// The value at the bottom of what was pushed since `reset`.
        bottom_val: T,
        /// Counts pushes and pops.
        gen: u64 = 0,
        /// The top was set with `setNext`.
        auto_pop: bool = false,

        pub fn init(default: T) Self {
            return .{ .default = default, .bottom_val = default };
        }

        /// Not needed when the values come from an arena.
        pub fn deinit(self: *Self, gpa: Allocator) void {
            self.items.deinit(gpa);
        }

        /// Empties the stack (`UI_InitStacks`).
        pub fn reset(self: *Self) void {
            self.items.clearRetainingCapacity();
            self.bottom_val = self.default;
            self.auto_pop = false;
        }

        pub fn top(self: *const Self) T {
            const n = self.items.items.len;
            return if (n == 0) self.default else self.items.items[n - 1];
        }

        pub fn bottom(self: *const Self) T {
            return self.bottom_val;
        }

        /// Nothing is pushed (the reference's top is its nil node).
        pub fn isEmpty(self: *const Self) bool {
            return self.items.items.len == 0;
        }

        /// The values from the top down, then the default: the reference's
        /// walk from the top node to the nil node.
        pub fn at(self: *const Self, depth: usize) ?T {
            const n = self.items.items.len;
            if (depth < n) return self.items.items[n - 1 - depth];
            if (depth == n) return self.default;
            return null;
        }

        /// Pushes `v` and returns the value it hides.
        pub fn push(self: *Self, gpa: Allocator, v: T) Allocator.Error!T {
            const old = self.top();
            try self.items.append(gpa, v);
            if (self.items.items.len == 1) self.bottom_val = v;
            self.auto_pop = false;
            self.gen += 1;
            return old;
        }

        /// Pops and returns the top value; with nothing pushed, returns the
        /// default and changes nothing, as the reference's interface does.
        pub fn pop(self: *Self) T {
            const v = self.items.pop() orelse return self.default;
            self.auto_pop = false;
            self.gen += 1;
            return v;
        }

        /// Pushes `v` for the next thing only and returns the value it hides.
        pub fn setNext(self: *Self, gpa: Allocator, v: T) Allocator.Error!T {
            const old = self.top();
            try self.items.append(gpa, v);
            self.auto_pop = true;
            self.gen += 1;
            return old;
        }
    };
}
