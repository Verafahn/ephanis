const std = @import("std");
const assert = std.debug.assert;
const log = std.log.scoped(.static_matrix);
const testing = std.testing;

pub fn StaticMatrix(
    comptime T: type,
    comptime I: type,
    comptime row_count: I,
    comptime column_count: I,
) type {
    return struct {
        pub const size = row * column;
        pub const row = row_count;
        pub const column = column_count;
        pub const Element = T;
        pub const Index = I;
        const Self = @This();

        data: [size]T,

        fn indexOf(row_index: I, colume_index: I) I {
            return colume_index * row + row_index;
        }

        pub inline fn initZero() Self {
            return .{
                .data = @splat(0),
            };
        }

        pub inline fn get(self: Self, row_index: I, colume_index: I) T {
            return self.data[indexOf(row_index, colume_index)];
        }

        pub inline fn getPtr(self: *Self, row_index: I, colume_index: I) *T {
            return &self.data[indexOf(row_index, colume_index)];
        }

        pub inline fn getColume(self: Self, column_index: I) [row]T {
            const start = column_index * row;
            const end = column_index * (row + 1);
            return self.data[start..end];
        }

        pub inline fn getRow(self: Self, row_index: I) [column]T {
            var result: [column]T = undefined;
            inline for (&result, 0..) |*ele, i| {
                ele.* = self.data[indexOf(row_index, i)];
            }
            return result;
        }

        pub fn add(self: Self, other: Self) Self {
            return .{
                .data = @as(@Vector(size, T), self.data) + @as(@Vector(size, T), other.data),
            };
        }

        pub fn sub(self: Self, other: Self) Self {
            return .{
                .data = @as(@Vector(size, T), self.data) - @as(@Vector(size, T), other.data),
            };
        }

        pub fn mulMatrix(
            self: Self,
            comptime other_colume_count: I,
            other: StaticMatrix(T, I, column, other_colume_count),
        ) StaticMatrix(T, I, row, other_colume_count) {
            var result: StaticMatrix(T, I, row, other_colume_count) = undefined;
            inline for (0..@TypeOf(result).row) |i| {
                inline for (0..@TypeOf(result).column) |j| {
                    var sum: T = 0;
                    inline for (0..column) |k| {
                        sum += self.get(i, k) * other.get(k, j);
                    }
                    result.getPtr(i, j).* = sum;
                }
            }
            return result;
        }

        pub fn mulScalar(self: Self, scalar: T) Self {
            return .{
                .data = @as(@Vector(size, T), self.data) * scalar,
            };
        }

        pub fn mul(
            self: Self,
            other_matrix: anytype,
        ) @TypeOf(mulMatrix(self, @TypeOf(other_matrix).column, other_matrix)) {
            return self.mulMatrix(@TypeOf(other_matrix).column, other_matrix);
        }

        pub fn eql(self: Self, other: Self) bool {
            const selfv: @Vector(size, T) = self.data;
            const otherv: @Vector(size, T) = other.data;
            return @reduce(.And, selfv == otherv);
        }

        pub fn transpose(self: Self) StaticMatrix(T, I, column, row) {
            var result: @TypeOf(transpose(self)) = undefined;
            inline for (0..row) |i| {
                inline for (0..column) |j| {
                    result.getPtr(j, i).* = self.get(i, j);
                }
            }
            return result;
        }
    };
}

pub fn StaticVector(comptime T: type, comptime I: type, comptime len: I) type {
    return StaticMatrix(T, I, len, 1);
}

pub fn Vec2(comptime T: type) type {
    return StaticVector(T, u8, 2);
}
pub fn Vec3(comptime T: type) type {
    return StaticVector(T, u8, 3);
}
pub fn Vec4(comptime T: type) type {
    return StaticVector(T, u8, 4);
}
pub fn Mat2(comptime T: type) type {
    return StaticMatrix(T, u8, 2, 2);
}
pub fn Mat3(comptime T: type) type {
    return StaticMatrix(T, u8, 3, 3);
}
pub fn Mat4(comptime T: type) type {
    return StaticMatrix(T, u8, 4, 4);
}
pub fn Mat2x3(comptime T: type) type {
    return StaticMatrix(T, u8, 2, 3);
}
pub fn Mat3x2(comptime T: type) type {
    return StaticMatrix(T, u8, 3, 2);
}

pub fn identityMatrix(
    comptime T: type,
    comptime I: type,
    comptime size: I,
) StaticMatrix(T, I, size, size) {
    var result: StaticMatrix(T, I, size, size) = .initZero();
    inline for (0..size) |i| {
        result.getPtr(i, i).* = 1;
    }
    return result;
}

pub fn homogeneous(
    comptime T: type,
    comptime I: type,
    comptime size: I,
    raw: StaticMatrix(T, I, size, size),
) StaticMatrix(T, I, size + 1, size + 1) {
    var result = identityMatrix(T, I, size + 1);
    inline for (0..@TypeOf(result).row - 1) |i| {
        inline for (0..@TypeOf(result).column - 1) |j| {
            result.getPtr(i, j).* = raw.get(i, j);
        }
    }
    return result;
}

pub fn homogeneousMatrix(raw: anytype) StaticMatrix(
    @TypeOf(raw).Element,
    @TypeOf(raw).Index,
    @TypeOf(raw).row,
    @TypeOf(raw).row,
) {
    return homogeneous(
        @TypeOf(raw).Element,
        @TypeOf(raw).Index,
        @TypeOf(raw).row,
    );
}

test "math" {
    const a: Mat2(i32) = .{ .data = .{ 1, 2, 3, 4 } };
    const b: Mat2(i32) = .{ .data = .{ 5, 6, 7, 8 } };

    try testing.expectEqual(
        Mat2(i32){ .data = .{ 23, 34, 31, 46 } },
        a.mul(b),
    );
    try testing.expectEqual(
        Mat2(i32){ .data = .{ 19, 22, 43, 50 } },
        b.mul(a),
    );
    try testing.expectEqual(
        Mat2(i32){ .data = .{ 6, 8, 10, 12 } },
        a.add(b),
    );
    try testing.expectEqual(
        Mat2(i32){ .data = .{ -4, -4, -4, -4 } },
        a.sub(b),
    );
}

pub fn scale2D(comptime T: type, vec2: Vec2(T)) Mat3(T) {
    return .{
        .data = .{
            vec2.data[0], 0,            0,
            0,            vec2.data[1], 0,
            0,            0,            1,
        },
    };
}

pub fn shearX2D(comptime T: type, scaler: T) Mat3(T) {
    return .{
        .data = .{
            1, scaler, 0,
            0, 1,      0,
            0, 0,      1,
        },
    };
}

pub fn shearY2D(comptime T: type, scaler: T) Mat3(T) {
    return .{
        .data = .{
            1,      0, 0,
            scaler, 1, 0,
            0,      0, 1,
        },
    };
}

pub fn rotate2D(comptime T: type, raduis: T) Mat2(T) {
    return .{
        .data = .{
            @cos(raduis), -@sin(raduis), 0,
            @sin(raduis), @cos(raduis),  0,
            0,            0,             1,
        },
    };
}

pub fn translate2D(comptime T: type, vec2: Vec2(T)) Mat3(T) {
    return .{
        .data = .{
            1, 0, vec2.data[0],
            0, 1, vec2.data[1],
            0, 0, 1,
        },
    };
}

pub fn scale3D(comptime T: type, vec3: Vec3(T)) Mat4(T) {
    return .{
        .data = .{
            vec3.data[0], 0,            0,            0,
            0,            vec3.data[1], 0,            0,
            0,            0,            vec3.data[2], 0,
            0,            0,            0,            1,
        },
    };
}

pub fn shearX3D(comptime T: type, yz: Vec2(T)) Mat4(T) {
    return .{
        .data = .{
            1, yz.data[0], yz.data[1], 0,
            0, 1,          0,          0,
            0, 0,          1,          0,
            0, 0,          0,          1,
        },
    };
}

pub fn shearY3D(comptime T: type, xz: Vec2(T)) Mat4(T) {
    return .{
        .data = .{
            1,          0, 0,          0,
            xz.data[0], 1, xz.data[1], 0,
            0,          0, 1,          0,
            0,          0, 0,          1,
        },
    };
}

pub fn shearZ3D(comptime T: type, xy: Vec2(T)) Mat4(T) {
    return .{
        .data = .{
            1,          0,          0, 0,
            0,          1,          0, 0,
            xy.data[0], xy.data[1], 1, 0,
            0,          0,          0, 1,
        },
    };
}

pub fn rotate3D(comptime T: type, axis: Vec3(T), raduis: T) Mat4(T) {
    const x = axis.data[0];
    const y = axis.data[1];
    const z = axis.data[2];
    const c = @cos(raduis);
    const s = @sin(raduis);
    return .{
        .data = .{
            c + x * x * (1 - c),     x * y * (1 - c) - z * s, x * z * (1 - c) + z * s, 0,
            x * y * (1 - c) + z * s, c + y * y * (1 - c),     y * z * (1 - c) - x * s, 0,
            x * z(1 - c) - y * s,    y * z * (1 - c) + x * s, c + z * z * (1 - c),     0,
            0,                       0,                       0,                       1,
        },
    };
}

pub fn translate3D(comptime T: type, vec3: Vec3(T)) Mat4(T) {
    return .{
        .data = .{
            1, 0, 0, vec3.data[0],
            0, 1, 0, vec3.data[1],
            0, 0, 1, vec3.data[2],
            0, 0, 0, 1,
        },
    };
}
