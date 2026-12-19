const builtin = @import("builtin");
const std = @import("std");
const ephanis = @import("ephanis");
const cli_parser = ephanis.cli_parser;
const testing = std.testing;
const Level = std.log.Level;
const log = std.log.scoped(.@"Test Runner");
const module = @import("module");
const tr_runner = module.i18n.test_runner;

var err_log_counter: usize = 0;

const Args = struct {
    seed: ?u32,
    log: ?Level,
    filter: ?[]const u8,
    @"show-skip": bool,
    help: bool,

    pub const alias = .{
        .help = "h",
    };

    pub const help_info = tr_runner.help_info;
};
const CLI = cli_parser.CLIParser(Args);

fn testLog(comptime level: Level, comptime scope: @EnumLiteral(), comptime fmt: []const u8, args: anytype) void {
    if (!testing.backend_can_print) return;

    const io = std.Options.debug_io;
    const prev = io.swapCancelProtection(.blocked);
    defer _ = io.swapCancelProtection(prev);
    var buffer: [64]u8 = undefined;
    const stderr = std.debug.lockStderr(&buffer).terminal();
    defer std.debug.unlockStderr();
    if (@backingInt(level) <= @backingInt(testing.log_level))
        testLogPrint(stderr, level, scope, fmt, args) catch {};
}

fn testLogPrint(
    t: std.Io.Terminal,
    comptime level: Level,
    comptime scope: @EnumLiteral(),
    comptime fmt: []const u8,
    args: anytype,
) !void {
    try t.setColor(switch (level) {
        .debug => .blue,
        .info => .green,
        .warn => .yellow,
        .err => blk: {
            err_log_counter += 1;
            break :blk .red;
        },
    });
    try t.writer.writeAll("[");

    const level_text = level.asText();
    for (level_text.len..7) |_| {
        try t.writer.writeAll(" ");
    }
    try t.writer.writeAll(level_text);
    try t.writer.writeAll("] ");
    try t.writer.print("({s}): ", .{@tagName(scope)});
    try t.writer.print(fmt, args);
    if (fmt.len == 0 or fmt[fmt.len - 1] != '\r') {
        try t.writer.writeAll("\n");
    }
    try t.setColor(.reset);
}

pub const std_options: std.Options = .{
    .logFn = testLog,
};

pub fn main(init: std.process.Init) u8 {
    if (builtin.cpu.arch.isSpirv()) {
        @compileError(tr_runner.cannot_spirv);
    }
    run(init) catch |err| {
        switch (err) {
            error.OutOfMemory => @panic("OOM"),
            error.TestFailed => {},
            else => log.err(tr_runner.exit_error, .{err}),
        }
        return 1;
    };
    return 0;
}

pub fn run(init: std.process.Init) !void {
    const gpa = init.gpa;
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);

    var cli: CLI = try .init(gpa, args[1..]);
    defer cli.deinit(gpa);

    var diag: cli_parser.Diagnosis = .init(init.gpa);
    defer diag.deinit();
    const result = cli.parse(gpa, .{
        .diag = &diag,
    }) catch |err| switch (err) {
        error.OutOfMemory => @panic("OOM"),
        error.ParserError => {
            log.err("{s}", .{diag.report orelse tr_runner.unknown_error});
            return error.ParserError;
        },
    };
    var iter = cli.iterator();
    var remain_args_count: usize = 0;
    while (iter.next()) |arg| : (remain_args_count += 1) {
        log.err(tr_runner.unknown_arg, .{arg.arg});
    }
    if (remain_args_count != 0)
        return error.UnknownArgs;
    if (result.payload.help) {
        std.debug.print(Args.help_info, .{});
        return;
    }

    var counter: Counter = .{};
    for (builtin.test_functions, 0..) |test_fn, i| {
        {
            const level = testing.log_level;
            defer testing.log_level = level;
            testing.log_level = .info;
            log.info(
                tr_runner.running_unit_test,
                .{ i, builtin.test_functions.len },
            );
        }
        testing.random_seed = result.payload.seed orelse 0;
        testing.allocator_instance = .init(gpa, .{});
        defer _ = testing.allocator_instance.deinit();
        testing.io_instance = .init(gpa, .{});
        defer testing.io_instance.deinit();
        testing.environ = init.minimal.environ;
        testing.log_level = result.payload.log orelse .warn;

        runTestFn(
            test_fn,
            result.payload.filter,
            result.payload.@"show-skip",
            &counter,
        );
    }
    try counter.logCounter();
}

const Counter = struct {
    successful: u32 = 0,
    failed: u32 = 0,
    skipped: u32 = 0,

    pub fn logCounter(self: Counter) !void {
        const level = testing.log_level;
        defer testing.log_level = level;
        testing.log_level = .info;
        if (self.failed == 0 and self.skipped == 0) {
            log.info(
                tr_runner.run_completed,
                .{ self.successful, self.failed, self.skipped },
            );
        } else if (self.failed == 0) {
            log.warn(
                tr_runner.run_completed,
                .{ self.successful, self.failed, self.skipped },
            );
        } else {
            log.err(
                tr_runner.run_completed,
                .{ self.successful, self.failed, self.skipped },
            );
        }
        if (self.failed != 0)
            return error.TestFailed;
    }
};

fn runTestFn(
    test_fn: std.builtin.TestFn,
    all_filter: ?[]const u8,
    show_skip: bool,
    counter: *Counter,
) void {
    if (all_filter) |filters| {
        var split =
            std.mem.splitAny(u8, filters, ",;");
        while (split.next()) |filter| {
            if (std.mem.find(u8, test_fn.name, filter)) |_| {
                break;
            }
        } else {
            if (show_skip)
                log.warn(tr_runner.skip_test, .{test_fn.name})
            else
                log.debug(tr_runner.skip_test, .{test_fn.name});
            counter.skipped += 1;
            return;
        }
    }

    log.debug(tr_runner.run_test, .{test_fn.name});
    const log_counter = err_log_counter;
    test_fn.func() catch |err| {
        if (err == error.SkipZigTest) {
            if (show_skip)
                log.warn(tr_runner.skip_test, .{test_fn.name})
            else
                log.debug(tr_runner.skip_test, .{test_fn.name});
            counter.skipped += 1;
            return;
        }
        counter.failed += 1;
        log.err(tr_runner.test_failed, .{test_fn.name});
        if (@errorReturnTrace()) |stack_trace| {
            std.debug.dumpErrorReturnTrace(stack_trace);
        }
        return;
    };
    if (err_log_counter > log_counter) {
        counter.failed += 1;
        log.err(tr_runner.err_log_failed, .{test_fn.name});
    }
    counter.successful += 1;
}
