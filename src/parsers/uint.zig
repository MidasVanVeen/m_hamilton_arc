const std = @import("std");

/// Parses a Hamilton ARC 32-bit unsigned integer from two Modbus registers.
///
/// Caller:
/// - Must pass at least four response payload bytes.
///
/// Effects:
/// - Reorders the two 16-bit Modbus words into Hamilton ARC 32-bit byte order.
/// - Reads the reordered bytes as a big-endian `u32`.
///
/// Failure:
/// - Returns `error.NotEnoughData` when fewer than four bytes are available.
pub fn parse_uint(data: []const u8) !u32 {
    if (data.len < 4) {
        return error.NotEnoughData;
    }

    const reordered: [4]u8 = .{ data[2], data[3], data[0], data[1] };

    return std.mem.readInt(
        u32,
        reordered[0..4],
        .big,
    );
}

test "parse uint swaps 16-bit Modbus words" {
    const value = try parse_uint(&.{ 0x12, 0x34, 0x56, 0x78 });

    try std.testing.expectEqual(@as(u32, 0x5678_1234), value);
}

test "parse uint rejects short input" {
    try std.testing.expectError(error.NotEnoughData, parse_uint(&.{ 0, 0, 0 }));
}
