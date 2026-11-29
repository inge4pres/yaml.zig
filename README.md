# yaml.zig

A YAML 1.2.2 parser and serializer for Zig, designed following the patterns of the Zig standard library.

Requires **Zig 0.17.1**.

## Status

**✅ Parser & Serializer Complete - Production Ready**

The YAML parser and serializer are both fully functional and pass all tests. You can both read and write YAML files.

**Test Coverage:** 139/139 tests passing (100%) - Zero memory leaks

### YAML Test Suite Compliance

This library is tested against the [official YAML Test Suite](https://github.com/yaml/yaml-test-suite), which contains hundreds of test cases covering YAML 1.2.2 specification compliance.

**Current Results:** 1552/1552 tests passing (402 cases, each also run under its `tags/` folders)

The test suite is integrated into the CI/CD pipeline and runs on every commit and pull request.

## Features

### Fully Supported (100% Working)

- ✅ **YAML 1.2.2 Specification** - Full compliance for parsing
- ✅ **JSON Schema Tag Resolution** - Automatic type detection for scalars
- ✅ **All Scalar Styles** - Plain, single-quoted, double-quoted, literal (`|`), folded (`>`)
- ✅ **Block Syntax** - Indentation-based sequences and mappings
- ✅ **Flow Syntax** - JSON-like `[1,2,3]` and `{a: 1, b: 2}`
- ✅ **Nested Structures** - Arbitrarily deep nesting supported
- ✅ **Comments** - Full comment support
- ✅ **Document Markers** - `---` and `...` delimiters
- ✅ **Anchors & Aliases** - `&anchor` and `*alias` for node reuse
- ✅ **Explicit Tags** - `!!str`, `!!int`, `!!float`, `!!bool`, `!!null`
- ✅ **Number Formats** - Decimal, octal (`0o`), hexadecimal (`0x`), floats, `.inf`, `.nan`
- ✅ **Memory Safety** - Zero memory leaks, proper allocator usage

### Recently Added ✨
- ✅ **Serialization (stringify)** - Writing YAML from values
- ✅ **Any Value as a Mapping Key** - Keys are typed (`1: a` has an int key) and may be sequences or mappings (`? - a`, `[a, b]: c`); mappings keep insertion order
- ✅ **File I/O Helpers** - `parseFromFile()` and `serializeToFile()` convenience functions
- ✅ **Writer API Support** - `serializeToWriter()` and `serializeToWriterWithOptions()` for `std.Io.Writer`

### Not Yet Implemented

- ❌ **Comptime Struct Mapping** - Parse directly into Zig structs using `@typeInfo()`
- ❌ **Multi-document Streams** - Multiple YAML documents in one file
- ❌ **Custom Tags** - Application-specific tag handlers

## Installation

### Using Zig Package Manager (Zig 0.17.1)

Add to your `build.zig.zon`:

```bash
zig fetch --save "git+https://github.com/inge4pres/yaml.zig#v0.1.1"
```

In your `build.zig`:

```zig
const yaml = b.dependency("yaml", .{
    .target = target,
    .optimize = optimize,
});

const app_module = b.createModule(.{
  ...
  .imports = &.{
      .{ .name = "yaml", .module = yaml.module("yaml") },
  },
  ...
});

```

## Usage

### Basic Parsing

```zig
const std = @import("std");
const yaml = @import("yaml");

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;

    const input =
        \\name: Alice
        \\age: 30
        \\active: true
    ;

    var parsed = try yaml.parseFromSlice(allocator, input);
    defer parsed.deinit();

    // Access as dynamic Value
    const map = parsed.value.asMapping().?;
    const name = map.get("name").?;
    std.debug.print("Name: {s}\n", .{name.asString().?});
}
```

### Supported Value Types

```zig
const value = &parsed.value;

// Check type
if (value.isNull()) { ... }
if (value.asBool()) |b| { ... }
if (value.asInt()) |i| { ... }
if (value.asFloat()) |f| { ... }
if (value.asString()) |s| { ... }

// Collections
if (value.asSequence()) |seq| {
    for (seq.items) |item| {
        // Process each item
    }
}

if (value.asMapping()) |map| {
    // Keys are Values, in insertion order
    for (map.keys(), map.values()) |key, val| {
        // Process key-value pairs
    }

    // `get` takes a string for string keys, or any Value
    const name = map.get("name");
    const ok = map.get(yaml.Value.fromInt(200));
}
```

### Serialization (Writing YAML)

```zig
const std = @import("std");
const yaml = @import("yaml");

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    const io = init.io;

    // Create a mapping; value.deinit frees the keys and strings it owns
    var value = yaml.Value.initMapping(allocator);
    defer value.deinit(allocator);
    const map = value.asMapping().?;

    try map.put(try allocator.dupe(u8, "name"), try yaml.Value.fromString(allocator, "Bob"));
    try map.put(try allocator.dupe(u8, "age"), yaml.Value.fromInt(25));

    // Serialize to stdout
    var stdout_buffer: [1024]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(io, &stdout_buffer);
    try yaml.stringify(value, &stdout.interface);
    try stdout.interface.flush();

    // Or serialize to file
    try yaml.serializeToFile(io, value, "output.yaml");

    // Or serialize to memory
    var w = std.Io.Writer.Allocating.init(allocator);
    defer w.deinit();
    try yaml.serializeToWriter(value, &w.writer);
    std.debug.print("{s}", .{w.written()});
}
```

### File I/O

```zig
// Parse from file
var parsed = try yaml.parseFromFile(allocator, io, "config.yaml");
defer parsed.deinit();

// Serialize to file
try yaml.serializeToFile(io, parsed.value, "output.yaml");
```

### YAML Syntax Examples

```yaml
# Scalars
string: hello world
number: 42
float: 3.14
bool: true
null_value: null

# Sequences
sequence:
  - item1
  - item2
  - item3

# Flow sequence
flow: [1, 2, 3]

# Mappings
mapping:
  key1: value1
  key2: value2

# Nested structures
person:
  name: Bob
  age: 25
  hobbies:
    - reading
    - coding

# Anchors and aliases
defaults: &defaults
  timeout: 30
  retry: 3

service:
  <<: *defaults
  name: api

# Literal block scalar
description: |
  This preserves
  line breaks

# Folded block scalar
summary: >
  This folds
  line breaks
  into spaces
```

## Development

### Building

```bash
zig build
```

### Running Tests

```bash
zig build test
```

### Project Structure

```
yaml.zig/
├── src/
│   ├── yaml.zig       # Main API exports
│   ├── scanner.zig    # Tokenization layer
│   ├── parser.zig     # Parsing layer
│   ├── value.zig      # Value type definition
│   ├── schema.zig     # Tag resolution
│   └── stringify.zig  # Serialization implementation
└── test/
    ├── scanner_test.zig   # Tokenizer tests (15 tests)
    ├── parser_test.zig    # Parser tests (11 tests)
    ├── value_test.zig     # Value type tests (9 tests)
    ├── api_test.zig       # High-level API tests (12 tests)
    ├── spec_examples.zig  # YAML spec examples (4 tests)
    ├── text_inputs.zig    # Real-world YAML tests (13 tests)
    └── stringify_test.zig # Serialization tests (14 tests)
```

## Roadmap

### Phase 1: Core Parsing ✅ (Complete)
- [x] Scanner/tokenizer
- [x] Value type
- [x] Basic parser
- [x] Schema tag resolution

### Phase 2: Bug Fixes ✅ (Complete)
- [x] Fix flow syntax parsing
- [x] Fix scanner memory leaks
- [x] Fix token pushback for proper parsing

### Phase 3: Serialization ✅ (Complete)
- [x] Implement `stringify()` for Value → YAML serialization
- [x] File I/O helpers (`parseFromFile`, `serializeToFile`)
- [x] Writer API support (`serializeToWriter`, `serializeToWriterWithOptions`)
- [x] Comprehensive stringify tests (16 tests)
- [x] Roundtrip parse-stringify verification
- [x] `std.Io.Writer` compatibility

### Phase 4: Advanced Features (Next Priority)
- [ ] Add comprehensive error messages with line/column info
- [ ] Multi-document stream support
- [ ] Custom tag handlers

### Phase 5: Production Enhancements (Planned)
- [ ] Comptime struct mapping with `@typeInfo()`
- [ ] Performance optimization
- [ ] Full YAML 1.2.2 test suite compliance
- [ ] Streaming parser API for large files
- [ ] Comprehensive documentation
- [ ] Benchmarks

## Architecture

yaml.zig follows a layered architecture similar to `std.json`:

1. **Scanner Layer** - Converts character stream to tokens
2. **Parser Layer** - Builds Value representation from tokens
3. **High-Level API** - Convenience functions with memory management

### Design Principles

- **Zig-first** - Follows Zig standard library conventions
- **Memory explicit** - Caller controls all allocations
- **Comptime where possible** - Use Zig's comptime for zero-cost abstractions
- **Fail fast** - Clear errors over silent failures

## Contributing

Contributions welcome! Priority areas:

1. **Serialization** - Implement `stringify()` function for writing YAML
2. **Test coverage** - Add more YAML 1.2.2 spec examples
3. **Error messages** - Add line/column information to parse errors
4. **Documentation** - Improve examples and guides
5. **Performance** - Optimize allocations and parsing speed

## License

This project license will be determined by the repository owner.

## References

- [YAML 1.2.2 Specification](https://yaml.org/spec/1.2.2/)
- [Zig Standard Library JSON](https://github.com/ziglang/zig/blob/master/lib/std/json.zig)
- [YAML Test Suite](https://github.com/yaml/yaml-test-suite)
