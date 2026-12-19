pub const cli_parser = @import("cli-parser.zig");
pub const static_matrix = @import("static-matrix.zig");

const std = @import("std");
const this = @import("this");
const log = std.log.scoped(this.name);

test {
    _ = cli_parser;
    _ = static_matrix;
}
