//! 命令行参数解析器
//!
//! 这是一个基于类型模板的命令行参数解析器
//!
//! 支持的参数形式：
//! 1. **普通位置参数**：使用元组类型进行声明
//! 2. **选项参数**： 布尔值
//! 3. **含参选项参数**：结构体字段、枚举字段
//! 4. **子命令**：联合体

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const log = std.log.scoped(.CLIParser);

pub const Error = error{ParserError} || Allocator.Error;

pub const Diagnosis = struct {
    allocator: Allocator,

    pub fn init(allocator: Allocator) Diagnosis {
        return .{
            .allocator = allocator,
        };
    }
};

pub const Config = struct {
    /// 该分割符之后的参数会被原样捕获
    dilimiter: [:0]const u8 = "--",
    short_prefix: [:0]const u8 = "-",
    long_prefix: [:0]const u8 = "--",
    assgin: [:0]const u8 = "=",
    comptime position_field: [:0]const u8 = "_",
    comptime alias_table: [:0]const u8 = "alias",
    comptime ignore_subcmd: [:0]const u8 = "_",
    default_base: u8 = 10,
    diag: ?*Diagnosis = null,
};

pub fn CLIParser(comptime T: type) type {
    return struct {
        const Self = @This();

        args: []const [:0]const u8,
        used: []bool,

        pub const Iterator = struct {
            ref: *Self,
            p: usize,

            pub const Item = struct {
                arg: [:0]const u8,
                used: *bool,
                index: usize,
            };

            pub fn next(self: *Iterator) ?Item {
                while (self.p < self.ref.args.len) {
                    defer self.p += 1;
                    if (!self.ref.used[self.p]) {
                        return .{
                            .arg = self.ref.args[self.p],
                            .used = &self.ref.used[self.p],
                            .index = self.p,
                        };
                    }
                }
                return null;
            }
        };

        pub fn iterator(self: *Self) Iterator {
            return .{
                .ref = self,
                .p = 0,
            };
        }

        pub fn init(allocator: Allocator, args: []const [:0]const u8) !Self {
            const used = try allocator.alloc(bool, args.len);
            @memset(used, false);
            return .{
                .args = args,
                .used = used,
            };
        }

        pub fn deinit(self: *Self, allocator: Allocator) void {
            allocator.free(self.used);
            self.* = undefined;
        }

        const Result = struct {
            payload: T,
            capture: ?[]const [:0]const u8,
        };

        pub fn parse(self: *Self, allocator: Allocator, config: Config) Error!Result {
            const capture, const end =
                for (self.args, 0..) |arg, i| {
                    if (std.mem.eql(u8, arg, config.dilimiter)) {
                        break .{ self.args[i + 1 ..], i };
                    }
                } else .{ null, null };
            if (end) |pos| @memset(self.used[pos..], true);

            return .{
                .payload = try self.parseFrom(allocator, T, config),
                .capture = capture,
            };
        }

        fn parseFrom(self: *Self, allocator: Allocator, comptime U: type, config: Config) Error!U {
            const copy = try allocator.alloc(bool, self.used.len);
            defer allocator.free(copy);
            @memcpy(copy, self.used);
            errdefer @memcpy(self.used, copy);

            switch (@typeInfo(U)) {
                .void => return {},
                .pointer => return try self.parseFromPointer(U, config),
                .int => return try self.parseFromInt(U, config),
                .float => return try self.parseFromFloat(U, config),
                .bool => return try self.parseFromBool(config),
                .@"enum" => return try self.parseFromEnum(U, config),
                .@"struct" => |info| if (info.is_tuple) {
                    return try self.parseFromTuple(allocator, U, config);
                } else {
                    return try self.parseFromStruct(allocator, U, config);
                },
                .optional => return try self.parseFromOptional(allocator, U, config),
                .@"union" => return try self.parseFromUnion(allocator, U, config),
                else => @compileError("Unsupport type '" ++ @typeName(U) ++ "'."),
            }
        }

        fn parseFromPointer(self: *Self, comptime Pointer: type, config: Config) Error!Pointer {
            _ = config;
            const info = @typeInfo(Pointer).pointer;
            if (info.child == u8) {
                if (!info.attrs.@"const") {
                    @compileError("String pointers must be constant pointers.");
                }
                var iter = self.iterator();
                if (iter.next()) |value| {
                    defer value.used.* = true;
                    return @ptrCast(@alignCast(value.arg));
                } else {
                    return Error.ParserError;
                }
            } else @compileError(
                "Only string pointers are supported, " ++
                    "please use 'usize' for other pointers.",
            );
        }

        fn parseFromInt(self: *Self, comptime Int: type, config: Config) Error!Int {
            var iter = self.iterator();
            if (iter.next()) |value| {
                value.used.* = true;
                return parseInt(Int, value.arg, config.default_base) catch {
                    return Error.ParserError;
                };
            } else {
                return Error.ParserError;
            }
        }

        fn parseFromFloat(self: *Self, comptime Float: type, config: Config) Error!Float {
            _ = config;
            var iter = self.iterator();
            if (iter.next()) |value| {
                value.used.* = true;
                return std.fmt.parseFloat(Float, value.arg) catch {
                    return Error.ParserError;
                };
            } else {
                return Error.ParserError;
            }
        }

        fn parseFromBool(self: *Self, config: Config) Error!bool {
            _ = config;
            var iter = self.iterator();
            if (iter.next()) |value| {
                value.used.* = true;
                if (std.mem.eql(u8, value.arg, "true")) {
                    return true;
                } else if (std.mem.eql(u8, value.arg, "false")) {
                    return false;
                } else {
                    return Error.ParserError;
                }
            } else {
                return Error.ParserError;
            }
        }

        fn parseFromEnum(self: *Self, comptime Enum: type, config: Config) Error!Enum {
            _ = config;
            const info = @typeInfo(Enum).@"enum";
            var iter = self.iterator();
            if (iter.next()) |value| {
                value.used.* = true;
                inline for (info.field_names) |name| {
                    if (std.mem.eql(u8, value.arg, name)) {
                        return @field(Enum, name);
                    }
                } else {
                    return Error.ParserError;
                }
            } else {
                return Error.ParserError;
            }
        }

        fn parseFromTuple(self: *Self, allocator: Allocator, comptime Tuple: type, config: Config) Error!Tuple {
            const info = @typeInfo(Tuple).@"struct";
            var result: Tuple = undefined;
            inline for (info.field_types, 0..) |F, i| {
                result[i] = try self.parseFrom(allocator, F, config);
            }
            return result;
        }

        fn parseFromOptional(self: *Self, allocator: Allocator, comptime Optional: type, config: Config) Error!Optional {
            const info = @typeInfo(Optional).optional;
            return self.parseFrom(allocator, info.child, config) catch return null;
        }

        fn parseFromStruct(self: *Self, allocator: Allocator, comptime Struct: type, config: Config) Error!Struct {
            const info = @typeInfo(Struct).@"struct";
            const set: std.StaticStringMap(void) = .initComptime(.{
                .{ config.position_field, {} },
            });
            var result: Struct = undefined;
            inline for (info.field_names, info.field_types) |name, F| if (!set.has(name)) {
                const long_name = try std.mem.concat(allocator, u8, &.{ config.long_prefix, name });
                const long_assgin_prefix = try std.mem.concat(allocator, u8, &.{ long_name, config.assgin });
                const short_name: ?[]u8, const short_assgin_prefix: ?[]u8 = blk: {
                    const Alias = @TypeOf(@field(Struct, config.alias_table));
                    if (@hasDecl(Struct, config.alias_table) and @hasField(Alias, name)) {
                        const short_name = try std.mem.concat(allocator, u8, &.{
                            config.short_prefix,
                            @field(@field(Struct, config.alias_table), name),
                        });
                        const short_assgin_prefix = try std.mem.concat(allocator, u8, &.{ short_name, config.assgin });
                        break :blk .{ short_name, short_assgin_prefix };
                    }
                    break :blk .{ null, null };
                };
                defer {
                    allocator.free(long_name);
                    allocator.free(long_assgin_prefix);
                    if (short_name) |sname| allocator.free(sname);
                    if (short_assgin_prefix) |prefix| allocator.free(prefix);
                }

                var iter = self.iterator();
                var is_current_value = false;
                var found = false;
                while (iter.next()) |value| {
                    if (is_current_value) {
                        var parser: CLIParser(F) = try .init(allocator, self.args[value.index..]);
                        defer parser.deinit(allocator);
                        @field(result, name) = (try parser.parse(allocator, config)).payload;
                        @memcpy(self.used[value.index..], parser.used);
                        found = true;
                        break;
                    }
                    if (std.mem.cutPrefix(u8, value.arg, long_assgin_prefix)) |arg| {
                        const argv = try allocator.dupeSentinel(u8, arg, 0);
                        defer allocator.free(argv);
                        var parser: CLIParser(F) = try .init(allocator, &.{argv});
                        defer parser.deinit(allocator);
                        @field(result, name) = (try parser.parse(allocator, config)).payload;
                        value.used.* = true;
                        found = true;
                        break;
                    }
                    if (std.mem.eql(u8, value.arg, long_name)) {
                        is_current_value = true;
                        value.used.* = true;
                        continue;
                    }
                    if (short_assgin_prefix) |prefix| {
                        if (std.mem.cutPrefix(u8, value.arg, prefix)) |arg| {
                            const argv = try allocator.dupeSentinel(u8, arg, 0);
                            defer allocator.free(argv);
                            var parser: CLIParser(F) = try .init(allocator, &.{argv});
                            defer parser.deinit(allocator);
                            @field(result, name) = (try parser.parse(allocator, config)).payload;
                            value.used.* = true;
                            found = true;
                            break;
                        }
                    }
                    if (short_name) |sname| {
                        if (std.mem.eql(u8, value.arg, sname)) {
                            is_current_value = true;
                            value.used.* = true;
                            continue;
                        }
                    }
                }
                if (!found) {
                    @field(result, name) =
                        if (@typeInfo(@FieldType(Struct, name)) == .optional)
                            null
                        else
                            return Error.ParserError;
                }
            };
            if (@hasField(Struct, config.position_field)) {
                @field(result, config.position_field) =
                    try self.parseFromTuple(allocator, @FieldType(Struct, config.position_field), config);
            }
            return result;
        }

        fn parseFromUnion(self: *Self, allocator: Allocator, comptime Union: type, config: Config) Error!Union {
            const info = @typeInfo(Union).@"union";
            const set: std.StaticStringMap(void) = .initComptime(.{
                .{ config.ignore_subcmd, {} },
            });
            inline for (info.field_names, info.field_types) |name, F| {
                if (!set.has(name)) {
                    var iter = self.iterator();
                    if (iter.next()) |item| {
                        if (std.mem.eql(u8, item.arg, name)) {
                            item.used.* = true;
                            return @unionInit(Union, name, try self.parseFrom(allocator, F, config));
                        }
                    } else {
                        return Error.ParserError;
                    }
                }
            } else {
                if (@hasField(Union, config.ignore_subcmd) and @FieldType(Union, config.ignore_subcmd) == void) {
                    return @unionInit(Union, config.ignore_subcmd, {});
                } else {
                    return Error.ParserError;
                }
            }
        }
    };
}

fn parseInt(comptime T: type, buf: []const u8, default_base: u8) !T {
    const prefix_pos = std.mem.find(u8, buf, "#");
    if (prefix_pos) |pos| {
        const prefix_base = std.fmt.parseInt(u8, buf[0..pos], 10) catch return error.InvaildBase;
        return try std.fmt.parseInt(T, buf[pos + 1 ..], prefix_base);
    } else {
        return try std.fmt.parseInt(T, buf, default_base);
    }
}

test "remain args" {
    const T = struct {};
    const args: []const [:0]const u8 = &.{
        "a", "b", "c", "--", "d",
    };

    var cli: CLIParser(T) = try .init(std.testing.allocator, args);
    defer cli.deinit(std.testing.allocator);

    var iter = cli.iterator();

    try testing.expectEqualStrings("a", iter.next().?.arg);
    try testing.expectEqualStrings("b", iter.next().?.arg);
    try testing.expectEqualStrings("c", iter.next().?.arg);
    try testing.expectEqualStrings("--", iter.next().?.arg);
    try testing.expectEqualStrings("d", iter.next().?.arg);
    try testing.expectEqual(null, iter.next());

    const ret = try cli.parse(testing.allocator, .{});
    _ = ret;

    iter = cli.iterator();

    try testing.expectEqualStrings("a", iter.next().?.arg);
    try testing.expectEqualStrings("b", iter.next().?.arg);
    try testing.expectEqualStrings("c", iter.next().?.arg);
    try testing.expectEqual(null, iter.next());
}

test "parse strings" {
    const T = struct { []const u8, []const u8 };
    const args: []const [:0]const u8 = &.{
        "first", "second", "--", "third", "fourth", "fifth",
    };

    var cli: CLIParser(T) = try .init(std.testing.allocator, args);
    defer cli.deinit(std.testing.allocator);

    const result = try cli.parse(testing.allocator, .{});

    try testing.expectEqualStrings(args[0], result.payload[0]);
    try testing.expectEqualStrings(args[1], result.payload[1]);

    try testing.expectEqualStrings(args[3], result.capture.?[0]);
    try testing.expectEqualStrings(args[4], result.capture.?[1]);
    try testing.expectEqualStrings(args[5], result.capture.?[2]);
}

test "parse numbers" {
    const T = struct { u32, f32, usize };
    const args: []const [:0]const u8 = &.{ "42", "3.14", "16#ABCDEF00" };

    var cli: CLIParser(T) = try .init(std.testing.allocator, args);
    defer cli.deinit(std.testing.allocator);

    const result = try cli.parse(testing.allocator, .{});

    try testing.expectEqual(42, result.payload[0]);
    try testing.expectEqual(3.14, result.payload[1]);
    try testing.expectEqual(0xABCDEF00, result.payload[2]);
}

test "parse bools" {
    const T = struct { bool, bool };
    const args: []const [:0]const u8 = &.{ "true", "false" };

    var cli: CLIParser(T) = try .init(std.testing.allocator, args);
    defer cli.deinit(std.testing.allocator);

    const result = try cli.parse(testing.allocator, .{});

    try testing.expectEqual(true, result.payload[0]);
    try testing.expectEqual(false, result.payload[1]);
}

test "parse enums" {
    const E = enum {
        first,
        second,
        thrid,
    };
    const T = struct { E, E, E };
    const args: []const [:0]const u8 = &.{ "first", "thrid", "second" };
    var cli: CLIParser(T) = try .init(std.testing.allocator, args);
    defer cli.deinit(std.testing.allocator);

    const result = try cli.parse(testing.allocator, .{});

    try testing.expectEqual(E.first, result.payload[0]);
    try testing.expectEqual(E.thrid, result.payload[1]);
    try testing.expectEqual(E.second, result.payload[2]);
}

test "parse optionals" {
    const E = enum {
        first,
        second,
        thrid,
    };
    const T = struct { E, ?usize, ?E };
    const args: []const [:0]const u8 = &.{ "first", "thrid" };
    var cli: CLIParser(T) = try .init(std.testing.allocator, args);
    defer cli.deinit(std.testing.allocator);

    const result = try cli.parse(testing.allocator, .{});

    try testing.expectEqual(E.first, result.payload[0]);
    try testing.expectEqual(null, result.payload[1]);
    try testing.expectEqual(E.thrid, result.payload[2]);
}

test "parse structs" {
    const T = struct {
        _: struct { [:0]const u8 },
        output: [:0]const u8,

        pub const alias = .{
            .output = "o",
        };
    };
    const args: []const [:0]const u8 = &.{
        "/path/to/file", "-o", "/path/to/output", "other", "options", "--", "subcmds",
    };
    var cli: CLIParser(T) = try .init(testing.allocator, args);
    defer cli.deinit(testing.allocator);

    const result = try cli.parse(testing.allocator, .{});

    try testing.expectEqualStrings(args[0], result.payload._[0]);
    try testing.expectEqualStrings(args[2], result.payload.output);
    try testing.expectEqualStrings(args[6], result.capture.?[0]);

    var iter = cli.iterator();
    try testing.expectEqualStrings("other", iter.next().?.arg);
    try testing.expectEqualStrings("options", iter.next().?.arg);
    try testing.expectEqual(null, iter.next());
}

const UnionTest = union(enum) {
    run: struct {
        _: struct { [:0]const u8 },
        optimize: ?Optimize,

        pub const alias = .{
            .optimize = "O",
        };
    },
    build: struct {
        _: struct { [:0]const u8 },
        output: ?[:0]const u8,
        optimize: ?Optimize,

        pub const alias = .{
            .optimize = "O",
            .output = "o",
        };
    },
    version: void,

    pub const Optimize = enum {
        small,
        debug,
        safe,
        fast,
    };
};

test "parse union(subcmd)s - 1" {
    var cli: CLIParser(UnionTest) = try .init(testing.allocator, &.{
        "run", "/path/to/exe", "--optimize=safe", "other", "--", "args",
    });
    defer cli.deinit(testing.allocator);

    const result = try cli.parse(testing.allocator, .{});

    try testing.expectEqual(UnionTest{ .run = .{
        ._ = .{"/path/to/exe"},
        .optimize = .safe,
    } }, result.payload);
}
