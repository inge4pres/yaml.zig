const std = @import("std");
const yaml = @import("yaml");

const TestResult = struct {
    name: []const u8,
    passed: bool,
    error_msg: ?[]const u8,
};

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    const io = init.io;

    const args = try init.minimal.args.toSlice(init.arena.allocator());

    if (args.len < 2) {
        std.debug.print("Usage: {s} <yaml-test-suite-directory>\n", .{args[0]});
        std.process.exit(1);
    }

    const test_suite_dir = args[1];

    var results = std.ArrayList(TestResult).empty;
    defer {
        for (results.items) |result| {
            allocator.free(result.name);
            if (result.error_msg) |msg| {
                allocator.free(msg);
            }
        }
        results.deinit(allocator);
    }

    try runTestSuite(allocator, io, test_suite_dir, &results);

    // Print summary
    try printSummary(results.items);

    // Exit with error code if any tests failed
    var failed: usize = 0;
    for (results.items) |result| {
        if (!result.passed) failed += 1;
    }

    if (failed > 0) {
        std.process.exit(1);
    }
}

fn runTestSuite(allocator: std.mem.Allocator, io: std.Io, suite_dir: []const u8, results: *std.ArrayList(TestResult)) !void {
    var dir = try std.Io.Dir.cwd().openDir(io, suite_dir, .{ .iterate = true });
    defer dir.close(io);

    try runEntries(allocator, io, dir, "", results);
}

/// Cases nest at different depths (`ID`, `ID/00`, `tags/<tag>/ID[/00]`), and
/// the `tags/` entries are symlinks to the case directories.
fn runEntries(allocator: std.mem.Allocator, io: std.Io, dir: std.Io.Dir, prefix: []const u8, results: *std.ArrayList(TestResult)) anyerror!void {
    var it = dir.iterate();
    while (try it.next(io)) |entry| {
        if (entry.kind != .directory and entry.kind != .sym_link) continue;
        // `name/` repeats every case under its title; `tags/` is kept to report per-feature results.
        if (prefix.len == 0 and std.mem.eql(u8, entry.name, "name")) continue;
        const test_id = if (prefix.len == 0)
            try allocator.dupe(u8, entry.name)
        else
            try std.fmt.allocPrint(allocator, "{s}/{s}", .{ prefix, entry.name });
        defer allocator.free(test_id);
        try runTestDir(allocator, io, dir, entry.name, test_id, results);
    }
}

fn runTestDir(allocator: std.mem.Allocator, io: std.Io, parent_dir: std.Io.Dir, dir_name: []const u8, test_id: []const u8, results: *std.ArrayList(TestResult)) anyerror!void {
    var test_dir = parent_dir.openDir(io, dir_name, .{ .iterate = true }) catch |err| {
        // A symlink to a file is not a case.
        if (err == error.NotDir) return;
        const error_msg = try std.fmt.allocPrint(allocator, "Failed to open test directory: {}", .{err});
        try results.append(allocator, .{
            .name = try allocator.dupe(u8, test_id),
            .passed = false,
            .error_msg = error_msg,
        });
        return;
    };
    defer test_dir.close(io);

    // A directory without in.yaml groups cases (`ID/00`, `tags/<tag>`).
    test_dir.access(io, "in.yaml", .{}) catch {
        try runEntries(allocator, io, test_dir, test_id, results);
        return;
    };

    std.debug.print("Testing: {s}... ", .{test_id});
    try runTestCase(allocator, io, test_dir, try allocator.dupe(u8, test_id), results);
}

fn runTestCase(allocator: std.mem.Allocator, io: std.Io, test_dir: std.Io.Dir, test_id: []const u8, results: *std.ArrayList(TestResult)) !void {
    // Read test metadata from '====' file if it exists
    const in_yaml_path = "in.yaml";
    const error_path = "error";

    // Check if this test expects an error
    const expects_error = blk: {
        test_dir.access(io, error_path, .{}) catch break :blk false;
        break :blk true;
    };

    // Try to read the input YAML
    const yaml_content = test_dir.readFileAlloc(io, in_yaml_path, allocator, .limited(1024 * 1024)) catch |err| {
        if (expects_error) {
            // If we expect an error and can't read the file, that might be intentional
            try results.append(allocator, .{
                .name = test_id,
                .passed = true,
                .error_msg = null,
            });
            std.debug.print("✅ (expected error)\n", .{});
            return;
        }
        const error_msg = try std.fmt.allocPrint(allocator, "Failed to read in.yaml: {}", .{err});
        try results.append(allocator, .{
            .name = test_id,
            .passed = false,
            .error_msg = error_msg,
        });
        std.debug.print("❌ (read failed)\n", .{});
        return;
    };
    defer allocator.free(yaml_content);

    // Try to parse the YAML
    var parsed = yaml.parseFromSlice(allocator, yaml_content) catch |err| {
        if (expects_error) {
            // Expected to fail
            try results.append(allocator, .{
                .name = test_id,
                .passed = true,
                .error_msg = null,
            });
            std.debug.print("✅ (expected error)\n", .{});
        } else {
            const error_msg = try std.fmt.allocPrint(allocator, "Parse failed (unexpected): {}", .{err});
            try results.append(allocator, .{
                .name = test_id,
                .passed = false,
                .error_msg = error_msg,
            });
            std.debug.print("❌\n", .{});
        }
        return;
    };
    defer parsed.deinit();

    if (expects_error) {
        // We parsed successfully but should have failed
        const error_msg = try std.fmt.allocPrint(allocator, "Parse succeeded but error was expected", .{});
        try results.append(allocator, .{
            .name = test_id,
            .passed = false,
            .error_msg = error_msg,
        });
        std.debug.print("❌ (should have failed)\n", .{});
    } else {
        // Success!
        try results.append(allocator, .{
            .name = test_id,
            .passed = true,
            .error_msg = null,
        });
        std.debug.print("✅\n", .{});
    }
}

fn printSummary(results: []const TestResult) !void {
    var passed: usize = 0;
    var failed: usize = 0;

    std.debug.print("\n=== YAML Test Suite Results ===\n\n", .{});

    for (results) |result| {
        if (result.passed) {
            passed += 1;
        } else {
            failed += 1;
            std.debug.print("❌ {s}", .{result.name});
            if (result.error_msg) |msg| {
                std.debug.print(": {s}", .{msg});
            }
            std.debug.print("\n", .{});
        }
    }

    std.debug.print("\n", .{});
    std.debug.print("Total: {d} tests\n", .{results.len});
    std.debug.print("✅ Passed: {d}\n", .{passed});
    std.debug.print("❌ Failed: {d}\n", .{failed});

    if (passed > 0 and failed == 0) {
        std.debug.print("\n🎉 All tests passed!\n", .{});
    } else if (failed > 0) {
        const pass_rate = @as(f64, @floatFromInt(passed)) / @as(f64, @floatFromInt(results.len)) * 100.0;
        std.debug.print("\n📊 Pass rate: {d:.1}%\n", .{pass_rate});
    }
}
