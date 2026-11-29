const std = @import("std");
const Allocator = std.mem.Allocator;

// Re-export core types
pub const Value = @import("value.zig").Value;
pub const Scanner = @import("scanner.zig").Scanner;
pub const Parser = @import("parser.zig").Parser;

// Main API functions
pub const Parsed = @import("parser.zig").Parsed;
pub const parseFromSlice = @import("parser.zig").parseFromSlice;
pub const stringify = @import("stringify.zig").stringify;
pub const StringifyOptions = @import("stringify.zig").StringifyOptions;
pub const stringifyWithOptions = @import("stringify.zig").stringifyWithOptions;

/// Parse YAML from a file
pub fn parseFromFile(allocator: Allocator, io: std.Io, file_path: []const u8) !Parsed {
    const content = try std.Io.Dir.cwd().readFileAlloc(io, file_path, allocator, .unlimited);
    defer allocator.free(content);

    return parseFromSlice(allocator, content);
}

/// Serialize Value to a file
pub fn serializeToFile(io: std.Io, value: Value, file_path: []const u8) !void {
    try serializeToFileWithOptions(io, value, file_path, .{});
}

/// Serialize Value to a file with custom options
pub fn serializeToFileWithOptions(io: std.Io, value: Value, file_path: []const u8, options: StringifyOptions) !void {
    const file = try std.Io.Dir.cwd().createFile(io, file_path, .{});
    defer file.close(io);

    var buffer: [4096]u8 = undefined;
    var file_writer = file.writer(io, &buffer);
    try stringifyWithOptions(value, &file_writer.interface, options);
    try file_writer.interface.flush();
}

/// Serialize Value to a std.Io.Writer
/// This is useful when you need a uniform writer interface
pub fn serializeToWriter(value: Value, writer: *std.Io.Writer) !void {
    try stringify(value, writer);
}

/// Serialize Value to an AnyWriter with custom options
pub fn serializeToWriterWithOptions(value: Value, writer: *std.Io.Writer, options: StringifyOptions) !void {
    try stringifyWithOptions(value, writer, options);
}

test {
    // Zig skips unreferenced functions, so force the whole public API to compile under test.
    std.testing.refAllDecls(@This());
    std.testing.refAllDecls(Value);
    std.testing.refAllDecls(Value.Mapping);
    std.testing.refAllDecls(Parser);
    std.testing.refAllDecls(Parsed);
    std.testing.refAllDecls(Scanner);

    // Import all test files
    _ = @import("parser.zig");
    _ = @import("scanner.zig");
    _ = @import("schema.zig");
    _ = @import("stringify.zig");
}
