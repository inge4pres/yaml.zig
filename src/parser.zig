const std = @import("std");
const Allocator = std.mem.Allocator;
const Scanner = @import("scanner.zig").Scanner;
const Token = @import("scanner.zig").Token;
const Value = @import("value.zig").Value;
const schema = @import("schema.zig");

pub const ParseError = error{
    UnexpectedToken,
    UnexpectedEndOfStream,
    UnknownAlias,
    InvalidSyntax,
    OutOfMemory,
    InvalidBool,
    InvalidInt,
    InvalidFloat,
    InvalidTag,
};

pub const Parsed = struct {
    value: Value,
    arena: *std.heap.ArenaAllocator,

    pub fn deinit(self: *Parsed) void {
        const allocator = self.arena.child_allocator;
        self.value.deinit(self.arena.allocator());
        self.arena.deinit();
        allocator.destroy(self.arena);
    }
};

pub const Parser = struct {
    scanner: Scanner,
    allocator: Allocator,
    anchors: std.StringHashMap(Value),
    peeked: ?Lookahead,
    // Where the token nextToken returned last starts.
    pos: Position,

    const Position = struct { line: usize, column: usize, after_tab: bool = false };
    const Lookahead = struct { token: Token, pos: Position };
    const Properties = struct {
        anchor: ?[]const u8 = null,
        tag: ?[]const u8 = null,
        // An anchor on an earlier line than `anchor`, which only a mapping whose first key takes `anchor` can hold.
        outer_anchor: ?[]const u8 = null,
        // Where the properties on the last line holding any start.
        line_start: ?Position = null,
    };
    const Pair = struct { key: Value, value: Value };

    pub fn init(allocator: Allocator, input: []const u8) !Parser {
        return Parser{
            .scanner = try Scanner.init(allocator, input),
            .allocator = allocator,
            .anchors = std.StringHashMap(Value).init(allocator),
            .peeked = null,
            .pos = .{ .line = 1, .column = 0 },
        };
    }

    pub fn deinit(self: *Parser) void {
        self.scanner.deinit();
        self.anchors.deinit();
    }

    fn scannedPos(self: *Parser) Position {
        return .{
            .line = self.scanner.token_line,
            .column = self.scanner.token_column,
            .after_tab = self.scanner.token_after_tab,
        };
    }

    fn nextToken(self: *Parser) !?Token {
        if (self.peeked) |p| {
            self.peeked = null;
            self.pos = p.pos;
            return p.token;
        }
        const token = try self.scanner.next();
        self.pos = self.scannedPos();
        return token;
    }

    fn peekToken(self: *Parser) !?Token {
        if (self.peeked == null) {
            const token = try self.scanner.next() orelse return null;
            self.peeked = .{ .token = token, .pos = self.scannedPos() };
        }
        return self.peeked.?.token;
    }

    /// Puts back the token nextToken returned last; the buffer holds a single token.
    fn pushBack(self: *Parser, token: Token) void {
        self.peeked = .{ .token = token, .pos = self.pos };
    }

    fn peekIsAt(self: *Parser, tag: std.meta.Tag(Token), column: usize) !bool {
        const next = try self.peekToken() orelse return false;
        return std.meta.activeTag(next) == tag and self.peeked.?.pos.column == column;
    }

    pub fn parseDocument(self: *Parser) !Value {
        // An alias cannot refer to a node in an earlier document.
        self.anchors.clearRetainingCapacity();
        const token = try self.nextToken() orelse return .{ .null = {} };
        if (token != .document_start) self.pushBack(token);
        const root = try self.parseBlockNode(null, false, token != .document_start);
        // Anything else before the next document marker is content the root node could not hold.
        switch (try self.peekToken() orelse return root) {
            .stream_end, .document_start, .document_end => return root,
            else => return ParseError.UnexpectedToken,
        }
    }

    /// Consumes the `...` markers after a document; false at the end of the stream.
    fn skipDocumentEnds(self: *Parser) !bool {
        while (true) {
            const token = try self.nextToken() orelse return false;
            switch (token) {
                .stream_end => return false,
                .document_end => {},
                else => {
                    self.pushBack(token);
                    return true;
                },
            }
        }
    }

    /// Parses the block node owned by the indicator or key at column `parent` (null at the document
    /// root). The node is empty when the next token belongs to an enclosing collection. A mapping
    /// value may be a sequence at its key's own column (`seq_at_parent`). Only an indicator lets a block
    /// collection start on its own line (`inline_collection`), unlike an implicit key or `---`.
    fn parseBlockNode(self: *Parser, parent: ?usize, seq_at_parent: bool, inline_collection: bool) ParseError!Value {
        const owner_line = self.pos.line;
        // Properties at or left of the owner on a later line belong to an enclosing collection.
        if (parent) |p| if (try self.peekToken()) |next| {
            const at = self.peeked.?.pos;
            if ((next == .anchor or next == .tag) and at.line != owner_line and at.column <= p) return .{ .null = {} };
        };
        const first = try self.nextToken() orelse return .{ .null = {} };
        const start = self.pos;
        var props: Properties = .{};
        const token = try self.readProperties(first, &props, parent);

        if (self.endsBlockNode(token, parent, seq_at_parent)) {
            self.pushBack(token);
            return self.finishNode(props.anchor, try schema.resolveScalar(self.allocator, "", props.tag));
        }

        const key_line = self.pos.line;
        const starts_mapping = switch (token) {
            .key, .value => true,
            .scalar, .alias => try self.valueFollowsOnLine(key_line),
            else => false,
        };
        // Properties on the first key's line belong to that key, earlier ones to the mapping.
        const key_start = props.line_start orelse start;
        const on_key_line = key_start.line == key_line;
        if (props.outer_anchor != null and !on_key_line) return ParseError.InvalidSyntax;

        // Block collections are indented by spaces only, also when compact on their indicator's line.
        if ((starts_mapping or token == .block_entry) and parent != null and start.after_tab) {
            return ParseError.InvalidSyntax;
        }
        if ((starts_mapping or token == .block_entry) and !inline_collection and key_line == owner_line) {
            return ParseError.InvalidSyntax;
        }
        // Properties cannot precede a '-' on its line.
        if (token == .block_entry and first != .block_entry and start.line == key_line) return ParseError.InvalidSyntax;
        if (token == .block_entry) return self.finishNode(props.anchor, try self.parseBlockSequence(self.pos.column));

        const key_props: Properties = if (on_key_line) props else .{};
        const mapping_anchor = props.outer_anchor orelse if (on_key_line) null else props.anchor;
        const column = if (on_key_line) key_start.column else self.pos.column;

        if (starts_mapping) {
            const key = try self.parseBlockKey(column, token, key_props);
            return self.finishNode(mapping_anchor, try self.parseBlockMapping(column, key, token == .key, key_line));
        }
        // Any node but a mapping takes a single anchor.
        const single_anchor = props.outer_anchor == null;
        if (token == .scalar) {
            if (!single_anchor) return ParseError.InvalidSyntax;
            return self.finishNode(props.anchor, try self.parseScalar(token.scalar, props.tag));
        }

        // A flow collection is a key when a ':' follows it on its line.
        const node = try self.parseValue(token);
        if (!try self.valueFollowsOnLine(key_line)) {
            if (!single_anchor) return ParseError.InvalidSyntax;
            return self.finishNode(props.anchor, node);
        }
        if (!inline_collection and key_line == owner_line) return ParseError.InvalidSyntax;
        const key = try self.finishNode(key_props.anchor, node);
        return self.finishNode(mapping_anchor, try self.parseBlockMapping(column, key, false, key_line));
    }

    /// Consumes the anchor and tag in front of a node and returns the token after them. Properties on
    /// later lines stay right of the owner's column `bound`.
    /// shortcut: `key: &a` followed by `&b key2: v` at the key's column fails instead of giving `key` an empty value; push back two tokens to support it.
    fn readProperties(self: *Parser, first: Token, props: *Properties, bound: ?usize) !Token {
        var token = first;
        var line: usize = undefined;
        while (true) {
            if ((token == .anchor or token == .tag) and (props.line_start == null or self.pos.line != line)) props.line_start = self.pos;
            switch (token) {
                .anchor => |a| {
                    if (props.anchor) |prev| {
                        if (self.pos.line == line or props.outer_anchor != null) return ParseError.InvalidSyntax;
                        props.outer_anchor = prev;
                    }
                    props.anchor = a;
                },
                .tag => |t| props.tag = t,
                // An alias is a reference, which takes no properties of its own; earlier lines' go to a mapping.
                .alias => if ((props.anchor != null or props.tag != null) and self.pos.line == line) return ParseError.InvalidSyntax else return token,
                else => return token,
            }
            line = self.pos.line;
            token = try self.nextToken() orelse return ParseError.UnexpectedEndOfStream;
            if (bound) |b| if ((token == .anchor or token == .tag) and self.pos.line != line and self.pos.column <= b) {
                return ParseError.InvalidSyntax;
            };
        }
    }

    /// Whether `token` cannot start the node owned by column `parent`: the document is over, or the
    /// token sits at or left of that column and so belongs to an enclosing collection.
    fn endsBlockNode(self: *Parser, token: Token, parent: ?usize, seq_at_parent: bool) bool {
        switch (token) {
            .stream_end, .document_start, .document_end => return true,
            else => {},
        }
        const p = parent orelse return false;
        if (token == .block_entry and seq_at_parent) return self.pos.column < p;
        return self.pos.column <= p;
    }

    /// An implicit key has its ':' on its own line.
    fn valueFollowsOnLine(self: *Parser, line: usize) !bool {
        const next = try self.peekToken() orelse return false;
        return next == .value and self.peeked.?.pos.line == line;
    }

    fn finishNode(self: *Parser, anchor: ?[]const u8, value: Value) !Value {
        if (anchor) |a| try self.anchors.put(try self.allocator.dupe(u8, a), value);
        return value;
    }

    fn parseBlockSequence(self: *Parser, column: usize) !Value {
        var val = Value.initSequence(self.allocator);
        const seq = val.asSequence().?;
        while (true) {
            try seq.append(self.allocator, try self.parseBlockNode(column, false, true));
            if (!try self.peekIsAt(.block_entry, column)) break;
            _ = try self.nextToken();
        }
        return val;
    }

    /// Parses the block mapping at `column` whose first key, starting on `first_key_line`, is parsed.
    /// Later entries start at the same column, optionally with properties that belong to their key.
    fn parseBlockMapping(self: *Parser, column: usize, first_key: Value, first_explicit: bool, first_key_line: usize) !Value {
        var val = Value.initMapping(self.allocator);
        const map = val.asMapping().?;
        var key = first_key;
        var explicit = first_explicit;
        var key_line = first_key_line;
        while (true) {
            try map.put(key, try self.parseBlockEntryValue(column, explicit, key_line));

            const next = try self.peekToken() orelse break;
            if (self.peeked.?.pos.column != column) break;
            switch (next) {
                .scalar, .alias, .key, .value, .anchor, .tag, .flow_sequence_start, .flow_mapping_start => {},
                else => break,
            }
            _ = try self.nextToken();
            var props: Properties = .{};
            const token = try self.readProperties(next, &props, null);
            key_line = self.pos.line;
            explicit = token == .key;
            key = try self.parseBlockKey(column, token, props);
        }
        return val;
    }

    /// Parses the key of a block mapping entry from its first token: an implicit key, `? key`, or an
    /// empty key before a ':'.
    fn parseBlockKey(self: *Parser, column: usize, token: Token, props: Properties) !Value {
        const key = switch (token) {
            .key => try self.parseBlockNode(column, true, true),
            .value => blk: {
                self.pushBack(token);
                break :blk try schema.resolveScalar(self.allocator, "", props.tag);
            },
            .scalar => |s| try self.parseScalar(s, props.tag),
            else => try self.parseValue(token),
        };
        return self.finishNode(props.anchor, key);
    }

    /// Parses the value after a block mapping key: `: value` at the mapping's column for an explicit
    /// key, which may also go without one, or on the key's line for an implicit key.
    fn parseBlockEntryValue(self: *Parser, column: usize, explicit: bool, key_line: usize) !Value {
        const next = try self.peekToken();
        const at = if (next != null) self.peeked.?.pos else self.pos;
        const has_value = next != null and next.? == .value and
            (if (explicit) at.column == column else at.line == key_line);
        if (!has_value) {
            if (!explicit) return ParseError.InvalidSyntax;
            return .{ .null = {} };
        }
        _ = try self.nextToken();
        return self.parseBlockNode(column, true, explicit);
    }

    /// Parses a flow node, or an alias or flow collection in block context.
    fn parseValue(self: *Parser, token: Token) ParseError!Value {
        return switch (token) {
            .scalar => |s| try self.parseScalar(s, null),
            .alias => |a| try self.resolveAlias(a),
            .anchor, .tag => try self.parseFlowNodeWithProperties(token),
            .flow_sequence_start => try self.parseFlowSequence(),
            .flow_mapping_start => try self.parseFlowMapping(),
            else => ParseError.UnexpectedToken,
        };
    }

    fn parseScalar(self: *Parser, scalar: Token.Scalar, tag: ?[]const u8) !Value {
        // YAML 1.2 resolves only plain scalars implicitly: an untagged quoted or block scalar is a string.
        const resolved_tag: ?[]const u8 = tag orelse if (scalar.style == .plain) null else "!!str";
        return schema.resolveScalar(self.allocator, scalar.value, resolved_tag);
    }

    /// A flow node after properties is empty when its entry ends right away.
    fn parseFlowNodeWithProperties(self: *Parser, first: Token) !Value {
        var props: Properties = .{};
        const token = try self.readProperties(first, &props, null);
        return self.finishNode(props.anchor, switch (token) {
            .flow_entry, .flow_sequence_end, .flow_mapping_end, .value => blk: {
                self.pushBack(token);
                break :blk try schema.resolveScalar(self.allocator, "", props.tag);
            },
            .scalar => |s| try self.parseScalar(s, props.tag),
            else => try self.parseValue(token),
        });
    }

    fn parseFlowSequence(self: *Parser) !Value {
        var val = Value.initSequence(self.allocator);
        const seq = val.asSequence().?;

        while (true) {
            const token = try self.nextToken() orelse return ParseError.UnexpectedEndOfStream;
            switch (token) {
                .stream_end => return ParseError.UnexpectedEndOfStream,
                .flow_sequence_end => break,
                .flow_entry => return ParseError.UnexpectedToken,
                // `[: value]` and `[? key: value]` hold a single pair mapping.
                .key, .value => try seq.append(self.allocator, try self.singlePairMapping(try self.parseFlowPair(token))),
                else => {
                    const key_line = self.pos.line;
                    const item = try self.parseValue(token);
                    const next = try self.peekToken();
                    if (next != null and next.? == .value) {
                        // So does `[key: value]`, whose implicit key must share its line with the ':'.
                        if (self.peeked.?.pos.line != key_line) return ParseError.InvalidSyntax;
                        try seq.append(self.allocator, try self.singlePairMapping(try self.finishFlowPair(item)));
                    } else {
                        try seq.append(self.allocator, item);
                    }
                },
            }
            try self.expectFlowEntryEnd(.flow_sequence_end);
        }

        return val;
    }

    fn parseFlowMapping(self: *Parser) !Value {
        var val = Value.initMapping(self.allocator);
        const map = val.asMapping().?;

        while (true) {
            const token = try self.nextToken() orelse return ParseError.UnexpectedEndOfStream;
            switch (token) {
                .stream_end => return ParseError.UnexpectedEndOfStream,
                .flow_mapping_end => break,
                .flow_entry => return ParseError.UnexpectedToken,
                else => {
                    const pair = try self.parseFlowPair(token);
                    try map.put(pair.key, pair.value);
                    try self.expectFlowEntryEnd(.flow_mapping_end);
                },
            }
        }

        return val;
    }

    /// Flow entries are separated by ',' up to the closing bracket; the ',' after an entry is
    /// consumed here, so any other one marks an empty entry.
    fn expectFlowEntryEnd(self: *Parser, end: std.meta.Tag(Token)) !void {
        const token = try self.peekToken() orelse return ParseError.UnexpectedEndOfStream;
        if (token == .flow_entry) {
            _ = try self.nextToken();
        } else if (token != end) return ParseError.UnexpectedToken;
    }

    /// Parses a flow pair from its first token: `key: value`, `key`, `: value` or `? key: value`.
    fn parseFlowPair(self: *Parser, first: Token) !Pair {
        var token = first;
        if (token == .key) token = try self.nextToken() orelse return ParseError.UnexpectedEndOfStream;
        switch (token) {
            .value, .flow_entry, .flow_mapping_end, .flow_sequence_end => {
                self.pushBack(token);
                return self.finishFlowPair(.{ .null = {} });
            },
            else => return self.finishFlowPair(try self.parseValue(token)),
        }
    }

    /// Completes a flow pair whose key is parsed; without a ':' the value is empty.
    fn finishFlowPair(self: *Parser, key: Value) !Pair {
        const token = try self.nextToken() orelse return ParseError.UnexpectedEndOfStream;
        if (token != .value) {
            self.pushBack(token);
            return .{ .key = key, .value = .{ .null = {} } };
        }
        return .{ .key = key, .value = try self.parseFlowPairValue() };
    }

    fn singlePairMapping(self: *Parser, pair: Pair) !Value {
        var val = Value.initMapping(self.allocator);
        try val.asMapping().?.put(pair.key, pair.value);
        return val;
    }

    /// The value after a flow ':' is empty when the entry or collection ends right away.
    fn parseFlowPairValue(self: *Parser) !Value {
        const token = try self.nextToken() orelse return ParseError.UnexpectedEndOfStream;
        switch (token) {
            .flow_entry, .flow_mapping_end, .flow_sequence_end => {
                self.pushBack(token);
                return .{ .null = {} };
            },
            else => return self.parseValue(token),
        }
    }

    fn resolveAlias(self: *Parser, alias: []const u8) !Value {
        if (self.anchors.get(alias)) |value| {
            // Return a deep copy to avoid double-free when cleaning up
            return try value.deepCopy(self.allocator);
        }
        return ParseError.UnknownAlias;
    }
};

/// High-level parse function
pub fn parseFromSlice(allocator: Allocator, input: []const u8) !Parsed {
    var arena = try allocator.create(std.heap.ArenaAllocator);
    arena.* = std.heap.ArenaAllocator.init(allocator);
    errdefer {
        arena.deinit();
        allocator.destroy(arena);
    }

    const arena_allocator = arena.allocator();

    var parser = try Parser.init(arena_allocator, input);
    defer parser.deinit();

    const value = try parser.parseDocument();
    // Later documents are parsed only to validate the stream.
    while (try parser.skipDocumentEnds()) _ = try parser.parseDocument();

    return Parsed{
        .value = value,
        .arena = arena,
    };
}

// Tests
const testing = std.testing;

test "parse null" {
    var parsed = try parseFromSlice(testing.allocator, "null");
    defer parsed.deinit();

    try testing.expect(parsed.value.isNull());
}

test "parse boolean" {
    var parsed = try parseFromSlice(testing.allocator, "true");
    defer parsed.deinit();

    try testing.expectEqual(true, parsed.value.asBool().?);
}

test "parse integer" {
    var parsed = try parseFromSlice(testing.allocator, "42");
    defer parsed.deinit();

    try testing.expectEqual(@as(i64, 42), parsed.value.asInt().?);
}

test "parse string" {
    var parsed = try parseFromSlice(testing.allocator, "hello");
    defer parsed.deinit();

    try testing.expectEqualStrings("hello", parsed.value.asString().?);
}

test "parse simple sequence" {
    const input = "- a\n- b\n- c";
    var parsed = try parseFromSlice(testing.allocator, input);
    defer parsed.deinit();

    const seq = parsed.value.asSequence();
    try testing.expect(seq != null);
    try testing.expectEqual(@as(usize, 3), seq.?.items.len);
}

test "parse simple mapping" {
    const input = "key1: value1\nkey2: value2";
    var parsed = try parseFromSlice(testing.allocator, input);
    defer parsed.deinit();

    const map = parsed.value.asMapping();
    try testing.expect(map != null);
    try testing.expectEqual(@as(usize, 2), map.?.count());
}

test "parse flow sequence" {
    const input = "[1, 2, 3]";
    var parsed = try parseFromSlice(testing.allocator, input);
    defer parsed.deinit();

    const seq = parsed.value.asSequence();
    try testing.expect(seq != null);
    try testing.expectEqual(@as(usize, 3), seq.?.items.len);
}

test "parse flow mapping" {
    const input = "{a: 1, b: 2}";
    var parsed = try parseFromSlice(testing.allocator, input);
    defer parsed.deinit();

    const map = parsed.value.asMapping();
    try testing.expect(map != null);
    try testing.expectEqual(@as(usize, 2), map.?.count());
}
