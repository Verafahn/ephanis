//! 命令行参数解析工具
//!
//! 该工具允许你以较高的自由度定义自己程序的命令行参数形式
//!
//! 以下是一种典型的应用方式
//! ```
//! const Args = union(enum) {
//!     version: void,
//!     help: void,
//!     // ...
//! };
//!
//! pub fn main(init: std.process.Init) !void {
//!     const arena = init.arena.allocator();
//!     const args = try init.minimal.args.toSlice(arena);
//!     var cli: CLIParser(Args) = try .init(init.gpa, args[1..]);
//!     defer cli.deinit(init.gpa);
//!
//!     var diag: Diagnosis = .init(init.gpa);
//!     defer diag.deinit();
//!     const result = cli.parse(init.gpa, .{
//!         .diag = &diag,
//!     }) catch |err| switch (err) {
//!         error.ParserError => {
//!             if (diag.report) |report| {
//!                 std.debug.print("{s}", .{report});
//!             }
//!             return error.CLIError;
//!         },
//!         else => return err,
//!     };
//!
//!     const payload: Args = result.payload;
//!     const capture: []const [:0]const u8 = result.capture;
//!
//!     _ = .{ payload, capture };
//! }
//! ```

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const log = std.log.scoped(.CLIParser);
const i18n = @import("module").i18n;

pub const Error = error{ParserError} || Allocator.Error;

pub const Diagnosis = struct {
    allocator: Allocator,
    report: ?[]const u8 = null,

    pub fn init(allocator: Allocator) Diagnosis {
        return .{
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *Diagnosis) void {
        if (self.report) |report|
            self.allocator.free(report);
        self.* = undefined;
    }

    pub fn printReport(self: Diagnosis) void {
        if (self.report) |report|
            log.err("{s}", .{report});
    }

    pub fn fatel(self: *Diagnosis, comptime fmt: []const u8, args: anytype) Allocator.Error!void {
        if (self.report) |report|
            self.allocator.free(report);
        self.report = try self.allocator.print(fmt, args);
    }
};

pub const Config = struct {
    /// 该分割符之后的参数会被原样捕获
    dilimiter: [:0]const u8 = "--",
    /// 短命令前缀符
    short_prefix: [:0]const u8 = "-",
    /// 长命令前缀符
    long_prefix: [:0]const u8 = "--",
    /// 参数赋值符号
    assgin: [:0]const u8 = "=",
    /// 位置参数捕获字段名
    ///
    /// 该参数用于解析结构体时捕获位置参数，它会在所有选项参数解析完成后捕获
    comptime position_field: [:0]const u8 = "_",
    /// 别名表
    ///
    /// 该参数用于生成短命令别名表，例如：
    /// ```
    /// struct {
    ///     output: [:0]const u8,
    ///     optimize: Optimize,
    ///
    ///     pub const alias = .{
    ///         .output = "o",
    ///         .optimize = "O",
    ///     };
    /// }
    /// ```
    /// 解析器会以`--output`、`--output=*`、`-o`和`-o=*`搜索`output`的参数值；
    /// 以`--optimize`、`--optimize=*`、`-O`和`-O=*`搜索`optimize`的参数值
    comptime alias_table: [:0]const u8 = "alias",
    /// 该名称用于告诉解析器如果子命令表中其它的命令全部匹配失败则返回该标签的联合体，
    /// 该标签对应的联合体类型必须为`void`类型
    comptime ignore_subcmd: [:0]const u8 = "_",
    /// 默认进制数
    ///
    /// 它用于解释命令行参数输入的数字默认应该采用什么进制解释；如果想要传递不同进制的数字，
    /// 则需要通过`base#Number`形式传递值，`base`为十进制下的进制数，`Number`是`base`
    /// 进制下的数字，例如`2#01110110`、`8#12345670`、`16#AABBEFEF`等
    default_base: u8 = 10,
    diag: ?*Diagnosis = null,
};

/// 命令行参数解析器
///
/// 这是一个基于递归下降解析方式实现的命令行解析器，允许使用者以声明方式来定义命令行参数
/// 的解析模板，并自动生成解析代码
///
/// - 此解析器支持以下的参数形式：
///     1. **普通位置参数**：它对应元组结构体类型，解析器会按元组元素的声明顺序逐个尝试解析
///     2. **配置选项参数**：它对应非元组结构体类型，解析器会先查找其配置参数，之后补全位置参数
///     （如果存在位置参数声明），对于`bool`类型的配置项，允许不传递具体值
///     3. **子命令**：它对应联合体类型，解析器会逐个检查当前的起始位置是否匹配某个字段，如果匹配则
///     递归下降解析
///
/// - 此解析器支持以下数据类型：
///     - `void`，该类型主要用于无参子命令解析
///     - `bool`
///     - 任意整数类型，`comptime_int`除外
///     - 任意浮点数类型，`comptime_float`除外
///     - 任意枚举类型
///     - 可选类型
///     - 联合体类型
///     - 结构体类型
///     - 任意字符串指针(`u8`指针)
///
pub fn CLIParser(comptime T: type) type {
    return struct {
        const Self = @This();

        args: []const [:0]const u8,
        /// 使用者可以通过修改此字段以跳过某些位置的值
        used: []bool,

        pub const Iterator = struct {
            ref: *Self,
            p: usize,

            pub const Item = struct {
                arg: [:0]const u8,
                used: *bool,
                index: usize,
            };

            /// 此函数只会迭代尚未消耗的值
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

        /// `allocator`接受的分配器必须和`init`所接受的为同一分配器
        pub fn deinit(self: *Self, allocator: Allocator) void {
            allocator.free(self.used);
            self.* = undefined;
        }

        const Result = struct {
            payload: T,
            /// 捕获的额外参数，默认情况下是`--`之后的所有参数
            capture: ?[]const [:0]const u8,
        };

        /// `config`参数是用于诊断信息和解析配置的传递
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
                else => @compileError(std.fmt.comptimePrint(i18n.cli.unsupport_type, .{U})),
            }
        }

        fn parseFromPointer(self: *Self, comptime Pointer: type, config: Config) Error!Pointer {
            const info = @typeInfo(Pointer).pointer;
            if (info.child == u8) {
                if (!info.attrs.@"const") {
                    @compileError(i18n.cli.must_be_const_ptr);
                }
                var iter = self.iterator();
                if (iter.next()) |value| {
                    defer value.used.* = true;
                    return @ptrCast(@alignCast(value.arg));
                } else {
                    if (config.diag) |d| {
                        try d.fatel(i18n.cli.str_failed, .{});
                    }
                    return Error.ParserError;
                }
            } else @compileError(i18n.cli.only_str_ptr);
        }

        fn parseFromInt(self: *Self, comptime Int: type, config: Config) Error!Int {
            var iter = self.iterator();
            if (iter.next()) |value| {
                value.used.* = true;
                return parseInt(
                    Int,
                    value.arg,
                    config.default_base,
                ) catch |err| {
                    if (config.diag) |diag| {
                        switch (err) {
                            error.Overflow => {
                                try diag.fatel(i18n.cli.overflow, .{ self.args[value.index], Int });
                            },
                            error.InvaildBase => {
                                try diag.fatel(i18n.cli.invaild_base, .{self.args[value.index]});
                            },
                            error.InvalidCharacter => {
                                try diag.fatel(i18n.cli.invaild_char, .{self.args[value.index]});
                            },
                        }
                    }
                    return Error.ParserError;
                };
            } else {
                if (config.diag) |diag| {
                    try diag.fatel(i18n.cli.int_failed, .{});
                }
                return Error.ParserError;
            }
        }

        fn parseFromFloat(self: *Self, comptime Float: type, config: Config) Error!Float {
            var iter = self.iterator();
            if (iter.next()) |value| {
                value.used.* = true;
                return std.fmt.parseFloat(Float, value.arg) catch {
                    if (config.diag) |diag| {
                        try diag.fatel(i18n.cli.invaild_base, .{self.args[value.index]});
                    }
                    return Error.ParserError;
                };
            } else {
                if (config.diag) |diag| {
                    try diag.fatel(i18n.cli.float_failed, .{});
                }
                return Error.ParserError;
            }
        }

        fn parseFromBool(self: *Self, config: Config) Error!bool {
            var iter = self.iterator();
            if (iter.next()) |value| {
                value.used.* = true;
                if (std.mem.eql(u8, value.arg, "true")) {
                    return true;
                } else if (std.mem.eql(u8, value.arg, "false")) {
                    return false;
                } else {
                    if (config.diag) |diag| {
                        try diag.fatel(i18n.cli.invaild_bool, .{self.args[value.index]});
                    }
                    return Error.ParserError;
                }
            } else {
                if (config.diag) |diag| {
                    try diag.fatel(i18n.cli.bool_failed, .{});
                }
                return Error.ParserError;
            }
        }

        fn parseFromEnum(self: *Self, comptime Enum: type, config: Config) Error!Enum {
            const info = @typeInfo(Enum).@"enum";
            if (info.mode == .nonexhaustive) {
                @compileError(i18n.cli.enum_mode);
            }
            var iter = self.iterator();
            if (iter.next()) |value| {
                value.used.* = true;
                inline for (info.field_names) |name| {
                    if (std.mem.eql(u8, value.arg, name)) {
                        return @field(Enum, name);
                    }
                } else {
                    if (config.diag) |diag| {
                        comptime var list: []const u8 = "";
                        inline for (info.field_names) |name| {
                            list = list ++ "'" ++ name ++ @as([]const u8, "', ");
                        }
                        try diag.fatel(i18n.cli.invaild_enum, .{ value.arg, list[0 .. list.len - 2] });
                    }
                    return Error.ParserError;
                }
            } else {
                if (config.diag) |diag| {
                    try diag.fatel(i18n.cli.enum_failed, .{});
                }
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
                    if (@hasDecl(Struct, config.alias_table) and @hasField(@TypeOf(@field(Struct, config.alias_table)), name)) {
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
                        @field(result, name) = blk: {
                            if (parser.parse(allocator, config)) |ret| {
                                break :blk ret.payload;
                            } else |err| {
                                if (err == error.ParserError and @FieldType(Struct, name) == bool) {
                                    break :blk true;
                                }
                                return err;
                            }
                        };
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
                } else if (is_current_value) {
                    var parser: CLIParser(F) = try .init(allocator, &.{});
                    defer parser.deinit(allocator);
                    @field(result, name) = blk: {
                        if (parser.parse(allocator, config)) |ret| {
                            break :blk ret.payload;
                        } else |err| {
                            if (err == error.ParserError and @FieldType(Struct, name) == bool) {
                                break :blk true;
                            }
                            return err;
                        }
                    };
                    found = true;
                    break;
                }
                if (!found) {
                    @field(result, name) =
                        switch (@typeInfo(@FieldType(Struct, name))) {
                            .optional => null,
                            .bool => false,
                            else => return Error.ParserError,
                        };
                }
            };
            if (@hasField(Struct, config.position_field)) {
                const F = @FieldType(Struct, config.position_field);
                if (@typeInfo(F) != .@"struct" or !@typeInfo(F).@"struct".is_tuple) {
                    @compileError(std.fmt.comptimePrint(i18n.cli.require_tuple, .{config.position_field}));
                }
                @field(result, config.position_field) =
                    try self.parseFromTuple(allocator, F, config);
            }
            return result;
        }

        fn parseFromUnion(self: *Self, allocator: Allocator, comptime Union: type, config: Config) Error!Union {
            const info = @typeInfo(Union).@"union";
            const set: std.StaticStringMap(void) = .initComptime(.{
                .{ config.ignore_subcmd, {} },
            });
            var index: usize = undefined;
            inline for (info.field_names, info.field_types) |name, F| {
                if (!set.has(name)) {
                    var iter = self.iterator();
                    if (iter.next()) |item| {
                        index = item.index;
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
                    if (config.diag) |diag| {
                        comptime var list: []const u8 = "";
                        inline for (info.field_names) |name| {
                            list = list ++ "'" ++ name ++ @as([]const u8, "', ");
                        }
                        try diag.fatel(i18n.cli.invaild_enum, .{ self.args[index], list[0 .. list.len - 2] });
                    }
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

    var iter = cli.iterator();
    try testing.expectEqual("other", iter.next().?.arg);

    try testing.expectEqual("args", result.capture.?[0]);
}

test "parse union(subcmd)s - 2" {
    var cli: CLIParser(UnionTest) = try .init(testing.allocator, &.{
        "build", "/path/to/exe", "--optimize=safe", "-o", "/path/to/out",
    });
    defer cli.deinit(testing.allocator);

    const result = try cli.parse(testing.allocator, .{});

    try testing.expectEqual(UnionTest{ .build = .{
        ._ = .{"/path/to/exe"},
        .optimize = .safe,
        .output = "/path/to/out",
    } }, result.payload);
}

test "parse union(subcmd)s - 3" {
    var cli: CLIParser(UnionTest) = try .init(testing.allocator, &.{
        "version",
    });
    defer cli.deinit(testing.allocator);

    const result = try cli.parse(testing.allocator, .{});

    try testing.expectEqual(UnionTest.version, result.payload);
}
