const std = @import("std");
const testing = std.testing;
const yaml = @import("yaml");
const parseFromSlice = yaml.parseFromSlice;
const Value = yaml.Value;
const null_key = Value{ .null = {} };

test "parse null values" {
    {
        var parsed = try parseFromSlice(testing.allocator, "null");
        defer parsed.deinit();
        try testing.expect(parsed.value.isNull());
    }

    {
        var parsed = try parseFromSlice(testing.allocator, "~");
        defer parsed.deinit();
        try testing.expect(parsed.value.isNull());
    }

    {
        var parsed = try parseFromSlice(testing.allocator, "");
        defer parsed.deinit();
        try testing.expect(parsed.value.isNull());
    }
}

test "parse boolean values" {
    {
        var parsed = try parseFromSlice(testing.allocator, "true");
        defer parsed.deinit();
        try testing.expectEqual(true, parsed.value.asBool().?);
    }

    {
        var parsed = try parseFromSlice(testing.allocator, "false");
        defer parsed.deinit();
        try testing.expectEqual(false, parsed.value.asBool().?);
    }
}

test "parse integers" {
    {
        var parsed = try parseFromSlice(testing.allocator, "42");
        defer parsed.deinit();
        try testing.expectEqual(@as(i64, 42), parsed.value.asInt().?);
    }

    {
        var parsed = try parseFromSlice(testing.allocator, "-17");
        defer parsed.deinit();
        try testing.expectEqual(@as(i64, -17), parsed.value.asInt().?);
    }

    {
        var parsed = try parseFromSlice(testing.allocator, "0o755");
        defer parsed.deinit();
        try testing.expectEqual(@as(i64, 493), parsed.value.asInt().?);
    }

    {
        var parsed = try parseFromSlice(testing.allocator, "0xFF");
        defer parsed.deinit();
        try testing.expectEqual(@as(i64, 255), parsed.value.asInt().?);
    }
}

test "parse floats" {
    {
        var parsed = try parseFromSlice(testing.allocator, "3.14");
        defer parsed.deinit();
        try testing.expectEqual(@as(f64, 3.14), parsed.value.asFloat().?);
    }

    {
        var parsed = try parseFromSlice(testing.allocator, ".inf");
        defer parsed.deinit();
        try testing.expectEqual(std.math.inf(f64), parsed.value.asFloat().?);
    }

    {
        var parsed = try parseFromSlice(testing.allocator, "-.inf");
        defer parsed.deinit();
        try testing.expectEqual(-std.math.inf(f64), parsed.value.asFloat().?);
    }

    {
        var parsed = try parseFromSlice(testing.allocator, ".nan");
        defer parsed.deinit();
        try testing.expect(std.math.isNan(parsed.value.asFloat().?));
    }
}

test "parse strings" {
    {
        var parsed = try parseFromSlice(testing.allocator, "hello");
        defer parsed.deinit();
        try testing.expectEqualStrings("hello", parsed.value.asString().?);
    }

    {
        var parsed = try parseFromSlice(testing.allocator, "'it''s'");
        defer parsed.deinit();
        try testing.expectEqualStrings("it's", parsed.value.asString().?);
    }

    {
        var parsed = try parseFromSlice(testing.allocator, "\"line1\\nline2\"");
        defer parsed.deinit();
        try testing.expectEqualStrings("line1\nline2", parsed.value.asString().?);
    }
}

test "parse sequences" {
    const input = "- a\n- b\n- c";
    var parsed = try parseFromSlice(testing.allocator, input);
    defer parsed.deinit();

    const seq = parsed.value.asSequence();
    try testing.expect(seq != null);
    try testing.expectEqual(@as(usize, 3), seq.?.items.len);
    try testing.expectEqualStrings("a", seq.?.items[0].asString().?);
    try testing.expectEqualStrings("b", seq.?.items[1].asString().?);
    try testing.expectEqualStrings("c", seq.?.items[2].asString().?);
}

test "parse mappings" {
    const input = "key1: value1\nkey2: value2";
    var parsed = try parseFromSlice(testing.allocator, input);
    defer parsed.deinit();

    const map = parsed.value.asMapping();
    try testing.expect(map != null);
    try testing.expectEqual(@as(usize, 2), map.?.count());

    const val1 = map.?.get("key1");
    try testing.expect(val1 != null);
    try testing.expectEqualStrings("value1", val1.?.asString().?);

    const val2 = map.?.get("key2");
    try testing.expect(val2 != null);
    try testing.expectEqualStrings("value2", val2.?.asString().?);
}

test "parse nested structures" {
    const input =
        \\person:
        \\  name: John
        \\  age: 30
        \\  hobbies:
        \\    - reading
        \\    - coding
    ;
    var parsed = try parseFromSlice(testing.allocator, input);
    defer parsed.deinit();

    const root_map = parsed.value.asMapping();
    try testing.expect(root_map != null);

    var person = root_map.?.get("person");
    try testing.expect(person != null);

    var person_map = person.?.asMapping();
    try testing.expect(person_map != null);

    const name = person_map.?.get("name");
    try testing.expect(name != null);
    try testing.expectEqualStrings("John", name.?.asString().?);

    const age = person_map.?.get("age");
    try testing.expect(age != null);
    try testing.expectEqual(@as(i64, 30), age.?.asInt().?);

    var hobbies = person_map.?.get("hobbies");
    try testing.expect(hobbies != null);

    const hobbies_seq = hobbies.?.asSequence();
    try testing.expect(hobbies_seq != null);
    try testing.expectEqual(@as(usize, 2), hobbies_seq.?.items.len);
}

test "parse flow sequence" {
    const input = "[1, 2, 3]";
    var parsed = try parseFromSlice(testing.allocator, input);
    defer parsed.deinit();

    const seq = parsed.value.asSequence();
    try testing.expect(seq != null);
    try testing.expectEqual(@as(usize, 3), seq.?.items.len);
    try testing.expectEqual(@as(i64, 1), seq.?.items[0].asInt().?);
    try testing.expectEqual(@as(i64, 2), seq.?.items[1].asInt().?);
    try testing.expectEqual(@as(i64, 3), seq.?.items[2].asInt().?);
}

test "parse flow mapping" {
    const input = "{a: 1, b: 2}";
    var parsed = try parseFromSlice(testing.allocator, input);
    defer parsed.deinit();

    const map = parsed.value.asMapping();
    try testing.expect(map != null);
    try testing.expectEqual(@as(usize, 2), map.?.count());
}

test "parse with document markers" {
    const input = "---\nfoo: bar";
    var parsed = try parseFromSlice(testing.allocator, input);
    defer parsed.deinit();

    const map = parsed.value.asMapping();
    try testing.expect(map != null);
    try testing.expectEqual(@as(usize, 1), map.?.count());
}

test "parse quoted scalars as strings" {
    const input =
        \\double: "200"
        \\single: 'true'
        \\tagged: !!int "7"
        \\plain: 200
    ;
    var parsed = try parseFromSlice(testing.allocator, input);
    defer parsed.deinit();

    const map = parsed.value.asMapping().?;
    try testing.expectEqualStrings("200", map.get("double").?.asString().?);
    try testing.expectEqualStrings("true", map.get("single").?.asString().?);
    try testing.expectEqual(@as(i64, 7), map.get("tagged").?.asInt().?);
    try testing.expectEqual(@as(i64, 200), map.get("plain").?.asInt().?);
}

test "parse an empty mapping value followed by a less-indented key" {
    var parsed = try parseFromSlice(testing.allocator,
        \\exporters:
        \\  logging:
        \\service:
        \\  pipelines: x
        \\
    );
    defer parsed.deinit();

    const root = parsed.value.mapping;
    try testing.expectEqual(2, root.count());
    try testing.expect(root.get("exporters").?.mapping.get("logging").?.isNull());
    try testing.expectEqualStrings("x", root.get("service").?.mapping.get("pipelines").?.asString().?);
}

test "parse an empty mapping value at the end of the document" {
    var parsed = try parseFromSlice(testing.allocator, "a: 1\nb:\n");
    defer parsed.deinit();

    try testing.expectEqual(2, parsed.value.mapping.count());
    try testing.expect(parsed.value.mapping.get("b").?.isNull());
}

test "parse a document holding only markers as null" {
    for ([_][]const u8{ "...\n", "# comment\n...\n", "---\n...\n", "---\n---\n" }) |input| {
        var parsed = try parseFromSlice(testing.allocator, input);
        defer parsed.deinit();
        try testing.expect(parsed.value.isNull());
    }
}

test "parse a flow mapping value adjacent to a quoted key" {
    var parsed = try parseFromSlice(testing.allocator,
        \\[ { "a":b }, { 'c'::d }, { "e" # comment
        \\  :f } ]
    );
    defer parsed.deinit();

    const seq = parsed.value.sequence.items;
    try testing.expectEqualStrings("b", seq[0].mapping.get("a").?.asString().?);
    try testing.expectEqualStrings(":d", seq[1].mapping.get("c").?.asString().?);
    try testing.expectEqualStrings("f", seq[2].mapping.get("e").?.asString().?);
}

test "parse empty flow mapping values" {
    var parsed = try parseFromSlice(testing.allocator, "{ a: , b: 1, c: }");
    defer parsed.deinit();

    const map = parsed.value.mapping;
    try testing.expectEqual(3, map.count());
    try testing.expect(map.get("a").?.isNull());
    try testing.expectEqual(@as(i64, 1), map.get("b").?.asInt().?);
    try testing.expect(map.get("c").?.isNull());
}

test "parse single pair mappings in a flow sequence" {
    var parsed = try parseFromSlice(testing.allocator, "[a: 1, \"b\" : c, d: , e]");
    defer parsed.deinit();

    const seq = parsed.value.sequence.items;
    try testing.expectEqual(4, seq.len);
    try testing.expectEqual(@as(i64, 1), seq[0].mapping.get("a").?.asInt().?);
    try testing.expectEqualStrings("c", seq[1].mapping.get("b").?.asString().?);
    try testing.expect(seq[2].mapping.get("d").?.isNull());
    try testing.expectEqualStrings("e", seq[3].asString().?);
}

test "reject a flow sequence pair whose key and colon are on different lines" {
    for ([_][]const u8{ "[ key\n  : value ]", "[ \"key\"\n  :value ]" }) |input| {
        try testing.expectError(error.InvalidSyntax, parseFromSlice(testing.allocator, input));
    }
}

test "parse dashes and dots not forming a document marker as plain scalars" {
    var parsed = try parseFromSlice(testing.allocator, "- ---word\n- ...x\n- a ---\n");
    defer parsed.deinit();

    const seq = parsed.value.sequence.items;
    try testing.expectEqualStrings("---word", seq[0].asString().?);
    try testing.expectEqualStrings("...x", seq[1].asString().?);
    try testing.expectEqualStrings("a ---", seq[2].asString().?);

    var top = try parseFromSlice(testing.allocator, "---word\n");
    defer top.deinit();
    try testing.expectEqualStrings("---word", top.value.asString().?);
}

test "parse a document after directives" {
    var parsed = try parseFromSlice(testing.allocator, "%YAML 1.2\n%TAG !e! tag:example.com,2000:\n---\na: 1\n");
    defer parsed.deinit();

    try testing.expectEqual(@as(i64, 1), parsed.value.mapping.get("a").?.asInt().?);
}

test "resolve tags through %TAG handles" {
    {
        // A handle mapped to the YAML core prefix keeps the core types.
        var parsed = try parseFromSlice(testing.allocator, "%TAG !y! tag:yaml.org,2002:\n---\n[!y!int \"7\", !y!str 8]\n");
        defer parsed.deinit();
        try testing.expectEqual(@as(i64, 7), parsed.value.sequence.items[0].asInt().?);
        try testing.expectEqualStrings("8", parsed.value.sequence.items[1].asString().?);
    }
    {
        // Redefining !! takes it away from the core types.
        var parsed = try parseFromSlice(testing.allocator, "%TAG !! tag:example.com,2000:app/\n---\n!!int 1 - 3\n");
        defer parsed.deinit();
        try testing.expectEqualStrings("1 - 3", parsed.value.asString().?);
    }
}

test "a tag on a collection or a key does not leak into later scalars" {
    var parsed = try parseFromSlice(testing.allocator,
        \\- !shape
        \\  a: &x 1
        \\  b: 0x10
        \\- !!str k: 2
        \\- !!seq [3]
        \\
    );
    defer parsed.deinit();

    const seq = parsed.value.sequence.items;
    try testing.expectEqual(@as(i64, 16), seq[0].mapping.get("b").?.asInt().?);
    try testing.expectEqual(@as(i64, 2), seq[1].mapping.get("k").?.asInt().?);
    try testing.expectEqual(@as(i64, 3), seq[2].sequence.items[0].asInt().?);
}

test "parse flow entries with missing keys, missing values and explicit keys" {
    var parsed = try parseFromSlice(testing.allocator,
        \\- { a, b:, ? c : 1, ? d, : e, ? }
        \\- [ : f, ? g : h ]
        \\
    );
    defer parsed.deinit();

    const map = parsed.value.sequence.items[0].mapping;
    try testing.expectEqual(5, map.count());
    try testing.expect(map.get("a").?.isNull());
    try testing.expect(map.get("b").?.isNull());
    try testing.expectEqual(@as(i64, 1), map.get("c").?.asInt().?);
    try testing.expect(map.get("d").?.isNull());
    // Both `: e` and `? ` have the empty key, so the later entry wins.
    try testing.expect(map.get(null_key).?.isNull());

    const pairs = parsed.value.sequence.items[1].sequence.items;
    try testing.expectEqualStrings("f", pairs[0].mapping.get(null_key).?.asString().?);
    try testing.expectEqualStrings("h", pairs[1].mapping.get("g").?.asString().?);
}

test "reject flow entries not separated by a comma" {
    for ([_][]const u8{ "{ foo: 1\n bar: 2 }", "[ \"a\" \"b\" ]", "{ \"a\" \"b\" }" }) |input| {
        try testing.expectError(error.UnexpectedToken, parseFromSlice(testing.allocator, input));
    }
}

test "fold line breaks in multi-line flow scalars" {
    var parsed = try parseFromSlice(testing.allocator,
        \\[ "a  
        \\    b", 'c
        \\
        \\    d', "e\
        \\    f", "g\t
        \\    h", i
        \\    j ]
    );
    defer parsed.deinit();

    const seq = parsed.value.sequence.items;
    try testing.expectEqualStrings("a b", seq[0].asString().?);
    try testing.expectEqualStrings("c\nd", seq[1].asString().?);
    try testing.expectEqualStrings("ef", seq[2].asString().?);
    try testing.expectEqualStrings("g\t h", seq[3].asString().?);
    try testing.expectEqualStrings("i j", seq[4].asString().?);
}

test "parse multi-line plain scalars in block context" {
    var parsed = try parseFromSlice(testing.allocator,
        \\a: b
        \\  c
        \\seq:
        \\- d
        \\  e # comment
        \\- k: f
        \\    g
        \\  l: m
        \\top: h
        \\
        \\  i
        \\last: j
        \\
    );
    defer parsed.deinit();

    const map = parsed.value.mapping;
    try testing.expectEqualStrings("b c", map.get("a").?.asString().?);
    const seq = map.get("seq").?.sequence.items;
    try testing.expectEqualStrings("d e", seq[0].asString().?);
    try testing.expectEqualStrings("f g", seq[1].mapping.get("k").?.asString().?);
    try testing.expectEqualStrings("m", seq[1].mapping.get("l").?.asString().?);
    try testing.expectEqualStrings("h\ni", map.get("top").?.asString().?);
    try testing.expectEqualStrings("j", map.get("last").?.asString().?);

    var top = try parseFromSlice(testing.allocator, "x\ny\n");
    defer top.deinit();
    try testing.expectEqualStrings("x y", top.value.asString().?);
}

test "parse explicit block mapping keys" {
    var parsed = try parseFromSlice(testing.allocator,
        \\? a
        \\? b
        \\: 1
        \\? "block"
        \\: - x
        \\  - y
        \\c: 2
        \\? d
        \\  e
        \\: f
        \\  g
        \\
    );
    defer parsed.deinit();

    const map = parsed.value.mapping;
    try testing.expectEqual(5, map.count());
    try testing.expect(map.get("a").?.isNull());
    try testing.expectEqual(@as(i64, 1), map.get("b").?.asInt().?);
    try testing.expectEqualStrings("y", map.get("block").?.sequence.items[1].asString().?);
    try testing.expectEqual(@as(i64, 2), map.get("c").?.asInt().?);
    try testing.expectEqualStrings("f g", map.get("d e").?.asString().?);
}

test "parse empty block mapping keys as null" {
    var top = try parseFromSlice(testing.allocator, ": a\n");
    defer top.deinit();
    try testing.expectEqualStrings("a", top.value.mapping.get(null_key).?.asString().?);

    var nested = try parseFromSlice(testing.allocator, "- :\n");
    defer nested.deinit();
    try testing.expect(nested.value.sequence.items[0].mapping.get(null_key).?.isNull());
}

test "parse anchors and tags on empty block nodes" {
    var parsed = try parseFromSlice(testing.allocator,
        \\- &a
        \\- !!str
        \\- k: &b
        \\  l: *b
        \\- !!null : v
        \\- ? &c
        \\  : *c
        \\
    );
    defer parsed.deinit();

    const seq = parsed.value.sequence.items;
    try testing.expectEqual(5, seq.len);
    try testing.expect(seq[0].isNull());
    try testing.expectEqualStrings("", seq[1].asString().?);
    try testing.expect(seq[2].mapping.get("k").?.isNull());
    try testing.expect(seq[2].mapping.get("l").?.isNull());
    try testing.expectEqualStrings("v", seq[3].mapping.get(null_key).?.asString().?);
    try testing.expect(seq[4].mapping.get(null_key).?.isNull());

    var root = try parseFromSlice(testing.allocator, "!\n");
    defer root.deinit();
    try testing.expectEqualStrings("", root.value.asString().?);
}

test "parse nested block sequences bounded by their column" {
    var parsed = try parseFromSlice(testing.allocator,
        \\- - a
        \\  - b
        \\- c:
        \\  - d
        \\- e
        \\
    );
    defer parsed.deinit();

    const seq = parsed.value.sequence.items;
    try testing.expectEqual(3, seq.len);
    try testing.expectEqualStrings("b", seq[0].sequence.items[1].asString().?);
    try testing.expectEqualStrings("d", seq[1].mapping.get("c").?.sequence.items[0].asString().?);
    try testing.expectEqualStrings("e", seq[2].asString().?);
}

test "anchor block mapping keys and allow ':' in anchor names" {
    var parsed = try parseFromSlice(testing.allocator,
        \\&k a: b
        \\c: *k
        \\&x: d: e
        \\f: *x:
        \\
    );
    defer parsed.deinit();

    const map = parsed.value.mapping;
    try testing.expectEqualStrings("a", map.get("c").?.asString().?);
    try testing.expectEqualStrings("d", map.get("f").?.asString().?);
}

test "reject tabs before a compact block collection" {
    for ([_][]const u8{ "-\t-\n", "- \t-\n", "?\tkey:\n", "? -\n:\t-\n" }) |input| {
        try testing.expectError(error.InvalidSyntax, parseFromSlice(testing.allocator, input));
    }

    // A tab may separate an indicator from a scalar.
    var parsed = try parseFromSlice(testing.allocator, "-\t-1\n");
    defer parsed.deinit();
    try testing.expectEqual(@as(i64, -1), parsed.value.sequence.items[0].asInt().?);
}

test "parse block scalars with indentation, chomping and folding" {
    var parsed = try parseFromSlice(testing.allocator,
        \\lit: |
        \\  a
        \\   b
        \\
        \\  c
        \\strip: |-
        \\  x
        \\
        \\keep: |+
        \\  y
        \\
        \\folded: >
        \\  one
        \\  two
        \\
        \\  three
        \\    indented
        \\  four
        \\explicit: |2
        \\   z
        \\seq:
        \\- !!str >-
        \\ w
        \\  v
        \\empty: |
        \\last: end
        \\
    );
    defer parsed.deinit();

    const map = parsed.value.mapping;
    try testing.expectEqualStrings("a\n b\n\nc\n", map.get("lit").?.asString().?);
    try testing.expectEqualStrings("x", map.get("strip").?.asString().?);
    try testing.expectEqualStrings("y\n\n", map.get("keep").?.asString().?);
    try testing.expectEqualStrings("one two\nthree\n  indented\nfour\n", map.get("folded").?.asString().?);
    try testing.expectEqualStrings(" z\n", map.get("explicit").?.asString().?);
    try testing.expectEqualStrings("w\n v", map.get("seq").?.sequence.items[0].asString().?);
    try testing.expectEqualStrings("", map.get("empty").?.asString().?);
    try testing.expectEqualStrings("end", map.get("last").?.asString().?);

    var root = try parseFromSlice(testing.allocator, "--- |\nfoo\n");
    defer root.deinit();
    try testing.expectEqualStrings("foo\n", root.value.asString().?);
}

test "decode every double-quoted escape" {
    var parsed = try parseFromSlice(testing.allocator,
        \\- "\0\a\b\t\n\v\f\r\e\ \"\/\\"
        \\- "\N\_\L\P"
        \\- "\x41\u263A\U0001F600"
        \\
    );
    defer parsed.deinit();

    const seq = parsed.value.sequence.items;
    try testing.expectEqualStrings("\x00\x07\x08\t\n\x0b\x0c\r\x1b \"/\\", seq[0].asString().?);
    try testing.expectEqualStrings("\u{85}\u{a0}\u{2028}\u{2029}", seq[1].asString().?);
    try testing.expectEqualStrings("A\u{263A}\u{1F600}", seq[2].asString().?);

    // A backslash before a literal tab escapes the tab.
    var tab = try parseFromSlice(testing.allocator, "\"a\\\tb\"");
    defer tab.deinit();
    try testing.expectEqualStrings("a\tb", tab.value.asString().?);

    try testing.expectError(error.InvalidSyntax, parseFromSlice(testing.allocator, "\"\\q\""));
    try testing.expectError(error.InvalidSyntax, parseFromSlice(testing.allocator, "\"\\x4\""));
}

test "resolve mapping keys like any other node" {
    var parsed = try parseFromSlice(testing.allocator,
        \\1: int
        \\"1": string
        \\true: bool
        \\~: tilde
        \\!!str 2: tagged
        \\{x: 1}: flow
        \\
    );
    defer parsed.deinit();

    const map = parsed.value.mapping;
    try testing.expectEqual(6, map.count());
    try testing.expectEqualStrings("int", map.get(Value.fromInt(1)).?.asString().?);
    try testing.expectEqualStrings("string", map.get("1").?.asString().?);
    try testing.expectEqualStrings("bool", map.get(Value.fromBool(true)).?.asString().?);
    try testing.expectEqualStrings("tilde", map.get(null_key).?.asString().?);
    try testing.expectEqualStrings("tagged", map.get("2").?.asString().?);
    // Insertion order is kept.
    try testing.expectEqual(@as(i64, 1), map.keys()[0].asInt().?);
    try testing.expectEqualStrings("x", map.keys()[5].mapping.keys()[0].asString().?);
}

test "parse sequences and mappings as mapping keys" {
    var parsed = try parseFromSlice(testing.allocator,
        \\? - a
        \\  - b
        \\: seq
        \\? c: d
        \\: map
        \\[e, f]: flow seq
        \\flow: { [g]: h, {i: j}: k }
        \\
    );
    defer parsed.deinit();

    const map = parsed.value.mapping;
    try testing.expectEqual(4, map.count());
    try testing.expectEqualStrings("b", map.keys()[0].sequence.items[1].asString().?);
    try testing.expectEqualStrings("seq", map.values()[0].asString().?);
    try testing.expectEqualStrings("d", map.keys()[1].mapping.get("c").?.asString().?);
    try testing.expectEqualStrings("map", map.values()[1].asString().?);
    try testing.expectEqualStrings("f", map.keys()[2].sequence.items[1].asString().?);
    try testing.expectEqualStrings("flow seq", map.values()[2].asString().?);
    const flow = map.get("flow").?.mapping;
    try testing.expectEqualStrings("g", flow.keys()[0].sequence.items[0].asString().?);
    try testing.expectEqualStrings("h", flow.values()[0].asString().?);
    try testing.expectEqualStrings("j", flow.keys()[1].mapping.get("i").?.asString().?);
    try testing.expectEqualStrings("k", flow.values()[1].asString().?);
}

test "reject a comment not separated from the token before it" {
    for ([_][]const u8{ "key: \"value\"# c\n", "[ a, b,#c\n]", "[ a ]#c\n", "block: ># c\n  scalar\n" }) |input| {
        try testing.expectError(error.InvalidSyntax, parseFromSlice(testing.allocator, input));
    }
    var parsed = try parseFromSlice(testing.allocator, "a#b # c\n");
    defer parsed.deinit();
    try testing.expectEqualStrings("a#b", parsed.value.asString().?);
}

test "reject content after the root node" {
    for ([_][]const u8{ "- a\n- b\ninvalid\n", "key: \"v\" trailing\n", "[ a ] ]\n", "- { y: z }- invalid\n" }) |input| {
        try testing.expectError(error.UnexpectedToken, parseFromSlice(testing.allocator, input));
    }
    var parsed = try parseFromSlice(testing.allocator, "a: b\n...\n---\nc\n");
    defer parsed.deinit();
    try testing.expectEqualStrings("b", parsed.value.asMapping().?.get("a").?.asString().?);
}

test "reject empty flow entries" {
    for ([_][]const u8{ "[ , a ]", "[ a, , ]", "{ , a: b }", "{ a: b, , }" }) |input| {
        try testing.expectError(error.UnexpectedToken, parseFromSlice(testing.allocator, input));
    }
    var parsed = try parseFromSlice(testing.allocator, "[ a, b, ]");
    defer parsed.deinit();
    try testing.expectEqual(@as(usize, 2), parsed.value.asSequence().?.items.len);
}

test "block scalar indicator on its own line is indented from its key" {
    var parsed = try parseFromSlice(testing.allocator, "folded:\n   !foo\n  >1\n value\n");
    defer parsed.deinit();
    try testing.expectEqualStrings("value\n", parsed.value.asMapping().?.get("folded").?.asString().?);
}

test "reject malformed quoted scalars" {
    for ([_][]const u8{ "key: \"open\n", "'\n...\n'", "\"\n---\n\"", "quoted: \"a\nb\"", "foo: \"bar\n\tbaz\"" }) |input| {
        try testing.expectError(error.InvalidSyntax, parseFromSlice(testing.allocator, input));
    }
    var parsed = try parseFromSlice(testing.allocator, "quoted: \"a\n b\"");
    defer parsed.deinit();
    try testing.expectEqualStrings("a b", parsed.value.asMapping().?.get("quoted").?.asString().?);
}

test "reject flow content left of its owner, lone dashes and commas in tags" {
    for ([_][]const u8{ "flow: [a,\nb]", "- [\n\tfoo,\n foo\n ]", "[-]", "- !!str, x" }) |input| {
        try testing.expectError(error.InvalidSyntax, parseFromSlice(testing.allocator, input));
    }
    var parsed = try parseFromSlice(testing.allocator, "\t[\n\t]");
    defer parsed.deinit();
    try testing.expectEqual(@as(usize, 0), parsed.value.asSequence().?.items.len);
}

test "validate directives and every document in the stream" {
    for ([_][]const u8{
        "%YAML 1.2\n",
        "%YAML 1.2\n...\n",
        "%YAML 1.2\n%YAML 1.2\n---\n",
        "%YAML 1.2 foo\n---\n",
        "---\nkey: value\n%YAML 1.2\n---\n",
        "%TAG !p! tag:x:\n--- !p!A\na\n--- !p!B\nb\n",
        "---\na\n... invalid\n",
        "a\n---\n[b\n",
    }) |input| {
        try expectParseFailure(input);
    }
    var parsed = try parseFromSlice(testing.allocator, "%YAML 1.2\n---\na\n...\n%YAML 1.2\n---\nb\n");
    defer parsed.deinit();
    try testing.expectEqualStrings("a", parsed.value.asString().?);
}

test "reject misplaced block collections and properties" {
    for ([_][]const u8{
        "key: - a\n     - b",
        "a: b: c",
        "--- &x a: b",
        "a:\n\tb: c",
        "key1: &a v\nkey2: &b *a",
        "&x - a",
        "seq:\n&x\n- a",
        "key: &x\n!!map\n  a: b",
        "top: &a\n  &b v",
    }) |input| {
        try expectParseFailure(input);
    }
    var parsed = try parseFromSlice(testing.allocator, "a: &x 1\ntop: &m\n  *x : 2\n");
    defer parsed.deinit();
    var top = parsed.value.asMapping().?.get("top").?;
    try testing.expectEqual(@as(i64, 2), top.asMapping().?.get(Value{ .int = 1 }).?.asInt().?);
}

test "reject block scalars indented by tabs or below their leading empty lines" {
    for ([_][]const u8{ "foo: |\n\t\nbar: 1", "a: >\n   \n x\n" }) |input| {
        try testing.expectError(error.InvalidSyntax, parseFromSlice(testing.allocator, input));
    }
}

fn expectParseFailure(input: []const u8) !void {
    var parsed = parseFromSlice(testing.allocator, input) catch return;
    parsed.deinit();
    return error.TestExpectedError;
}
