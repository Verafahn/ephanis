pub const cli_parser = @import("cli-parser.zig");

const std = @import("std");
const this = @import("this");
const log = std.log.scoped(this.name);

test {
    _ = cli_parser;
}
