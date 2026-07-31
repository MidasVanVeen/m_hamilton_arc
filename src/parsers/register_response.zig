const std = @import("std");

/// Extracts the byte-counted payload from a Modbus register response body.
///
/// Caller:
/// - Must pass the raw response data beginning with the Modbus byte-count field.
///
/// Effects:
/// - Reads the declared byte count.
/// - Returns the payload slice after the byte-count field.
///
/// Failure:
/// - Returns `error.NotEnoughData` when the byte-count field or declared payload is missing.
pub fn parse_register_payload(data: []const u8) ![]const u8 {
    if (data.len < 1) {
        return error.NotEnoughData;
    }

    const byte_count: u32 = data[0];
    const frame_length = byte_count + 1;
    if (data.len < frame_length) {
        return error.NotEnoughData;
    }

    return data[1..frame_length];
}

test "parse register payload returns declared bytes" {
    const payload = try parse_register_payload(&.{ 3, 1, 2, 3, 4 });

    try std.testing.expectEqualSlices(u8, &.{ 1, 2, 3 }, payload);
}

test "parse register payload rejects short frames" {
    try std.testing.expectError(error.NotEnoughData, parse_register_payload(&[_]u8{}));
    try std.testing.expectError(error.NotEnoughData, parse_register_payload(&.{ 2, 1 }));
}

test "parse register payload rejects oversized declared byte count" {
    try std.testing.expectError(error.NotEnoughData, parse_register_payload(&.{255}));
}
