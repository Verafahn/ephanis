pub const CLIParser = @import("CLIParser.zig");

const std = @import("std");
const this = @import("this");
const log = std.log.scoped(this.name);

test {
    _ = CLIParser;
}
