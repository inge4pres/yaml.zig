const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Token = union(enum) {
    // Structural tokens
    stream_start,
    stream_end,
    document_start, // ---
    document_end, // ...
    block_sequence_start,
    block_mapping_start,
    block_end,
    flow_sequence_start, // [
    flow_sequence_end, // ]
    flow_mapping_start, // {
    flow_mapping_end, // }
    block_entry, // -
    flow_entry, // ,
    key, // ? (explicit key indicator)
    value, // :

    // Content tokens
    alias: []const u8, // *anchor_name
    anchor: []const u8, // &anchor_name
    tag: []const u8, // !!str or !local
    scalar: Scalar,

    // Meta
    comment: []const u8,
    error_token: Error,

    pub const Scalar = struct {
        value: []const u8,
        style: Style,
        indent: usize, // Column where this scalar starts (0-based)

        pub const Style = enum {
            plain,
            single_quoted,
            double_quoted,
            literal, // |
            folded, // >
        };
    };

    pub const Error = struct {
        message: []const u8,
        line: usize,
        column: usize,
    };
};

pub const Scanner = struct {
    input: []const u8,
    pos: usize,
    line: usize,
    column: usize,
    allocator: Allocator,
    indent_stack: std.ArrayList(usize),
    flow_level: usize,
    tokens: std.ArrayList(Token),
    done: bool,
    // A quoted scalar or closed flow collection lets a flow ':' follow with no space.
    after_json_node: bool,
    // Lines inside a block-context flow collection reach past its owner.
    flow_min_indent: usize,
    // Where the last scanned token starts: 1-based line, 0-based column, and whether a tab is in
    // the blanks right before it on its line.
    token_line: usize,
    token_column: usize,
    token_after_tab: bool,
    // Directives declare handles for the next document only.
    tag_handles: std.ArrayList(TagHandle),
    // Directives may appear only before any document or after a `...`, and must be followed by `---`.
    directives_allowed: bool,
    directives_pending: bool,
    yaml_directive_seen: bool,
    // The line of the last `...`, which holds nothing else.
    document_end_line: ?usize,

    const TagHandle = struct { handle: []const u8, prefix: []const u8 };

    pub fn init(allocator: Allocator, input: []const u8) !Scanner {
        var scanner = Scanner{
            .input = input,
            .pos = 0,
            .line = 1,
            .column = 1,
            .allocator = allocator,
            .indent_stack = std.ArrayList(usize).empty,
            .flow_level = 0,
            .tokens = std.ArrayList(Token).empty,
            .done = false,
            .after_json_node = false,
            .flow_min_indent = 0,
            .token_line = 1,
            .token_column = 0,
            .token_after_tab = false,
            .tag_handles = .empty,
            .directives_allowed = true,
            .directives_pending = false,
            .yaml_directive_seen = false,
            .document_end_line = null,
        };
        try scanner.indent_stack.append(allocator, 0);
        return scanner;
    }

    pub fn deinit(self: *Scanner) void {
        self.indent_stack.deinit(self.allocator);
        self.tokens.deinit(self.allocator);
        self.tag_handles.deinit(self.allocator);
    }

    pub fn next(self: *Scanner) !?Token {
        if (self.tokens.items.len > 0) {
            return self.tokens.orderedRemove(0);
        }

        if (self.done) {
            return null;
        }

        try self.skipWhitespaceAndComments();
        self.token_line = self.line;
        self.token_column = self.column - 1;
        self.token_after_tab = false;
        var p = self.pos;
        while (p > 0 and isBlank(self.input[p - 1])) : (p -= 1) {
            if (self.input[p - 1] == '\t') self.token_after_tab = true;
        }

        if (self.pos >= self.input.len) {
            self.done = true;
            try self.trackDocument(.stream_end);
            return .stream_end;
        }

        const token = try self.scanNext();
        try self.trackDocument(token);
        self.after_json_node = switch (token) {
            .scalar => |s| s.style == .single_quoted or s.style == .double_quoted,
            .flow_sequence_end, .flow_mapping_end => true,
            else => false,
        };
        return token;
    }

    /// Checks `token` against the document boundaries and the directives before them.
    fn trackDocument(self: *Scanner, token: Token) !void {
        if (self.directives_pending and token != .document_start) return error.InvalidSyntax;
        if (self.document_end_line == self.token_line and token != .stream_end) return error.InvalidSyntax;
        switch (token) {
            .document_start => {
                // Content or a `---` came first, so this starts a document without directives.
                if (!self.directives_allowed) self.tag_handles.clearRetainingCapacity();
                self.directives_pending = false;
                self.yaml_directive_seen = false;
                self.directives_allowed = false;
            },
            .document_end => {
                self.tag_handles.clearRetainingCapacity();
                self.directives_allowed = true;
                self.document_end_line = self.token_line;
                return;
            },
            else => self.directives_allowed = false,
        }
        self.document_end_line = null;
    }

    fn scanNext(self: *Scanner) !Token {
        const c = self.input[self.pos];
        const token_indent = self.column - 1; // Capture indent (0-based)

        // Flow indicators
        if (self.flow_level > 0 or c == '[' or c == '{') {
            switch (c) {
                '[' => {
                    if (self.flow_level == 0) self.flow_min_indent = self.plainContinuationIndent(self.pos);
                    self.advance();
                    self.flow_level += 1;
                    return .flow_sequence_start;
                },
                ']' => {
                    self.advance();
                    if (self.flow_level > 0) self.flow_level -= 1;
                    return .flow_sequence_end;
                },
                '{' => {
                    if (self.flow_level == 0) self.flow_min_indent = self.plainContinuationIndent(self.pos);
                    self.advance();
                    self.flow_level += 1;
                    return .flow_mapping_start;
                },
                '}' => {
                    self.advance();
                    if (self.flow_level > 0) self.flow_level -= 1;
                    return .flow_mapping_end;
                },
                ',' => {
                    self.advance();
                    return .flow_entry;
                },
                // A plain scalar cannot be a lone '-'.
                '-' => if (self.pos + 1 < self.input.len and isFlowIndicator(self.input[self.pos + 1])) return error.InvalidSyntax,
                else => {},
            }
        }

        // Block indicators
        switch (c) {
            '-' => {
                if (self.isDocumentMarker("---")) {
                    self.pos += 3;
                    self.column += 3;
                    return .document_start;
                }
                if (self.isWhitespaceOrEnd(self.pos + 1)) {
                    self.advance();
                    return .block_entry;
                }
            },
            '.' => {
                if (self.isDocumentMarker("...")) {
                    self.pos += 3;
                    self.column += 3;
                    return .document_end;
                }
            },
            ':' => {
                if (self.isValueIndicatorAt(self.pos) or (self.flow_level > 0 and self.after_json_node)) {
                    self.advance();
                    return .value;
                }
            },
            '?' => {
                if (self.isWhitespaceOrEnd(self.pos + 1)) {
                    self.advance();
                    return .key;
                }
            },
            '&' => {
                self.advance();
                return .{ .anchor = try self.scanAnchorName() };
            },
            '*' => {
                self.advance();
                return .{ .alias = try self.scanAnchorName() };
            },
            '!' => {
                return .{ .tag = try self.scanTag() };
            },
            '\'' => {
                return .{ .scalar = try self.scanSingleQuoted(token_indent) };
            },
            '"' => {
                return .{ .scalar = try self.scanDoubleQuoted(token_indent) };
            },
            '|', '>' => {
                // Both are indicators, so in block context they always open a block scalar.
                if (self.flow_level == 0) return .{ .scalar = try self.scanBlockScalar(token_indent) };
            },
            else => {},
        }

        // Default to plain scalar
        return .{ .scalar = try self.scanPlain(token_indent) };
    }

    fn scanPlain(self: *Scanner, indent: usize) !Token.Scalar {
        const start = self.pos;
        var end = self.pos;
        var end_line = self.line;
        var end_column = self.column;
        const min_continuation = self.plainContinuationIndent(start);

        while (self.pos < self.input.len) {
            const c = self.input[self.pos];

            // Stop at flow indicators in flow context
            if (self.flow_level > 0) {
                if (c == ',' or c == '[' or c == ']' or c == '{' or c == '}') {
                    break;
                }
            }

            if (c == ':' and self.isValueIndicatorAt(self.pos)) {
                break;
            }

            if (c == '\n' and self.flow_level == 0 and !self.plainContinuesAfter(self.pos, min_continuation)) {
                break;
            }

            // Stop at comment
            if (c == '#' and (self.pos == 0 or self.isWhitespace(self.input[self.pos - 1]))) {
                break;
            }

            self.advance();
            if (!self.isWhitespace(c)) {
                end = self.pos;
                end_line = self.line;
                end_column = self.column;
            }
        }

        // Leave trailing whitespace to the next scan so a line break after the scalar stays visible.
        self.pos = end;
        self.line = end_line;
        self.column = end_column;
        const raw = self.input[start..end];
        const value = if (std.mem.indexOfScalar(u8, raw, '\n') == null) raw else try self.foldPlainLines(raw);

        return .{
            .value = value,
            .style = .plain,
            .indent = indent,
        };
    }

    fn scanSingleQuoted(self: *Scanner, indent: usize) !Token.Scalar {
        const min_indent = self.quotedMinIndent();
        self.advance(); // Skip opening '
        var buf = std.ArrayList(u8).empty;
        defer buf.deinit(self.allocator);
        var keep: usize = 0;
        var closed = false;

        while (self.pos < self.input.len) {
            const c = self.input[self.pos];
            if (c == '\'') {
                if (self.pos + 1 < self.input.len and self.input[self.pos + 1] == '\'') {
                    // Escaped quote
                    try buf.append(self.allocator, '\'');
                    self.pos += 2;
                    self.column += 2;
                } else {
                    // End of string
                    self.advance();
                    closed = true;
                    break;
                }
            } else if (c == '\n') {
                try self.foldQuotedBreak(&buf, keep, min_indent);
            } else {
                try buf.append(self.allocator, c);
                self.advance();
                if (isBlank(c)) continue;
            }
            keep = buf.items.len;
        }

        if (!closed) return error.InvalidSyntax;
        const value = try self.allocator.dupe(u8, buf.items);
        return .{
            .value = value,
            .style = .single_quoted,
            .indent = indent,
        };
    }

    fn scanDoubleQuoted(self: *Scanner, indent: usize) !Token.Scalar {
        const min_indent = self.quotedMinIndent();
        self.advance(); // Skip opening "
        var buf = std.ArrayList(u8).empty;
        defer buf.deinit(self.allocator);
        // Escapes are content, so only whitespace after `keep` is trimmed at a line break.
        var keep: usize = 0;
        var closed = false;

        while (self.pos < self.input.len) {
            const c = self.input[self.pos];
            if (c == '"') {
                self.advance();
                closed = true;
                break;
            } else if (c == '\n') {
                try self.foldQuotedBreak(&buf, keep, min_indent);
            } else if (c == '\\' and self.pos + 1 < self.input.len and self.input[self.pos + 1] == '\n') {
                self.advance();
                try self.foldQuotedBreak(&buf, null, min_indent);
            } else if (c == '\\') {
                self.advance();
                if (self.pos < self.input.len) try self.appendEscape(&buf);
            } else {
                try buf.append(self.allocator, c);
                self.advance();
                if (isBlank(c)) continue;
            }
            keep = buf.items.len;
        }

        if (!closed) return error.InvalidSyntax;
        const value = try self.allocator.dupe(u8, buf.items);
        return .{
            .value = value,
            .style = .double_quoted,
            .indent = indent,
        };
    }

    /// Scans a literal (`|`) or folded (`>`) block scalar from its indicator, as libyaml does: content
    /// lines share one indentation, folded lines join with a space, and chomping decides what becomes
    /// of the final line breaks.
    fn scanBlockScalar(self: *Scanner, token_indent: usize) !Token.Scalar {
        const min_indent = self.plainContinuationIndent(self.pos);
        const folded = self.input[self.pos] == '>';
        self.advance();

        var chomp: enum { clip, strip, keep } = .clip;
        var explicit_indent: ?usize = null;
        for (0..2) |_| {
            if (self.pos >= self.input.len) break;
            const c = self.input[self.pos];
            if (c == '-' or c == '+') {
                chomp = if (c == '-') .strip else .keep;
            } else if (c >= '1' and c <= '9') {
                explicit_indent = c - '0';
            } else break;
            self.advance();
        }
        const header_end = self.pos;
        self.skipWhitespaceOnLine();
        if (self.pos < self.input.len and self.input[self.pos] == '#') {
            if (self.pos == header_end) return error.InvalidSyntax;
            while (self.pos < self.input.len and self.input[self.pos] != '\n') self.advance();
        }
        if (self.pos < self.input.len) {
            if (self.input[self.pos] != '\n') return error.InvalidSyntax;
            self.advance();
        }

        // The indentation is explicit, relative to the owner, or that of the first content line.
        var indent: usize = undefined;
        var empty_lines: usize = 0;
        if (explicit_indent) |m| {
            indent = min_indent + m - 1;
            empty_lines = self.skipBlockScalarBreaks(indent);
        } else {
            var max_indent: usize = 0;
            while (self.pos < self.input.len) {
                switch (self.input[self.pos]) {
                    ' ' => {
                        self.advance();
                        max_indent = @max(max_indent, self.column - 1);
                    },
                    '\n' => {
                        empty_lines += 1;
                        self.advance();
                    },
                    else => break,
                }
            }
            // The first content line sets the indentation, which leading empty lines cannot exceed,
            // and a tab cannot stand for it.
            const line_indent = self.column - 1;
            if (self.pos < self.input.len and line_indent >= min_indent and line_indent < max_indent) return error.InvalidSyntax;
            if (self.pos < self.input.len and self.input[self.pos] == '\t' and line_indent < min_indent) return error.InvalidSyntax;
            indent = @max(max_indent, min_indent);
        }

        var buf = std.ArrayList(u8).empty;
        defer buf.deinit(self.allocator);
        var line_break = false;
        while (self.atBlockScalarLine(indent)) {
            try buf.appendNTimes(self.allocator, '\n', empty_lines);
            const leading_blank = isBlank(self.input[self.pos]);
            const line_start = self.pos;
            while (self.pos < self.input.len and self.input[self.pos] != '\n') self.advance();
            try buf.appendSlice(self.allocator, self.input[line_start..self.pos]);
            line_break = self.pos < self.input.len;
            if (line_break) self.advance();
            empty_lines = self.skipBlockScalarBreaks(indent);
            if (!self.atBlockScalarLine(indent)) break;
            // Folding joins two adjacent lines of text; more-indented lines keep their breaks.
            if (folded and line_break and !leading_blank and !isBlank(self.input[self.pos])) {
                if (empty_lines == 0) try buf.append(self.allocator, ' ');
            } else if (line_break) {
                try buf.append(self.allocator, '\n');
            }
        }
        if (chomp != .strip and line_break) try buf.append(self.allocator, '\n');
        if (chomp == .keep) try buf.appendNTimes(self.allocator, '\n', empty_lines);

        return .{
            .value = try self.allocator.dupe(u8, buf.items),
            .style = if (folded) .folded else .literal,
            .indent = token_indent,
        };
    }

    /// Whether a content line of the block scalar indented by `indent` starts at `pos`.
    fn atBlockScalarLine(self: *Scanner, indent: usize) bool {
        return self.pos < self.input.len and self.column - 1 == indent and
            !self.isDocumentMarker("---") and !self.isDocumentMarker("...");
    }

    /// Consumes empty lines and up to `indent` spaces of the next line, returning how many lines were empty.
    fn skipBlockScalarBreaks(self: *Scanner, indent: usize) usize {
        var empty_lines: usize = 0;
        while (true) {
            while (self.column - 1 < indent and self.pos < self.input.len and self.input[self.pos] == ' ') self.advance();
            if (self.pos >= self.input.len or self.input[self.pos] != '\n') return empty_lines;
            empty_lines += 1;
            self.advance();
        }
    }

    /// The column a continuation line of the block plain scalar at `start` must reach: past the node that
    /// owns it, or any column for the root.
    /// shortcut: the scanner keeps no block indentation, so the owner is read from the scalar's line: an implicit
    /// key, else the innermost `- `, `? ` or `: ` indicator; properties go with what follows them. Track block indents to drop this.
    fn plainContinuationIndent(self: *Scanner, start: usize) usize {
        const line_start = if (std.mem.lastIndexOfScalar(u8, self.input[0..start], '\n')) |i| i + 1 else 0;
        // A node on a document start line is the root, which continues at any column.
        if (std.mem.startsWith(u8, self.input[line_start..], "---") and self.isWhitespaceOrEnd(line_start + 3)) return 0;
        var p = line_start;
        while (p < start and isBlank(self.input[p])) p += 1;
        var indicator: ?usize = null;
        while (p + 1 < start and std.mem.indexOfScalar(u8, "-?:", self.input[p]) != null and isBlank(self.input[p + 1])) {
            indicator = p;
            p += 2;
            while (p < start and isBlank(self.input[p])) p += 1;
        }
        const first = p;
        while (p < start and (self.input[p] == '&' or self.input[p] == '!')) {
            while (p < start and !isBlank(self.input[p])) p += 1;
            while (p < start and isBlank(self.input[p])) p += 1;
        }
        if (p < start) return first - line_start + 1;
        if (indicator) |i| return i - line_start + 1;
        // The node opens its line, so it belongs to the closest earlier line indented less, or is the root.
        if (self.ownerLineEnd(line_start, first - line_start)) |end| return self.plainContinuationIndent(end);
        return 0;
    }

    /// Where the closest line before `line_start` with content indented less than `indent` ends.
    fn ownerLineEnd(self: *Scanner, line_start: usize, indent: usize) ?usize {
        var end = line_start;
        while (end > 0) {
            end -= 1;
            const start = if (std.mem.lastIndexOfScalar(u8, self.input[0..end], '\n')) |i| i + 1 else 0;
            var p = start;
            while (p < end and self.input[p] == ' ') p += 1;
            const line_indent = p - start;
            while (p < end and isBlank(self.input[p])) p += 1;
            if (p < end and self.input[p] != '#' and line_indent < indent) return end;
            end = start;
        }
        return null;
    }

    /// A block plain scalar goes on past the line break at `newline` when the next non-empty line reaches
    /// `min_indent` and is neither a comment nor a document marker.
    fn plainContinuesAfter(self: *Scanner, newline: usize, min_indent: usize) bool {
        var p = newline + 1;
        while (true) {
            const line_start = p;
            while (p < self.input.len and self.input[p] == ' ') p += 1;
            const line_indent = p - line_start;
            while (p < self.input.len and isBlank(self.input[p])) p += 1;
            if (p >= self.input.len) return false;
            if (self.input[p] == '\n') {
                p += 1;
                continue;
            }
            if (self.input[p] == '#') return false;
            if (p == line_start and
                (std.mem.startsWith(u8, self.input[p..], "---") or std.mem.startsWith(u8, self.input[p..], "...")) and
                self.isWhitespaceOrEnd(p + 3)) return false;
            return line_indent >= min_indent;
        }
    }

    /// Decodes the double-quoted escape at `pos`, just past its backslash (YAML 1.2 section 5.7).
    fn appendEscape(self: *Scanner, buf: *std.ArrayList(u8)) !void {
        const c = self.input[self.pos];
        self.advance();
        const code: u21 = switch (c) {
            '0' => 0,
            'a' => 0x07,
            'b' => 0x08,
            't', '\t' => '\t',
            'n' => '\n',
            'v' => 0x0b,
            'f' => 0x0c,
            'r' => '\r',
            'e' => 0x1b,
            ' ', '"', '/', '\\' => c,
            'N' => 0x85,
            '_' => 0xa0,
            'L' => 0x2028,
            'P' => 0x2029,
            'x' => try self.scanHexEscape(2),
            'u' => try self.scanHexEscape(4),
            'U' => try self.scanHexEscape(8),
            else => return error.InvalidSyntax,
        };
        var utf8: [4]u8 = undefined;
        const len = std.unicode.utf8Encode(code, &utf8) catch return error.InvalidSyntax;
        try buf.appendSlice(self.allocator, utf8[0..len]);
    }

    fn scanHexEscape(self: *Scanner, digits: usize) !u21 {
        if (self.pos + digits > self.input.len) return error.InvalidSyntax;
        const hex = self.input[self.pos..][0..digits];
        for (hex) |d| if (!std.ascii.isHex(d)) return error.InvalidSyntax;
        for (0..digits) |_| self.advance();
        return std.math.cast(u21, std.fmt.parseInt(u32, hex, 16) catch unreachable) orelse error.InvalidSyntax;
    }

    /// Folds the line break at `pos` inside a quoted scalar into a space, or one newline per empty line
    /// after it. An escaped break (`keep == null`) adds no space and keeps the whitespace before it.
    /// Continuation lines are indented by at least `min_indent` spaces and are not document markers.
    fn foldQuotedBreak(self: *Scanner, buf: *std.ArrayList(u8), keep: ?usize, min_indent: usize) !void {
        if (keep) |k| buf.shrinkRetainingCapacity(k);
        self.advance();
        var empty_lines: usize = 0;
        while (true) {
            if (self.isDocumentMarker("---") or self.isDocumentMarker("...")) return error.InvalidSyntax;
            while (self.pos < self.input.len and self.input[self.pos] == ' ') self.advance();
            const spaces = self.column - 1;
            self.skipWhitespaceOnLine();
            if (self.pos >= self.input.len or self.input[self.pos] != '\n') {
                if (self.pos < self.input.len and spaces < min_indent) return error.InvalidSyntax;
                break;
            }
            empty_lines += 1;
            self.advance();
        }
        if (empty_lines > 0) {
            try buf.appendNTimes(self.allocator, '\n', empty_lines);
        } else if (keep != null) {
            try buf.append(self.allocator, ' ');
        }
    }

    /// Joins the lines of a multi-line plain scalar the same way: a space per break, or a newline per empty line.
    fn foldPlainLines(self: *Scanner, raw: []const u8) ![]const u8 {
        var out = std.ArrayList(u8).empty;
        var lines = std.mem.splitScalar(u8, raw, '\n');
        var empty_lines: usize = 0;
        while (lines.next()) |line| {
            const content = std.mem.trim(u8, line, " \t\r");
            if (content.len == 0) {
                empty_lines += 1;
                continue;
            }
            if (out.items.len > 0) {
                if (empty_lines == 0) try out.append(self.allocator, ' ') else try out.appendNTimes(self.allocator, '\n', empty_lines);
            }
            try out.appendSlice(self.allocator, content);
            empty_lines = 0;
        }
        return out.toOwnedSlice(self.allocator);
    }

    fn isBlank(c: u8) bool {
        return c == ' ' or c == '\t' or c == '\r';
    }

    /// Anchor names run up to whitespace or a flow indicator, so `&a:` names `a:`.
    fn scanAnchorName(self: *Scanner) ![]const u8 {
        const start = self.pos;
        while (self.pos < self.input.len and !self.isWhitespace(self.input[self.pos]) and !isFlowIndicator(self.input[self.pos])) {
            self.advance();
        }
        return self.input[start..self.pos];
    }

    fn isFlowIndicator(c: u8) bool {
        return std.mem.indexOfScalar(u8, ",[]{}", c) != null;
    }

    fn scanTag(self: *Scanner) ![]const u8 {
        const start = self.pos;
        self.advance(); // Skip !

        if (self.pos < self.input.len and self.input[self.pos] == '<') {
            // A verbatim tag `!<...>` may hold any URI character.
            while (self.pos < self.input.len and self.input[self.pos] != '>' and !self.isWhitespace(self.input[self.pos])) {
                self.advance();
            }
            self.advance();
            return self.input[start..self.pos];
        }

        if (self.pos < self.input.len and self.input[self.pos] == '!') {
            // !! prefix for global tags
            self.advance();
        }

        while (self.pos < self.input.len and !self.isWhitespace(self.input[self.pos]) and !isFlowIndicator(self.input[self.pos])) {
            self.advance();
        }
        // Flow indicators end a tag only in flow context; in block context they cannot be tag characters.
        if (self.flow_level == 0 and !self.isWhitespaceOrEnd(self.pos)) return error.InvalidSyntax;

        return self.expandTag(self.input[start..self.pos]);
    }

    /// Rewrites a tag whose handle a %TAG directive declared; core types come back as `!!name`.
    fn expandTag(self: *Scanner, raw: []const u8) ![]const u8 {
        if (std.mem.startsWith(u8, raw, "!<")) return raw;
        const handle_len = if (std.mem.indexOfScalarPos(u8, raw, 1, '!')) |i| i + 1 else 1;
        for (self.tag_handles.items) |h| {
            if (!std.mem.eql(u8, h.handle, raw[0..handle_len])) continue;
            const core = "tag:yaml.org,2002:";
            if (std.mem.startsWith(u8, h.prefix, core)) {
                return std.mem.concat(self.allocator, u8, &.{ "!!", h.prefix[core.len..], raw[handle_len..] });
            }
            return std.mem.concat(self.allocator, u8, &.{ h.prefix, raw[handle_len..] });
        }
        // Only the `!` and `!!` handles need no declaration.
        if (handle_len > 2) return error.InvalidSyntax;
        return raw;
    }

    fn recordDirective(self: *Scanner, line: []const u8) !void {
        if (!self.directives_allowed) return error.InvalidSyntax;
        self.directives_pending = true;
        var parts = std.mem.tokenizeAny(u8, line, " \t");
        const name = parts.next() orelse return;
        if (std.mem.eql(u8, name, "%YAML")) {
            if (self.yaml_directive_seen) return error.InvalidSyntax;
            self.yaml_directive_seen = true;
            const version = parts.next() orelse return error.InvalidSyntax;
            const dot = std.mem.indexOfScalar(u8, version, '.') orelse return error.InvalidSyntax;
            _ = std.fmt.parseUnsigned(u8, version[0..dot], 10) catch return error.InvalidSyntax;
            _ = std.fmt.parseUnsigned(u8, version[dot + 1 ..], 10) catch return error.InvalidSyntax;
            if (parts.next()) |rest| if (rest[0] != '#') return error.InvalidSyntax;
            return;
        }
        if (!std.mem.eql(u8, name, "%TAG")) return;
        const handle = parts.next() orelse return;
        const prefix = parts.next() orelse return;
        try self.tag_handles.append(self.allocator, .{ .handle = handle, .prefix = prefix });
    }

    fn skipWhitespaceAndComments(self: *Scanner) !void {
        while (self.pos < self.input.len) {
            if (self.flow_level > 0 and self.column == 1 and self.flowLineUnderIndented()) return error.InvalidSyntax;
            const c = self.input[self.pos];
            // '%' cannot start a plain scalar, so at column 0 it always opens a directive.
            if (c == '#' or (c == '%' and self.column == 1)) {
                // A comment is separated from the token before it.
                if (c == '#' and self.pos > 0 and !self.isWhitespace(self.input[self.pos - 1])) return error.InvalidSyntax;
                const line_start = self.pos;
                while (self.pos < self.input.len and self.input[self.pos] != '\n') {
                    self.advance();
                }
                if (c == '%') try self.recordDirective(self.input[line_start..self.pos]);
            } else if (self.isWhitespace(c)) {
                self.advance();
            } else {
                break;
            }
        }
    }

    /// Whether the line at `pos` holds content of a flow collection with fewer spaces than its owner needs.
    fn flowLineUnderIndented(self: *Scanner) bool {
        var p = self.pos;
        while (p < self.input.len and self.input[p] == ' ') p += 1;
        const spaces = p - self.pos;
        while (p < self.input.len and isBlank(self.input[p])) p += 1;
        if (p >= self.input.len or self.input[p] == '\n' or self.input[p] == '#') return false;
        return spaces < self.flow_min_indent;
    }

    /// Quoted scalars in flow context are bounded by their brackets instead.
    fn quotedMinIndent(self: *Scanner) usize {
        return if (self.flow_level == 0) self.plainContinuationIndent(self.pos) else 0;
    }

    fn skipWhitespaceOnLine(self: *Scanner) void {
        while (self.pos < self.input.len) {
            const c = self.input[self.pos];
            if (c == ' ' or c == '\t') {
                self.advance();
            } else {
                break;
            }
        }
    }

    fn countIndent(self: *Scanner) usize {
        var count: usize = 0;
        var p = self.pos;
        while (p < self.input.len) {
            const c = self.input[p];
            if (c == ' ') {
                count += 1;
                p += 1;
            } else if (c == '\t') {
                count += 8;
                p += 1;
            } else {
                break;
            }
        }
        self.pos = p;
        self.column += count;
        return count;
    }

    fn isWhitespace(self: *Scanner, c: u8) bool {
        _ = self;
        return c == ' ' or c == '\t' or c == '\n' or c == '\r';
    }

    /// A ':' is an indicator before whitespace and, inside flow collections, before a flow indicator.
    fn isValueIndicatorAt(self: *Scanner, pos: usize) bool {
        if (self.isWhitespaceOrEnd(pos + 1)) return true;
        return self.flow_level > 0 and isFlowIndicator(self.input[pos + 1]);
    }

    /// Markers only count at the start of a line and before whitespace, so `---word` is content.
    fn isDocumentMarker(self: *Scanner, marker: []const u8) bool {
        return self.column == 1 and
            std.mem.startsWith(u8, self.input[self.pos..], marker) and
            self.isWhitespaceOrEnd(self.pos + marker.len);
    }

    fn isWhitespaceOrEnd(self: *Scanner, pos: usize) bool {
        if (pos >= self.input.len) return true;
        return self.isWhitespace(self.input[pos]);
    }

    fn advance(self: *Scanner) void {
        if (self.pos < self.input.len) {
            if (self.input[self.pos] == '\n') {
                self.line += 1;
                self.column = 1;
            } else {
                self.column += 1;
            }
            self.pos += 1;
        }
    }
};

test "scanner basic" {
    const testing = std.testing;
    var scanner = try Scanner.init(testing.allocator, "hello");
    defer scanner.deinit();

    const token = try scanner.next();
    try testing.expect(token != null);
}
