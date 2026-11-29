const std = @import("std");
const Allocator = std.mem.Allocator;

/// Generic type that can satisy any YAML value.
pub const Value = union(enum) {
    null,
    bool: bool,
    int: i64,
    float: f64,
    string: []const u8,
    sequence: Sequence,
    mapping: Mapping,

    /// Collection of YAML values is a list
    pub const Sequence = std.ArrayList(Value);
    /// A YAML dictionary. Keys are any `Value`, compared structurally, and keep their insertion order.
    pub const Mapping = struct {
        allocator: Allocator,
        entries: Entries = .empty,

        pub const Entries = std.ArrayHashMapUnmanaged(Value, Value, KeyContext, true);

        const KeyContext = struct {
            pub fn hash(_: KeyContext, key: Value) u32 {
                return @truncate(key.hash());
            }

            pub fn eql(_: KeyContext, a: Value, b: Value, _: usize) bool {
                return a.eql(b);
            }
        };

        pub fn init(allocator: Allocator) Mapping {
            return .{ .allocator = allocator };
        }

        /// Frees the table only; `Value.deinit` frees the keys and values too.
        pub fn deinit(self: *Mapping) void {
            self.entries.deinit(self.allocator);
        }

        /// Adds or replaces the entry for `key`, a `Value` or an allocated string. The mapping takes
        /// ownership of both; replacing keeps the stored key and frees neither the given key nor the old value.
        pub fn put(self: *Mapping, key: anytype, value: Value) !void {
            try self.entries.put(self.allocator, toKey(key), value);
        }

        /// Looks up `key`, a `Value` or a string.
        pub fn get(self: Mapping, key: anytype) ?Value {
            return self.entries.get(toKey(key));
        }

        pub fn getPtr(self: Mapping, key: anytype) ?*Value {
            return self.entries.getPtr(toKey(key));
        }

        pub fn contains(self: Mapping, key: anytype) bool {
            return self.entries.contains(toKey(key));
        }

        pub fn count(self: Mapping) usize {
            return self.entries.count();
        }

        /// The keys in insertion order, index-aligned with `values`.
        pub fn keys(self: Mapping) []Value {
            return self.entries.keys();
        }

        pub fn values(self: Mapping) []Value {
            return self.entries.values();
        }

        pub fn iterator(self: *const Mapping) Entries.Iterator {
            return self.entries.iterator();
        }

        pub fn ensureTotalCapacity(self: *Mapping, n: usize) !void {
            try self.entries.ensureTotalCapacity(self.allocator, n);
        }

        // Strings are the usual key, so they need no wrapping.
        fn toKey(key: anytype) Value {
            return switch (@typeInfo(@TypeOf(key))) {
                .pointer => .{ .string = key },
                else => key,
            };
        }
    };

    pub fn deinit(self: *Value, allocator: Allocator) void {
        switch (self.*) {
            .sequence => |*seq| {
                for (seq.items) |*item| {
                    item.deinit(allocator);
                }
                seq.deinit(allocator);
            },
            .mapping => |*map| {
                for (map.keys(), map.values()) |*key, *value| {
                    key.deinit(allocator);
                    value.deinit(allocator);
                }
                map.deinit();
            },
            .string => |s| allocator.free(s),
            else => {},
        }
    }

    // Helper methods for type checking and conversion
    pub fn asBool(self: Value) ?bool {
        return switch (self) {
            .bool => |b| b,
            else => null,
        };
    }

    pub fn asInt(self: Value) ?i64 {
        return switch (self) {
            .int => |i| i,
            else => null,
        };
    }

    pub fn asFloat(self: Value) ?f64 {
        return switch (self) {
            .float => |f| f,
            .int => |i| @floatFromInt(i),
            else => null,
        };
    }

    pub fn asString(self: Value) ?[]const u8 {
        return switch (self) {
            .string => |s| s,
            else => null,
        };
    }

    pub fn asSequence(self: *Value) ?*Sequence {
        return switch (self.*) {
            .sequence => |*seq| seq,
            else => null,
        };
    }

    pub fn asMapping(self: *Value) ?*Mapping {
        return switch (self.*) {
            .mapping => |*map| map,
            else => null,
        };
    }

    // Check if value is null
    pub fn isNull(self: Value) bool {
        return self == .null;
    }

    /// Structural equality, the way YAML compares mapping keys: mappings match whatever their entry order.
    pub fn eql(a: Value, b: Value) bool {
        if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
        return switch (a) {
            .null => true,
            .bool => |x| x == b.bool,
            .int => |x| x == b.int,
            // Bit equality keeps a NaN key findable.
            .float => |x| @as(u64, @bitCast(x)) == @as(u64, @bitCast(b.float)),
            .string => |x| std.mem.eql(u8, x, b.string),
            .sequence => |x| {
                if (x.items.len != b.sequence.items.len) return false;
                for (x.items, b.sequence.items) |p, q| {
                    if (!p.eql(q)) return false;
                }
                return true;
            },
            .mapping => |x| {
                if (x.count() != b.mapping.count()) return false;
                for (x.keys(), x.values()) |key, value| {
                    const other = b.mapping.get(key) orelse return false;
                    if (!value.eql(other)) return false;
                }
                return true;
            },
        };
    }

    /// A hash consistent with `eql`.
    pub fn hash(self: Value) u64 {
        var h = std.hash.Wyhash.init(@intFromEnum(std.meta.activeTag(self)));
        switch (self) {
            .null => {},
            .bool => |x| h.update(&.{@intFromBool(x)}),
            .int => |x| h.update(std.mem.asBytes(&x)),
            .float => |x| h.update(std.mem.asBytes(&x)),
            .string => |x| h.update(x),
            .sequence => |x| for (x.items) |item| {
                const item_hash = item.hash();
                h.update(std.mem.asBytes(&item_hash));
            },
            .mapping => |x| {
                // A sum of entry hashes ignores entry order, as `eql` does.
                var sum: u64 = 0;
                for (x.keys(), x.values()) |key, value| {
                    const entry = [2]u64{ key.hash(), value.hash() };
                    sum +%= std.hash.Wyhash.hash(0, std.mem.asBytes(&entry));
                }
                h.update(std.mem.asBytes(&sum));
            },
        }
        return h.final();
    }

    // Create convenience constructors
    pub fn fromBool(b: bool) Value {
        return .{ .bool = b };
    }

    pub fn fromInt(i: i64) Value {
        return .{ .int = i };
    }

    pub fn fromFloat(f: f64) Value {
        return .{ .float = f };
    }

    pub fn fromString(allocator: Allocator, s: []const u8) !Value {
        const owned = try allocator.dupe(u8, s);
        return .{ .string = owned };
    }

    pub fn initSequence(allocator: Allocator) Value {
        _ = allocator;
        return .{ .sequence = Sequence.empty };
    }

    pub fn initMapping(allocator: Allocator) Value {
        return .{ .mapping = Mapping.init(allocator) };
    }

    /// Deep copy a Value, recursively copying all nested structures
    pub fn deepCopy(self: Value, allocator: Allocator) !Value {
        return switch (self) {
            .null => .{ .null = {} },
            .bool => |b| .{ .bool = b },
            .int => |i| .{ .int = i },
            .float => |f| .{ .float = f },
            .string => |s| .{ .string = try allocator.dupe(u8, s) },
            .sequence => |seq| {
                var new_seq = Sequence.empty;
                try new_seq.ensureTotalCapacity(allocator, seq.items.len);
                for (seq.items) |item| {
                    try new_seq.append(allocator, try item.deepCopy(allocator));
                }
                return .{ .sequence = new_seq };
            },
            .mapping => |map| {
                var new_map = Mapping.init(allocator);
                try new_map.ensureTotalCapacity(map.count());
                for (map.keys(), map.values()) |key, value| {
                    try new_map.put(try key.deepCopy(allocator), try value.deepCopy(allocator));
                }
                return .{ .mapping = new_map };
            },
        };
    }

    // Format for debugging
    pub fn format(self: Value, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        switch (self) {
            .null => try writer.writeAll("null"),
            .bool => |b| try writer.print("{}", .{b}),
            .int => |i| try writer.print("{d}", .{i}),
            .float => |f| try writer.print("{d}", .{f}),
            .string => |s| try writer.print("\"{s}\"", .{s}),
            .sequence => |seq| {
                try writer.writeAll("[");
                for (seq.items, 0..) |item, i| {
                    if (i > 0) try writer.writeAll(", ");
                    try item.format(writer);
                }
                try writer.writeAll("]");
            },
            .mapping => |map| {
                try writer.writeAll("{");
                for (map.keys(), map.values(), 0..) |key, value, i| {
                    if (i > 0) try writer.writeAll(", ");
                    try key.format(writer);
                    try writer.writeAll(": ");
                    try value.format(writer);
                }
                try writer.writeAll("}");
            },
        }
    }
};

test "value creation and cleanup" {
    const testing = std.testing;

    var val = Value{ .int = 42 };
    try testing.expectEqual(@as(i64, 42), val.asInt().?);
    val.deinit(testing.allocator);
}

test "value string ownership" {
    const testing = std.testing;

    var val = try Value.fromString(testing.allocator, "hello");
    try testing.expectEqualStrings("hello", val.asString().?);
    val.deinit(testing.allocator);
}

test "value sequence" {
    const testing = std.testing;

    var val = Value.initSequence(testing.allocator);
    var seq = val.asSequence().?;

    try seq.append(testing.allocator, Value.fromInt(1));
    try seq.append(testing.allocator, Value.fromInt(2));
    try seq.append(testing.allocator, Value.fromInt(3));

    try testing.expectEqual(@as(usize, 3), seq.items.len);
    try testing.expectEqual(@as(i64, 1), seq.items[0].asInt().?);
    try testing.expectEqual(@as(i64, 2), seq.items[1].asInt().?);
    try testing.expectEqual(@as(i64, 3), seq.items[2].asInt().?);

    val.deinit(testing.allocator);
}

test "value mapping" {
    const testing = std.testing;

    var val = Value.initMapping(testing.allocator);
    var map = val.asMapping().?;

    const key1 = try testing.allocator.dupe(u8, "key1");
    try map.put(key1, Value.fromInt(100));

    const key2 = try testing.allocator.dupe(u8, "key2");
    try map.put(key2, Value.fromBool(true));

    try testing.expectEqual(@as(usize, 2), map.count());
    try testing.expectEqual(@as(i64, 100), map.get("key1").?.asInt().?);
    try testing.expectEqual(true, map.get("key2").?.asBool().?);

    val.deinit(testing.allocator);
}

test "value nested structures" {
    const testing = std.testing;

    var root = Value.initMapping(testing.allocator);
    var root_map = root.asMapping().?;

    // Create nested sequence
    var inner_seq = Value.initSequence(testing.allocator);
    var seq = inner_seq.asSequence().?;
    try seq.append(testing.allocator, Value.fromInt(1));
    try seq.append(testing.allocator, Value.fromInt(2));

    const key = try testing.allocator.dupe(u8, "numbers");
    try root_map.put(key, inner_seq);

    try testing.expectEqual(@as(usize, 1), root_map.count());
    var retrieved = root_map.getPtr("numbers").?;
    const retrieved_seq = retrieved.asSequence();
    try testing.expect(retrieved_seq != null);
    try testing.expectEqual(@as(usize, 2), retrieved_seq.?.items.len);

    root.deinit(testing.allocator);
}

test "value type conversions" {
    const testing = std.testing;

    // Int to float conversion
    var int_val = Value.fromInt(42);
    try testing.expectEqual(@as(f64, 42.0), int_val.asFloat().?);

    // Bool checks
    var bool_val = Value.fromBool(true);
    try testing.expectEqual(true, bool_val.asBool().?);
    try testing.expectEqual(null, bool_val.asInt());

    // Null checks
    var null_val = Value{ .null = {} };
    try testing.expect(null_val.isNull());
    try testing.expectEqual(null, null_val.asString());
}
