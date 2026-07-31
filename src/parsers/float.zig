const std = @import("std");
const parse_uint = @import("uint.zig").parse_uint;

/// Parses a Hamilton ARC 32-bit float from two Modbus registers.
///
/// Caller:
/// - Must pass at least four response payload bytes.
///
/// Effects:
/// - Reuses `parse_uint` for Hamilton ARC word ordering.
/// - Bitcasts the parsed `u32` into an `f32`.
///
/// Failure:
/// - Returns `error.NotEnoughData` from `parse_uint` when the payload is too short.
pub fn parse_float(data: []const u8) !f32 {
    const raw = try parse_uint(data);

    return @bitCast(raw);
}

test "parse float swaps 16-bit Modbus words" {
    const value = try parse_float(&.{ 0x00, 0x00, 0x3f, 0x80 });

    try std.testing.expectEqual(@as(f32, 1.0), value);
}
